import SwiftTUICore
import SwiftTUIViews
import Synchronization

final class FrameTailRenderer: Sendable {
  private let layoutEngine: LayoutEngine
  private let semanticExtractor: SemanticExtractor
  private let drawExtractor: DrawExtractor
  private let rasterizer: Rasterizer
  private let retainedState = FrameTailRetainedState()
  private let renderHooks = PlatformLock<FrameTailRenderHooks?>(uncheckedState: nil)
  private let suspensionHooks = Mutex<FrameRenderSuspensionHooks?>(nil)
  private let executor = FrameTailExecutor()

  init(
    layoutEngine: LayoutEngine,
    semanticExtractor: SemanticExtractor,
    drawExtractor: DrawExtractor,
    rasterizer: Rasterizer
  ) {
    self.layoutEngine = layoutEngine
    self.semanticExtractor = semanticExtractor
    self.drawExtractor = drawExtractor
    self.rasterizer = rasterizer
  }

  package var memoryMetricSnapshot: MemoryMetricSnapshot {
    retainedState.memoryMetricSnapshot
  }

  var rasterMemoryMetricSnapshot: MemoryMetricSnapshot {
    retainedState.rasterMemoryMetricSnapshot
  }

  /// The set of identities drawn in the last committed frame; empty before the first commit.
  ///
  /// Reads the `Mutex`-guarded retained state directly: the off-screen
  /// elision gate calls this on the main actor right after animation
  /// injection, and only ever observes the *previous committed* frame's value
  /// (never an in-flight candidate).
  var previousDrawnIdentities: Set<Identity> {
    retainedState.previousDrawnIdentities
  }

  private var inlineStages: FrameTailInlineStageRenderer {
    FrameTailInlineStageRenderer(
      layoutEngine: layoutEngine,
      semanticExtractor: semanticExtractor,
      drawExtractor: drawExtractor,
      rasterizer: rasterizer
    )
  }

  func retainedInput(
    invalidatedIdentities: Set<Identity>
  ) -> FrameTailRetainedInput {
    retainedState.input(
      invalidatedIdentities: invalidatedIdentities
    )
  }

  /// The policy that places this renderer's asynchronous frame tails.
  var policy: FrameTailPolicy {
    get { executor.policy }
    set { executor.policy = newValue }
  }

  /// Whether an asynchronous tail for `input` runs its layout off the
  /// caller's isolation: the tree must allow it and the policy must place it
  /// on a pool.
  func offloadsLayout(_ input: FrameTailInput) -> Bool {
    canOffloadLayout(input) && executor.placement(for: input).offloads
  }

  /// Whether the policy runs an asynchronous tail for `input` off the
  /// caller's isolation, if the tree allows it.
  func policyOffloads(_ input: FrameTailInput) -> Bool {
    executor.placement(for: input).offloads
  }

  /// Layout jobs waiting for admission to this renderer's layout lane.
  var queuedLayoutJobCountForTesting: Int {
    executor.queuedLayoutJobCount
  }

  /// Runs layout passes until one needs nothing the frame head has not
  /// realized: the request/fulfill loop. Each incomplete pass's requests are
  /// realized here on the session, against the frame's graph (the caller
  /// keeps the prepared graph live), and the pass context is reset for the
  /// rerun. Realized elements stay published on their sources, so a rerun
  /// only realizes what the previous pass newly reached.
  /// - Parameter liveGraphs: The session's registry, whose table holds the
  ///   realizers the requests name. The head passes it explicitly: a one-shot
  ///   render has no session to find it through.
  func renderLayout(
    _ input: FrameTailInput,
    clock: ContinuousClock?,
    liveGraphs: LiveViewGraphRegistry? = nil
  ) -> FrameTailLayoutOutput {
    let baseline = input.layoutPassContext.realizationBaseline
    var lastRequests = LayoutRealizationRequests()
    // The hook marks the frame's layout, not each of its passes.
    var beforeLayout = renderHooks.withLock { $0?.beforeLayout }
    for _ in 0..<LayoutPassContext.realizationPassLimit {
      defer { beforeLayout = nil }
      switch inlineStages.renderInlineLayoutStage(
        input,
        clock: clock,
        beforeLayout: beforeLayout
      ) {
      case .complete(let output):
        return output
      case .needsRealization(let requests):
        lastRequests = requests
        fulfill(requests, for: input, restoring: baseline, liveGraphs: liveGraphs)
      }
    }
    return renderLayoutAfterRealizationLimit(input, lastRequests: lastRequests, clock: clock)
  }

  private func fulfill(
    _ requests: LayoutRealizationRequests,
    for input: FrameTailInput,
    restoring baseline: LayoutPassContext.RealizationBaseline,
    liveGraphs: LiveViewGraphRegistry?
  ) {
    // Row content resolves here, and reads its session's values. A one-shot
    // render has no running session to find them through.
    let realizations = LiveViewGraphRegistry.withBound(
      liveGraphs ?? LiveViewGraphRegistry.current
    ) {
      requests.fulfill(
        using: input.layoutContentTable.value(preferring: liveGraphs?.confinedValues),
        confinedValues: liveGraphs?.confinedValues
      )
    }
    input.layoutPassContext.prepareForRealizationRerun(
      fulfilled: realizations,
      restoring: baseline
    )
  }

  private func renderLayoutAfterRealizationLimit(
    _ input: FrameTailInput,
    lastRequests: LayoutRealizationRequests,
    clock: ContinuousClock?
  ) -> FrameTailLayoutOutput {
    #if DEBUG
      if SoundnessProbeConfiguration.isEnabled {
        assertionFailure(
          "layout still requested realizations after "
            + "\(LayoutPassContext.realizationPassLimit) passes; last: \(lastRequests.summary)"
        )
      }
    #endif
    input.layoutPassContext.measurePastRealizationRequests()
    guard
      case .complete(let output) = inlineStages.renderInlineLayoutStage(
        input,
        clock: clock,
        beforeLayout: nil,
        allowsIncompleteLayout: true
      )
    else {
      preconditionFailure("an incomplete-layout pass always completes")
    }
    return output
  }

  /// Runs an offload-eligible layout pass without touching any session-confined
  /// table. Returns `nil` only if a pass unexpectedly requested head
  /// realization, in which case the caller finishes inline on the session.
  func renderOffloadedLayoutPass(
    _ input: FrameTailInput,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken?
  ) async -> FrameTailLayoutOutput?? {
    guard canOffloadLayout(input) else {
      return nil
    }
    let placement = executor.placement(for: input)
    let result = await executor.timedLayout(
      placement: placement,
      clock: clock,
      cancellationToken: cancellationToken
    ) {
      self.inlineStages.renderInlineLayoutStage(
        input,
        clock: clock,
        beforeLayout: self.renderHooks.withLock { $0?.beforeLayout }
      )
    }
    guard let pass = result.value else {
      return .some(nil)
    }
    guard case .complete(var output) = pass else {
      assertionFailure("an offloaded layout pass requested realizations")
      input.layoutPassContext.prepareForRealizationRerun(
        fulfilled: [],
        restoring: input.layoutPassContext.realizationBaseline
      )
      return nil
    }
    output.workerEnqueueToStart = result.enqueueToStart
    output.workerCompute = result.compute
    output.ranOffMain = placement.offloads
    return .some(output)
  }

  func renderLayoutAsync(
    _ input: FrameTailInput,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken? = nil,
    liveGraphs: LiveViewGraphRegistry? = nil
  ) async -> FrameTailLayoutOutput? {
    if input.sampledResolved.customLayoutFallbackSummary.layoutRealizedContentCount > 0 {
      input.layoutPassContext.updateWorkMetrics {
        $0.layoutDependentMainActorFallbacks += 1
      }
    }
    guard canOffloadLayout(input) else {
      guard cancellationToken?.markStarted() ?? true else {
        return nil
      }
      return renderLayout(input, clock: clock, liveGraphs: liveGraphs)
    }

    let placement = executor.placement(for: input)
    let result = await executor.timedLayout(
      placement: placement,
      clock: clock,
      cancellationToken: cancellationToken
    ) { [inlineStages, renderHooks] in
      inlineStages.renderInlineLayoutStage(
        input,
        clock: clock,
        beforeLayout: renderHooks.withLock { $0?.beforeLayout }
      )
    }
    guard let pass = result.value else {
      return nil
    }
    guard case .complete(var output) = pass else {
      // Offload eligibility excludes every tree with head-realized content
      // (live indexed sources, layout-realized boundaries), so a worker pass
      // has nothing to request. Should one, finish the frame inline.
      assertionFailure("an offloaded layout pass requested realizations")
      input.layoutPassContext.prepareForRealizationRerun(
        fulfilled: [],
        restoring: input.layoutPassContext.realizationBaseline
      )
      return renderLayout(input, clock: clock, liveGraphs: liveGraphs)
    }
    output.workerEnqueueToStart = result.enqueueToStart
    output.workerCompute = result.compute
    output.ranOffMain = placement.offloads
    return output
  }

  func renderRaster(
    _ input: FrameTailInput,
    layout: FrameTailLayoutOutput,
    placed: PlacedNode,
    animationOverlaySnapshot: PlacedAnimationOverlaySnapshot,
    verifyIncrementalRasterDamage: Bool,
    clock: ContinuousClock?
  ) -> FrameTailOutput {
    let result = executor.timedInline(clock: clock) {
      inlineStages.renderInlineRasterTail(
        input,
        layout: layout,
        placed: placed,
        animationOverlaySnapshot: animationOverlaySnapshot,
        verifyIncrementalRasterDamage: verifyIncrementalRasterDamage,
        clock: clock,
        beforeOverlayApply: renderHooks.withLock { $0?.beforeOverlayApply },
        beforeRaster: renderHooks.withLock { $0?.beforeRaster }
      )
    }
    var output = result.value
    output.diagnostics.workerTimings = .init(
      layoutEnqueueToStart: layout.workerEnqueueToStart,
      layoutCompute: layout.workerCompute,
      rasterEnqueueToStart: result.enqueueToStart,
      rasterCompute: result.compute
    )
    output.workerCompletedAt = result.completedAt
    return output
  }

  func renderRasterAsync(
    _ input: FrameTailInput,
    layout: FrameTailLayoutOutput,
    placed: PlacedNode,
    animationOverlaySnapshot: PlacedAnimationOverlaySnapshot,
    verifyIncrementalRasterDamage: Bool,
    clock: ContinuousClock?
  ) async -> FrameTailOutput {
    let placement = executor.placement(for: input)
    let result = await executor.timedRaster(
      placement: placement,
      clock: clock
    ) { [inlineStages, renderHooks] in
      inlineStages.renderInlineRasterTail(
        input,
        layout: layout,
        placed: placed,
        animationOverlaySnapshot: animationOverlaySnapshot,
        verifyIncrementalRasterDamage: verifyIncrementalRasterDamage,
        clock: clock,
        beforeOverlayApply: renderHooks.withLock { $0?.beforeOverlayApply },
        beforeRaster: renderHooks.withLock { $0?.beforeRaster }
      )
    }
    var output = result.value
    output.diagnostics.workerTimings = .init(
      layoutEnqueueToStart: layout.workerEnqueueToStart,
      layoutCompute: layout.workerCompute,
      rasterEnqueueToStart: result.enqueueToStart,
      rasterCompute: result.compute
    )
    output.workerCompletedAt = result.completedAt
    output.rasterRanOffMain = placement.offloads
    return output
  }

  func pruneMeasurementCache(
    keeping viewNodeIDs: Set<ViewNodeID>
  ) {
    layoutEngine.cache?.prune(keeping: viewNodeIDs)
  }

  func storeCommittedFrame(
    _ artifacts: FrameArtifacts,
    baselinePlacedTree: PlacedNode,
    overlayHasTransientDecoration: Bool,
    proposal: ProposedSize,
    verifyIndexPatch: Bool
  ) {
    retainedState.storeCommittedFrame(
      artifacts,
      baselinePlacedTree: baselinePlacedTree,
      overlayHasTransientDecoration: overlayHasTransientDecoration,
      proposal: proposal,
      verifyIndexPatch: verifyIndexPatch
    )
  }

  func setRenderHooks(
    _ hooks: FrameTailRenderHooks?
  ) {
    renderHooks.withLock { currentHooks in
      currentHooks = hooks
    }
  }

  func setRenderSuspensionHooks(
    _ hooks: FrameRenderSuspensionHooks?
  ) {
    suspensionHooks.withLock { currentHooks in
      currentHooks = hooks
    }
  }

  func renderSuspensionHooksSnapshot() -> FrameRenderSuspensionHooks? {
    suspensionHooks.withLock { $0 }
  }

  func runLayoutWorkerJobForCancellationTesting(
    _ operation: @escaping @Sendable () -> Void
  ) async {
    await executor.runLayoutLaneJob(operation)
  }
}

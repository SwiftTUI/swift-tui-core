import SwiftTUICore
import SwiftTUIViews

struct FrameTailCancellationStrategy {
  /// Awaits the host's queued-cancellation signal. Implementations must
  /// return when the passed release trips (the queued job left the queue),
  /// not only when their own signal fires: the coordinator awaits this
  /// inline and never cancels a task to abandon it (entry 14).
  var awaitQueuedCancellationSignal: (any PendingFrameWaitReleasing) async -> Void
  var shouldCancelQueued: () async -> Bool
}

enum FrameTailLayoutStageResult {
  case output(AsyncFrameTailLayoutStageOutput, cancellationToken: FrameTailJobCancellationToken?)
  case cancelledBeforeStart
}

/// Coordinates the renderer stages that run after frame-head preparation and
/// before commit.
///
/// `DefaultRenderer` still owns the live graph, frame-head transaction, and
/// commit side effects. This helper owns only the frame-tail sequencing:
/// late-preference reconciliation, layout cancellation, animation overlay
/// sampling, and raster handoff.
struct DefaultRendererFrameTailCoordinator: Sendable {
  var frameTailRenderer: FrameTailRenderer
  var latePreferenceReconciliationPolicy: LatePreferenceReconciliationPolicy

  /// Shared head of the raster stage: captures the baseline placed tree for the
  /// animation controller and snapshots any pending placed-level animation
  /// overlays.
  ///
  /// Both the synchronous (`renderRasterStage`) and asynchronous
  /// (`renderRasterStageAsync`) tail strategies run exactly this work before
  /// they diverge: the sync path calls `renderRaster`, and the async path calls
  /// `renderRasterAsync`.
  ///
  /// Capture the baseline placed tree, before overlays, for two reasons:
  /// 1. The animation controller's removal-snapshot lookup on the next frame.
  /// 2. The layout reuse store, which must cache canonical layout rather
  ///    than animation-decorated transient nodes.
  private func prepareAnimationOverlaySnapshot(
    draft: FrameHeadDraft,
    layout: FrameTailLayoutOutput,
    reconciled: ResolvedNode
  ) -> (placed: PlacedNode, overlay: PlacedAnimationOverlaySnapshot) {
    let placed = layout.baselinePlaced
    let animationController = draft.animationDraft.controller
    animationController.captureTransitionLayout(reconciled)
    let samples = animationController.processRealizedSamples(
      in: placed,
      transactionPlan: .init(
        base: draft.frameContext.transaction,
        segments: draft.frameContext.animationSegments),
      at: draft.animationTimestamp,
      surfaceSize: animationSurfaceSize(for: draft.frameTailInput.proposal))
    let adoption = animationController.capturePlacedTree(layout.baselinePlaced)
    var animationOverlaySnapshot = animationController.placedAnimationOverlaySnapshot(
      for: placed,
      at: draft.animationTimestamp,
      surfaceSize: animationSurfaceSize(for: draft.frameTailInput.proposal),
      adoption: adoption
    )
    animationOverlaySnapshot.placements = samples.placements
    animationOverlaySnapshot.textRolls = samples.textRolls
    animationOverlaySnapshot.tintStyles = samples.tintStyles
    animationOverlaySnapshot.foregroundStyles = samples.foregroundStyles
    animationOverlaySnapshot.opacities.merge(samples.opacities) { body, _ in body }
    animationOverlaySnapshot.rowOffsets = samples.offsets
    return (placed, animationOverlaySnapshot)
  }

  /// Whether the soundness oracles run on the frame `draft` belongs to: the
  /// decision its graph latched in `beginFrame`. The head installs the graph in
  /// the draft's resolve context before any tail stage runs.
  private static func samplesSoundnessOracles(_ draft: FrameHeadDraft) -> Bool {
    draft.resolveContext.viewGraph?.frameSampling.soundnessOracles ?? false
  }

  func renderRasterStage(
    draft: FrameHeadDraft,
    reconciledTailLayout: ReconciledFrameTailLayout
  ) -> FrameTailOutput {
    let layout = reconciledTailLayout.layout
    Self.recordLayoutShadowDivergenceIfCaught(layout.layoutShadow)
    let (placed, animationOverlaySnapshot) = prepareAnimationOverlaySnapshot(
      draft: draft,
      layout: layout,
      reconciled: reconciledTailLayout.input.canonicalResolved
    )
    var tail = frameTailRenderer.renderRaster(
      reconciledTailLayout.input,
      layout: layout,
      placed: placed,
      animationOverlaySnapshot: animationOverlaySnapshot,
      // Read the frame's graph's sampling decision here on the main actor; the
      // raster tail may run off-main, where that @MainActor state is
      // unreadable. False on release's unsampled frames → policy-only behavior.
      verifyIncrementalRasterDamage: Self.samplesSoundnessOracles(draft),
      clock: draft.clock
    )
    Self.recordIncrementalRasterMismatchIfCaught(tail.incrementalMismatch)
    tail.runtimeIssues = draft.frameTailInput.mailboxIssues.drainMailbox()
    return tail
  }

  /// F06: the incremental-vs-fresh oracle historically repaired mismatches in
  /// silence, so incomplete-damage producer bugs shipped as release-only
  /// corruption while every DEBUG run self-healed. This is the first main-actor
  /// point after the (possibly off-main) raster tail returns — record every
  /// caught mismatch on the probe's counters here.
  package static func recordIncrementalRasterMismatchIfCaught(
    _ mismatch: Rasterizer.IncrementalRasterMismatch?
  ) {
    guard let mismatch else {
      return
    }
    var detail =
      mismatch.mismatchedRows.isEmpty
      ? "incremental raster mismatch: non-cell surface state diverged from fresh raster"
      : "incremental raster mismatch: rows \(mismatch.mismatchedRows) diverged from fresh raster"
    if !mismatch.evidence.isEmpty {
      // The evidence names the trusted damage and the cells on each side so
      // a crash report can say which painter or damage producer under-reported
      // (issue #5 arrived with only the rows, which could not be acted on).
      detail += " — \(mismatch.evidence)"
    }
    detail +=
      " (the frame was repaired from the fresh raster; this DEBUG trap reports an "
      + "incomplete-damage framework bug — SWIFTTUI_SOUNDNESS_PROBE=0 disables it)"
    SoundnessProbeConfiguration.recordRasterDamageMismatch(detail)
    // The 2026-07-28 full-gate census observed zero unexpected mismatches.
    // Record first so the release trace and crash diagnostics retain context.
    #if DEBUG
      if SoundnessProbeConfiguration.isEnabled {
        assertionFailure(detail)
      }
    #endif
  }

  /// The layout shadow oracle's recording point: the first main-actor point
  /// after the (possibly off-main) layout stage returns. Exclusion currency is
  /// recorded unconditionally (T-info); a divergence records the violation and
  /// promotes to a DEBUG assertion, exactly like the raster oracle above. The
  /// production layout is never repaired — the frame ships as produced, and
  /// the alarm is the deliverable.
  ///
  /// The 2026-08-11 record-only staging is lifted: the first live catch was
  /// triaged as a FALSE ALARM (mrkdwn spacing-regression, place-only one-row
  /// divergence at `ScrollContent`, serve gate OFF). Verdict: the document
  /// `LazyVStack` measures inside the custom scroll layout's subview walk,
  /// so its windowed product is invisible to the measured-tree D12
  /// carve-out, and its estimated extent — a cross-frame running refinement
  /// a cold pass legitimately re-estimates — surfaced through placed bounds.
  /// The place walk now applies the same skip-and-count at estimate-carrying
  /// lazy containers (`lazyChildScrollEstimates`) and at ancestors whose
  /// bounds absorbed the estimate (plan 2026-08-11-002).
  package static func recordLayoutShadowDivergenceIfCaught(
    _ summary: LayoutShadowComparisonSummary?
  ) {
    guard let summary else {
      return
    }
    if summary.windowedExclusionCount > 0 {
      SoundnessProbeConfiguration.recordLayoutShadowWindowedExclusions(
        summary.windowedExclusionCount
      )
    }
    if summary.depthExclusionCount > 0 {
      SoundnessProbeConfiguration.recordLayoutShadowDepthExclusions(
        summary.depthExclusionCount
      )
    }
    guard summary.hasDivergence else {
      return
    }
    let detail =
      "layout shadow divergence: \(summary.measureDivergenceCount) measure, "
      + "\(summary.placeDivergenceCount) place; first: "
      + (summary.firstDivergenceDetail ?? "no detail recorded")
    SoundnessProbeConfiguration.recordLayoutShadowDivergence(detail)
    #if DEBUG
      if SoundnessProbeConfiguration.isEnabled {
        assertionFailure(detail)
      }
    #endif
  }

  func renderLayoutResolvingLatePreferences(
    _ draft: FrameHeadDraft
  ) -> ReconciledFrameTailLayout {
    LatePreferenceReconciliationStage(
      policy: latePreferenceReconciliationPolicy,
      projectSampledTree: { canonical in
        var sampled = canonical
        draft.animationDraft.controller.reapplyCurrentSampledTree(to: &sampled)
        return sampled
      },
      onFrameGraph: { reconcile in
        LiveViewGraphRegistry.withBound(draft.resolveContext.viewGraph?.liveGraphs, reconcile)
      }
    ).run(initialInput: draft.frameTailInput) { input in
      frameTailRenderer.renderLayout(
        input,
        clock: draft.clock,
        liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
      )
    }
  }

  func renderFrameTailDraft(
    _ draft: FrameHeadDraft
  ) async -> AsyncFrameTailDraftOutput {
    let layoutResult = await renderFrameTailLayoutStage(draft)
    guard case .output(let layoutStage, _) = layoutResult else {
      preconditionFailure("Non-cancellable frame tail unexpectedly cancelled.")
    }
    return await renderRasterStageAsync(
      draft: draft,
      layoutStage: layoutStage
    )
  }

  func renderFrameTailLayoutStage(
    _ draft: FrameHeadDraft,
    cancellation: FrameTailCancellationStrategy? = nil
  ) async -> FrameTailLayoutStageResult {
    if let cancellation {
      let cancellationToken = FrameTailJobCancellationToken()
      let layoutResult: AsyncLatePreferenceReconciliationOutput
      let initialInput = draft.frameTailInput
      if frameTailRenderer.offloadsLayout(initialInput),
        !frameTailRenderer.needsPreparedGraphDuringLayout(initialInput)
      {
        // Only `Sendable` inputs cross into the child task: the draft,
        // transaction, and confined-value table stay on the session.
        let tailRenderer = frameTailRenderer
        let clock = draft.clock
        let suspensionHooks = tailRenderer.renderSuspensionHooksSnapshot()
        let layoutSuspensionStart = clock?.now
        suspensionHooks?.onBegin?()
        async let offloadedFirstPass = tailRenderer.renderOffloadedLayoutPass(
          initialInput,
          clock: clock,
          cancellationToken: cancellationToken
        )

        await cancellation.awaitQueuedCancellationSignal(cancellationToken)
        if !Task.isCancelled,
          await cancellation.shouldCancelQueued(),
          cancellationToken.cancelBeforeStart()
        {
          _ = await offloadedFirstPass
          suspensionHooks?.onEnd?()
          return .cancelledBeforeStart
        }

        let queueExitState = await cancellationToken.waitUntilLeavesQueue()
        let firstPassResult = await offloadedFirstPass
        suspensionHooks?.onEnd?()
        let suspensionDuration =
          if let layoutSuspensionStart, let clock {
            layoutSuspensionStart.duration(to: clock.now)
          } else {
            Duration.zero
          }
        guard queueExitState != .cancelledBeforeStart else {
          return .cancelledBeforeStart
        }
        let precomputedFirstPass: AsyncFrameTailLayoutPass
        switch firstPassResult {
        case .some(.some(let layout)):
          precomputedFirstPass = AsyncFrameTailLayoutPass(
            layout: layout,
            suspensionDuration: suspensionDuration
          )
        case .some(.none):
          return .cancelledBeforeStart
        case .none:
          let inlineLayout = tailRenderer.renderLayout(
            initialInput,
            clock: clock,
            liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
          )
          precomputedFirstPass = AsyncFrameTailLayoutPass(
            layout: inlineLayout,
            suspensionDuration: suspensionDuration
          )
        }
        layoutResult = await renderLayoutResolvingLatePreferencesAsync(
          initialInput,
          precomputedFirstPass: precomputedFirstPass,
          clock: clock,
          cancellationToken: cancellationToken,
          animationController: draft.animationDraft.controller,
          suspendedHead: draft.transaction,
          liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
        )
      } else {
        // Inline layout stays on the session's isolation without a child task.
        if !Task.isCancelled,
          await cancellation.shouldCancelQueued(),
          cancellationToken.cancelBeforeStart()
        {
          return .cancelledBeforeStart
        }
        layoutResult = await renderLayoutResolvingLatePreferencesAsync(
          draft,
          cancellationToken: cancellationToken
        )
      }
      guard let reconciledLayout = layoutResult.layout else {
        return .cancelledBeforeStart
      }
      return .output(
        AsyncFrameTailLayoutStageOutput(
          frameTailInput: reconciledLayout.input,
          layout: reconciledLayout.layout,
          sampledResolved: reconciledLayout.sampledResolved,
          runtimeIssues: reconciledLayout.runtimeIssues,
          suspensionDuration: layoutResult.suspensionDuration
        ),
        cancellationToken: cancellationToken
      )
    }

    let layoutResult = await renderLayoutResolvingLatePreferencesAsync(
      draft,
      cancellationToken: nil
    )
    guard let reconciledLayout = layoutResult.layout else {
      return .cancelledBeforeStart
    }
    return .output(
      AsyncFrameTailLayoutStageOutput(
        frameTailInput: reconciledLayout.input,
        layout: reconciledLayout.layout,
        sampledResolved: reconciledLayout.sampledResolved,
        runtimeIssues: reconciledLayout.runtimeIssues,
        suspensionDuration: layoutResult.suspensionDuration
      ),
      cancellationToken: nil
    )
  }

  func renderRasterStageAsync(
    draft: FrameHeadDraft,
    layoutStage: AsyncFrameTailLayoutStageOutput,
    completionToken: FrameTailJobCancellationToken? = nil
  ) async -> AsyncFrameTailDraftOutput {
    let layout = layoutStage.layout
    Self.recordLayoutShadowDivergenceIfCaught(layout.layoutShadow)
    let (placed, animationOverlaySnapshot) = prepareAnimationOverlaySnapshot(
      draft: draft,
      layout: layout,
      reconciled: layoutStage.frameTailInput.canonicalResolved
    )
    // Only a pooled raster stage suspends the head.
    let rasterSuspends = frameTailRenderer.policyOffloads(layoutStage.frameTailInput)
    let suspensionHooks =
      rasterSuspends ? frameTailRenderer.renderSuspensionHooksSnapshot() : nil
    let rasterSuspensionStart = rasterSuspends ? draft.clock?.now : nil
    suspensionHooks?.onBegin?()
    var tail = await frameTailRenderer.renderRasterAsync(
      layoutStage.frameTailInput,
      layout: layout,
      placed: placed,
      animationOverlaySnapshot: animationOverlaySnapshot,
      // Read the graph's sampling decision on the main actor before the raster
      // tail is offloaded to the worker (see the sync path above).
      verifyIncrementalRasterDamage: Self.samplesSoundnessOracles(draft),
      clock: draft.clock
    )
    suspensionHooks?.onEnd?()
    Self.recordIncrementalRasterMismatchIfCaught(tail.incrementalMismatch)
    tail.runtimeIssues = draft.frameTailInput.mailboxIssues.drainMailbox()
    let rasterSuspensionDuration =
      if let rasterSuspensionStart, let clock = draft.clock {
        rasterSuspensionStart.duration(to: clock.now)
      } else {
        Duration.zero
      }

    let output = AsyncFrameTailDraftOutput(
      frameTailInput: layoutStage.frameTailInput,
      layout: layout,
      tail: tail,
      sampledResolved: layoutStage.sampledResolved,
      runtimeIssues: layoutStage.runtimeIssues,
      renderSuspensionDuration: layoutStage.suspensionDuration + rasterSuspensionDuration
    )
    completionToken?.markCompleted()
    return output
  }

  private func renderLayoutResolvingLatePreferencesAsync(
    _ draft: FrameHeadDraft,
    cancellationToken: FrameTailJobCancellationToken?
  ) async -> AsyncLatePreferenceReconciliationOutput {
    guard frameTailRenderer.needsPreparedGraphDuringLayout(draft.frameTailInput) else {
      // Layout needs no graph here, so the head stays suspended across it and
      // a queued pass stays cancellable. The reconcile between passes does
      // resolve into the graph, so each one makes the prepared state live for
      // its own duration. The first runs after a completed layout pass, when
      // the job has started and the head can no longer be discarded.
      return await renderLayoutResolvingLatePreferencesAsync(
        draft.frameTailInput,
        clock: draft.clock,
        cancellationToken: cancellationToken,
        animationController: draft.animationDraft.controller,
        suspendedHead: draft.transaction,
        liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
      )
    }

    // Claim the job before touching the head. The layout task is never
    // cancelled (entry 14), so its first slot can land after the coordinator
    // took cancelled-before-start and the caller discarded this head —
    // materializing then would revive a spent transaction, and a cancel
    // landing after materialize would discard the head out from under the
    // suspend in the defer below. markStarted is atomic with
    // cancelBeforeStart on the token, so claiming first makes the cancel
    // impossible and losing the claim means the head must not be touched.
    // The worker-entry markStarted stays correct as a second call
    // (already-started reports true).
    if let cancellationToken, !cancellationToken.markStarted() {
      return AsyncLatePreferenceReconciliationOutput(
        layout: nil,
        suspensionDuration: .zero
      )
    }

    draft.transaction.materializePreparedState()
    defer {
      draft.transaction.suspendPreparedState()
    }
    let layoutResult = await renderLayoutResolvingLatePreferencesAsync(
      draft.frameTailInput,
      clock: draft.clock,
      cancellationToken: cancellationToken,
      animationController: draft.animationDraft.controller,
      preparedGraph: draft.transaction,
      liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
    )
    if layoutResult.layout != nil {
      draft.transaction.recordPreparedGraphState()
    }
    return layoutResult
  }

  /// - Parameters:
  ///   - preparedGraph: The head whose prepared graph is live for this
  ///     stage, if any; it is suspended across every offloaded pass.
  ///   - suspendedHead: The head that stays suspended for this stage, if any;
  ///     each reconcile makes its prepared state live while it runs.
  private func renderLayoutResolvingLatePreferencesAsync(
    _ initialInput: FrameTailInput,
    precomputedFirstPass: AsyncFrameTailLayoutPass? = nil,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken?,
    animationController: AnimationController,
    preparedGraph: FrameHeadTransaction? = nil,
    suspendedHead: FrameHeadTransaction? = nil,
    liveGraphs: LiveViewGraphRegistry?
  ) async -> AsyncLatePreferenceReconciliationOutput {
    await LatePreferenceReconciliationStage(
      policy: latePreferenceReconciliationPolicy,
      liveGraphs: liveGraphs,
      projectSampledTree: { canonical in
        var sampled = canonical
        animationController.reapplyCurrentSampledTree(to: &sampled)
        return sampled
      },
      onFrameGraph: { reconcile in
        guard let suspendedHead else {
          return LiveViewGraphRegistry.withBound(preparedGraph?.viewGraph.liveGraphs, reconcile)
        }
        return suspendedHead.withPreparedStateLive(reconcile)
      }
    ).runAsync(
      initialInput: initialInput,
      precomputedFirstPass: precomputedFirstPass,
      shouldRelayoutLayoutRealizationSnapshot: { input in
        frameTailRenderer.canOffloadLayout(input)
      }
    ) { input in
      await renderFrameTailLayoutAsync(
        input,
        clock: clock,
        cancellationToken: cancellationToken,
        preparedGraph: preparedGraph,
        liveGraphs: liveGraphs
      )
    }
  }

  private func renderFrameTailLayoutAsync(
    _ input: FrameTailInput,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken?,
    preparedGraph: FrameHeadTransaction? = nil,
    liveGraphs: LiveViewGraphRegistry?
  ) async -> AsyncFrameTailLayoutPass {
    let suspensionHooks = frameTailRenderer.renderSuspensionHooksSnapshot()
    let layoutSuspends = frameTailRenderer.offloadsLayout(input)
    // An offloaded pass suspends the main actor, and the work that runs
    // meanwhile (a departing tab's task wake, a timer, input) must see the
    // committed graph, as it does while the raster stage is suspended. In the
    // uncommitted prepared graph a tab switch has already retired the
    // departing tab's owners, but their tasks are cancelled only when the
    // frame commits (STUI-1233). The inline passes and the reconciliation
    // steps between passes run on the main actor without suspending, so they
    // keep the prepared graph.
    let suspendedPreparedGraph =
      layoutSuspends && preparedGraph?.suspendPreparedStateForLayoutSuspension() == true
    defer {
      if suspendedPreparedGraph {
        preparedGraph?.materializePreparedStateAfterLayoutSuspension()
      }
    }
    let layoutSuspensionStart = layoutSuspends ? clock?.now : nil
    if layoutSuspends {
      suspensionHooks?.onBegin?()
    }
    let layout = await frameTailRenderer.renderLayoutAsync(
      input,
      clock: clock,
      cancellationToken: cancellationToken,
      liveGraphs: liveGraphs
    )
    if layoutSuspends {
      suspensionHooks?.onEnd?()
    }
    let layoutSuspensionDuration =
      if let layoutSuspensionStart, let clock {
        layoutSuspensionStart.duration(to: clock.now)
      } else {
        Duration.zero
      }
    return AsyncFrameTailLayoutPass(
      layout: layout,
      suspensionDuration: layoutSuspensionDuration
    )
  }
}

private func animationSurfaceSize(for proposal: ProposedSize) -> CellSize? {
  guard
    case .finite(let width) = proposal.width,
    case .finite(let height) = proposal.height
  else {
    return nil
  }

  return CellSize(width: max(0, width), height: max(0, height))
}

import SwiftTUICore
import SwiftTUIViews

struct LatePreferenceReconciliationPolicy: Sendable {
  enum BoundExceededBehavior: Sendable {
    /// Emit a runtime warning and perform one final relayout of the latest
    /// reconciled tree before committing.
    case warnAndCommitLatestReconciledLayout
  }

  static let toolbarHostRuntimeBound = Self(
    boundExceededBehavior: .warnAndCommitLatestReconciledLayout
  )

  var boundExceededBehavior: BoundExceededBehavior

  /// The current resolved tree bounds the pass budget because
  /// every relayout must be justified by at least one finite node producing a
  /// changed late-preference consumer output, plus one pass to confirm
  /// stability. A non-converging author cycle therefore scales with the current
  /// tree instead of a historical toolbar constant.
  func relayoutPassBudget(for input: FrameTailInput) -> Int {
    let root = input.sampledResolved
    let base = max(1, root.subtreeNodeCount + 1)
    let allowance = root.navigationRelayoutAllowance
    if allowance > 0 { return base + allowance }
    for realization in input.layoutPassContext.layoutDependentRealizations {
      for child in realization.children {
        let extra = child.navigationRelayoutAllowance
        if extra > 0 { return base + extra }
      }
    }
    return base
  }
}

struct AsyncFrameTailLayoutPass {
  var layout: FrameTailLayoutOutput?
  var suspensionDuration: Duration
}

struct AsyncLatePreferenceReconciliationOutput {
  var layout: ReconciledFrameTailLayout?
  var suspensionDuration: Duration
}

private enum LatePreferenceReconciliationStep {
  case finished(ReconciledFrameTailLayout)
  case needsRelayout(FrameTailInput)
}

/// Loop-bearing stage that reconciles preferences emitted by realized
/// layout-realized content before semantics, draw, raster, and commit.
struct LatePreferenceReconciliationStage {
  /// Runs one reconcile with the frame's own graph live, or returns `nil` to
  /// skip it. See ``reconcileLatePreferenceConsumers(in:placed:onFrameGraph:)``.
  typealias FrameGraphScope =
    (() -> LatePreferenceReconciliationOutput) -> LatePreferenceReconciliationOutput?

  var policy: LatePreferenceReconciliationPolicy
  /// Makes the sampled tree from a canonical tree: purely reapplies the
  /// values the animation stage already sampled. It must not advance curves
  /// or mutate animation bookkeeping.
  var projectSampledTree: (ResolvedNode) -> ResolvedNode
  /// Reconciling resolves views into the graph, so it must run against the
  /// graph this frame commits. The default runs in place: right for the
  /// one-shot renderer and for an asynchronous stage that keeps its prepared
  /// graph live. An asynchronous stage suspended back to the committed
  /// baseline supplies ``FrameHeadTransaction/withPreparedStateLive(_:)``.
  var onFrameGraph: FrameGraphScope
  /// The registry of the graph this frame resolves. The preference operations
  /// and animation values of a resolved tree are found in its table; a render
  /// of its own has no session to find them through.
  var liveGraphs: LiveViewGraphRegistry?

  init(
    policy: LatePreferenceReconciliationPolicy,
    liveGraphs: LiveViewGraphRegistry? = nil,
    projectSampledTree: @escaping (ResolvedNode) -> ResolvedNode = { $0 },
    onFrameGraph: @escaping FrameGraphScope = { $0() }
  ) {
    self.policy = policy
    self.projectSampledTree = projectSampledTree
    self.onFrameGraph = onFrameGraph
    self.liveGraphs = liveGraphs
  }

  /// Applies what `layout` realized to the canonical tree, reconciles its
  /// late consumers, and projects the sampled tree of the result.
  private func reconcile(
    _ input: FrameTailInput,
    _ layout: FrameTailLayoutOutput
  ) -> (reconciliation: LatePreferenceReconciliationOutput, sampled: ResolvedNode) {
    LiveViewGraphRegistry.withBound(liveGraphs ?? LiveViewGraphRegistry.current) {
      let realized = input.canonicalResolved.applyingLayoutDependentRealizations(
        input.layoutPassContext.layoutDependentRealizationsByIdentity
      )
      let reconciliation = reconcileConsumers(in: realized, placed: layout.baselinePlaced)
      return (reconciliation, projectSampledTree(reconciliation.resolved))
    }
  }

  private func reconcileConsumers(
    in resolved: ResolvedNode, placed: PlacedNode
  ) -> LatePreferenceReconciliationOutput {
    reconcileLatePreferenceConsumers(in: resolved, placed: placed, onFrameGraph: onFrameGraph)
  }

  func run(
    initialInput: FrameTailInput,
    renderLayout: (FrameTailInput) -> FrameTailLayoutOutput
  ) -> ReconciledFrameTailLayout {
    var accumulatedLayoutWork = LayoutWorkMetrics()
    func renderAndRecordLayout(_ input: FrameTailInput) -> FrameTailLayoutOutput {
      let layout = renderLayout(input)
      accumulatedLayoutWork.merge(layout.layoutWork)
      return layout
    }
    func applyingAccumulatedLayoutWork(
      to reconciled: ReconciledFrameTailLayout
    ) -> ReconciledFrameTailLayout {
      var reconciled = reconciled
      reconciled.layout.layoutWork = accumulatedLayoutWork
      return reconciled
    }

    var input = initialInput
    var layout = renderAndRecordLayout(input)

    let budget = policy.relayoutPassBudget(for: initialInput)
    for _ in 0..<budget {
      switch reconciliationStep(input: input, layout: layout) {
      case .finished(let reconciled):
        return applyingAccumulatedLayoutWork(to: reconciled)
      case .needsRelayout(let nextInput):
        input = nextInput
        let previousShadow = layout.layoutShadow
        layout = renderAndRecordLayout(input)
        foldLayoutShadow(previousShadow, into: &layout)
      }
    }

    let exceeded = reconciliationLimitExceeded(
      input: input,
      layout: layout,
      budget: budget,
      renderLayout: renderAndRecordLayout
    )
    return applyingAccumulatedLayoutWork(to: exceeded)
  }

  func runAsync(
    initialInput: FrameTailInput,
    precomputedFirstPass: AsyncFrameTailLayoutPass? = nil,
    shouldRelayoutLayoutRealizationSnapshot: (FrameTailInput) -> Bool = { _ in false },
    renderLayout: (FrameTailInput) async -> AsyncFrameTailLayoutPass
  ) async -> AsyncLatePreferenceReconciliationOutput {
    var input = initialInput
    var totalSuspensionDuration = Duration.zero
    var layoutPassCount = 0
    var accumulatedLayoutWork = LayoutWorkMetrics()

    func recordLayoutWork(_ layout: FrameTailLayoutOutput) {
      layoutPassCount += 1
      accumulatedLayoutWork.merge(layout.layoutWork)
    }

    func applyingAccumulatedLayoutWork(
      to reconciled: ReconciledFrameTailLayout
    ) -> ReconciledFrameTailLayout {
      guard layoutPassCount > 1 else {
        return reconciled
      }
      var reconciled = reconciled
      reconciled.layout.layoutWork = accumulatedLayoutWork
      return reconciled
    }

    var layoutPass: AsyncFrameTailLayoutPass
    if let precomputedFirstPass {
      layoutPass = precomputedFirstPass
    } else {
      layoutPass = await renderLayout(input)
    }
    totalSuspensionDuration += layoutPass.suspensionDuration
    guard var layout = layoutPass.layout else {
      return .init(layout: nil, suspensionDuration: totalSuspensionDuration)
    }
    recordLayoutWork(layout)

    let budget = policy.relayoutPassBudget(for: initialInput)
    for _ in 0..<budget {
      switch reconciliationStep(input: input, layout: layout) {
      case .finished(var reconciled):
        // Freeze the settled readers only for the worker's layout pass. The
        // projection replaces each reader with a synthetic flexible frame.
        // Feeding it through late hosts again can install that frame in the
        // live graph, changing the next head's animation inputs on reuse.
        if let frozen = reconciled.input.canonicalResolved.layoutRealizationWorkerSnapshot() {
          let workerInput = relayoutInput(basedOn: input, canonicalResolved: frozen)
          if shouldRelayoutLayoutRealizationSnapshot(workerInput) {
            let pass = await renderLayout(workerInput)
            totalSuspensionDuration += pass.suspensionDuration
            guard var workerLayout = pass.layout else {
              return .init(layout: nil, suspensionDuration: totalSuspensionDuration)
            }
            foldLayoutShadow(layout.layoutShadow, into: &workerLayout)
            recordLayoutWork(workerLayout)
            reconciled.layout = workerLayout
            workerInput.mailboxIssues.drainMailbox(into: workerInput.layoutPassContext)
            RuntimeIssuePreferenceKey.reduce(value: &reconciled.runtimeIssues) {
              workerInput.layoutPassContext.runtimeIssues
            }
          }
        }
        return .init(
          layout: applyingAccumulatedLayoutWork(to: reconciled),
          suspensionDuration: totalSuspensionDuration
        )
      case .needsRelayout(let nextInput):
        input = nextInput
        let previousShadow = layout.layoutShadow
        layoutPass = await renderLayout(input)
        totalSuspensionDuration += layoutPass.suspensionDuration
        guard let nextLayout = layoutPass.layout else {
          return .init(layout: nil, suspensionDuration: totalSuspensionDuration)
        }
        layout = nextLayout
        foldLayoutShadow(previousShadow, into: &layout)
        recordLayoutWork(layout)
      }
    }

    let exceeded = await reconciliationLimitExceededAsync(
      input: input,
      layout: layout,
      budget: budget,
      renderLayout: { input in
        let pass = await renderLayout(input)
        if let layout = pass.layout {
          recordLayoutWork(layout)
        }
        return pass
      }
    )
    totalSuspensionDuration += exceeded.suspensionDuration
    return .init(
      layout: exceeded.layout.map { applyingAccumulatedLayoutWork(to: $0) },
      suspensionDuration: totalSuspensionDuration
    )
  }

  private func reconciliationStep(
    input: FrameTailInput,
    layout: FrameTailLayoutOutput
  ) -> LatePreferenceReconciliationStep {
    let (reconciliation, sampled) = reconcile(input, layout)
    let runtimeIssues = layoutRuntimeIssues(input: input, resolved: sampled)

    if reconciliation.requiresRelayout {
      return .needsRelayout(
        relayoutInput(
          basedOn: input,
          canonicalResolved: reconciliation.resolved
        )
      )
    }

    var finalInput = input
    finalInput.canonicalResolved = reconciliation.resolved
    finalInput.sampledResolved = sampled
    return .finished(
      ReconciledFrameTailLayout(
        input: finalInput,
        layout: layout,
        sampledResolved: sampled,
        runtimeIssues: runtimeIssues
      )
    )
  }

  private func reconciliationLimitExceeded(
    input: FrameTailInput,
    layout: FrameTailLayoutOutput,
    budget: Int,
    renderLayout: (FrameTailInput) -> FrameTailLayoutOutput
  ) -> ReconciledFrameTailLayout {
    let (reconciliation, sampled) = reconcile(input, layout)
    if !reconciliation.requiresRelayout {
      var finalInput = input
      finalInput.canonicalResolved = reconciliation.resolved
      finalInput.sampledResolved = sampled
      return ReconciledFrameTailLayout(
        input: finalInput,
        layout: layout,
        sampledResolved: sampled,
        runtimeIssues: layoutRuntimeIssues(input: input, resolved: sampled)
      )
    }

    switch policy.boundExceededBehavior {
    case .warnAndCommitLatestReconciledLayout:
      let finalInput = relayoutInput(
        basedOn: input,
        canonicalResolved: reconciliation.resolved
      )
      var finalLayout = renderLayout(finalInput)
      foldLayoutShadow(layout.layoutShadow, into: &finalLayout)
      return finalLayoutAfterBoundExceeded(
        input: finalInput,
        layout: finalLayout,
        budget: budget
      )
    }
  }

  private func reconciliationLimitExceededAsync(
    input: FrameTailInput,
    layout: FrameTailLayoutOutput,
    budget: Int,
    renderLayout: (FrameTailInput) async -> AsyncFrameTailLayoutPass
  ) async -> AsyncLatePreferenceReconciliationOutput {
    let (reconciliation, sampled) = reconcile(input, layout)
    if !reconciliation.requiresRelayout {
      var finalInput = input
      finalInput.canonicalResolved = reconciliation.resolved
      finalInput.sampledResolved = sampled
      return .init(
        layout: ReconciledFrameTailLayout(
          input: finalInput,
          layout: layout,
          sampledResolved: sampled,
          runtimeIssues: layoutRuntimeIssues(input: input, resolved: sampled)
        ),
        suspensionDuration: .zero
      )
    }

    let finalInput = relayoutInput(
      basedOn: input,
      canonicalResolved: reconciliation.resolved
    )
    let finalLayoutPass = await renderLayout(finalInput)
    guard var finalLayout = finalLayoutPass.layout else {
      return .init(layout: nil, suspensionDuration: finalLayoutPass.suspensionDuration)
    }
    foldLayoutShadow(layout.layoutShadow, into: &finalLayout)
    return .init(
      layout: finalLayoutAfterBoundExceeded(
        input: finalInput,
        layout: finalLayout,
        budget: budget
      ),
      suspensionDuration: finalLayoutPass.suspensionDuration
    )
  }

  private func finalLayoutAfterBoundExceeded(
    input: FrameTailInput,
    layout: FrameTailLayoutOutput,
    budget: Int
  ) -> ReconciledFrameTailLayout {
    let (reconciliation, sampled) = reconcile(input, layout)
    var finalInput = input
    finalInput.canonicalResolved = reconciliation.resolved
    finalInput.sampledResolved = sampled
    return ReconciledFrameTailLayout(
      input: finalInput,
      layout: layout,
      sampledResolved: sampled,
      runtimeIssues: layoutRuntimeIssues(input: input, resolved: sampled) + [
        latePreferenceReconciliationLimitIssue(
          rootIdentity: input.rootIdentity,
          relayoutPassBudget: budget
        )
      ]
    )
  }

  private func relayoutInput(
    basedOn input: FrameTailInput,
    canonicalResolved: ResolvedNode
  ) -> FrameTailInput {
    let sampled = projectSampledTree(canonicalResolved)
    let layoutPassContext = LayoutPassContext(
      customLayoutCacheStore: input.layoutPassContext.customLayoutCacheStore,
      layoutReuse: input.retained.layoutReuse,
      invalidatedIdentities: input.layoutPassContext.invalidatedIdentities,
      customLayoutCompatibilityDepthLimit:
        LayoutPassContext.mainActorCustomLayoutCompatibilityDepthLimit,
      retainedValidationRecorder:
        input.layoutPassContext.retainedValidationRecorder == nil ? nil : .init()
    )
    layoutPassContext.reuseReconciledBoundaries(
      from: input.layoutPassContext, in: canonicalResolved)
    // The relayout reports the same frame: the dispatch-time issues it
    // already drained belong in the new pass's channel too.
    input.mailboxIssues.record(into: layoutPassContext)
    return FrameTailInput(
      generation: input.generation,
      canonicalResolved: canonicalResolved,
      sampledResolved: sampled,
      proposal: input.proposal,
      rootIdentity: input.rootIdentity,
      retained: input.retained,
      layoutPassContext: layoutPassContext,
      layoutContentTable: input.layoutContentTable,
      graphAnimationInputToken: input.graphAnimationInputToken,
      evaluatedNodeIDs: input.evaluatedNodeIDs,
      animationRedrawIdentities: input.animationRedrawIdentities,
      animationSegmentTargetIdentities: input.animationSegmentTargetIdentities,
      verifyLayoutShadow: input.verifyLayoutShadow,
      mailboxIssues: input.mailboxIssues,
      boundsRasterSurfaceToProposal: input.boundsRasterSurfaceToProposal
    )
  }
}

/// Every reconciliation pass runs its own sampled shadow comparison; a
/// divergence caught by an intermediate pass must survive to the recording
/// point even though only the final pass's layout output ships.
private func foldLayoutShadow(
  _ previous: LayoutShadowComparisonSummary?,
  into layout: inout FrameTailLayoutOutput
) {
  guard var merged = previous else {
    return
  }
  if let current = layout.layoutShadow {
    merged.merge(current)
  }
  layout.layoutShadow = merged
}

func layoutRuntimeIssues(
  input: FrameTailInput,
  resolved: ResolvedNode
) -> [RuntimeIssue] {
  // Lazy rows may resolve styles during layout, after the frame-head drain.
  // Consume their diagnostics into this pass so they neither disappear from
  // this frame nor leak into an unrelated renderer's next frame.
  input.mailboxIssues.drainMailbox(into: input.layoutPassContext)
  // The frame head can already have buffered an issue which also reaches
  // the root through a view. Preserve both channels until this pass finishes,
  // then keep the first occurrence of each equal issue.
  var issues = input.layoutPassContext.runtimeIssues
  RuntimeIssuePreferenceKey.reduce(value: &issues) {
    resolved.duplicateEntityIdentityRuntimeIssues()
  }
  RuntimeIssuePreferenceKey.reduce(value: &issues) {
    resolved.preferenceValues[RuntimeIssuePreferenceKey.self]
  }
  let unhostedToolbarItems = resolved.preferenceValues[ToolbarItemsPreferenceKey.self]
  guard !unhostedToolbarItems.isEmpty else {
    return issues
  }

  let titles =
    unhostedToolbarItems
    .map(\.title)
    .filter { !$0.isEmpty }
  let titleSummary =
    if titles.isEmpty {
      ""
    } else {
      " Items: \(titles.joined(separator: ", "))."
    }
  let sourceIdentity =
    unhostedToolbarItems.compactMap(\.sourceIdentity).first ?? resolved.identity
  let unhostedIssue = RuntimeIssue(
    severity: .warning,
    code: .Toolbar.unhostedItems, origin: .app,
    message:
      "\(unhostedToolbarItems.count) toolbar item(s) reached the scene root without an enclosing `ToolbarView`. The item(s) were not rendered.\(titleSummary)",
    identity: sourceIdentity
  )
  RuntimeIssuePreferenceKey.reduce(value: &issues) { [unhostedIssue] }
  return issues
}

private func latePreferenceReconciliationLimitIssue(
  rootIdentity: Identity,
  relayoutPassBudget: Int
) -> RuntimeIssue {
  RuntimeIssue(
    severity: .warning,
    code: .LatePreference.reconciliationLimitExceeded, origin: .app,
    message:
      "Late preference reconciliation did not converge within the \(relayoutPassBudget)-pass tree-derived budget; the frame was committed after one final relayout of the latest reconciled tree.",
    identity: rootIdentity
  )
}

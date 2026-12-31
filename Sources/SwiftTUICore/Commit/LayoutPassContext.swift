import Synchronization

// Layout-pass context and its supporting value types.
//
// `LayoutPassContext` carries the mutable per-frame state the layout engine
// threads through a measure/place pass: scroll viewport context, work metrics,
// worker custom-layout cache updates, and the custom-layout compatibility
// boundary stack. `ScrollViewportContext`, `CustomLayoutCompatibilityPhase`,
// and `WorkerCustomLayoutCacheUpdate` are its companions.
//
// The read-only retained-frame query types this file was once named for now
// live in `RetainedFrameQueries.swift`.

package struct ScrollViewportContext: Equatable, Sendable {
  package var scrollIdentity: Identity?
  package var axes: AxisSet
  package var viewportRect: CellRect
  package var contentOffset: CellPoint

  package init(
    axes: AxisSet,
    viewportRect: CellRect,
    contentOffset: CellPoint,
    scrollIdentity: Identity? = nil
  ) {
    self.scrollIdentity = scrollIdentity
    self.axes = axes
    self.viewportRect = viewportRect
    self.contentOffset = contentOffset
  }
}

/// The viewport a scroll layout declares for its content's MEASUREMENT
/// (proposal 2026-07-13-002 Stage 2.2). Measurement runs before placement,
/// so no absolute rect exists yet — the hint carries the scrollable axes,
/// the requested (unclamped) content offset, and the viewport's main-axis
/// length as known from the scroll layout's own proposal. Lazy containers
/// use it to bound realization/measurement to the visible band plus
/// overscan; the offset is unclamped by design (clamping needs the content
/// size, which is what measurement is computing) — the window math clamps
/// to the content range itself.
package struct MeasureViewportHint: Equatable, Sendable {
  /// Non-nil when the offset has been converted to the indexed container's local space.
  package var indexedContainerContentOrigin: CellPoint?
  package var scrollIdentity: Identity?
  package var axes: AxisSet
  package var contentOffset: CellPoint
  package var viewportSize: CellSize

  package init(
    axes: AxisSet,
    contentOffset: CellPoint,
    viewportSize: CellSize,
    scrollIdentity: Identity? = nil
  ) {
    self.scrollIdentity = scrollIdentity
    self.axes = axes
    self.contentOffset = contentOffset
    self.viewportSize = viewportSize
  }
}

/// What a layout pass context exists FOR (plan 2026-08-11-004). The main
/// measure/place pass is the only purpose whose work metrics reach the frame
/// diagnostic record and the branching-factor ledger; scratch passes (the
/// size-stability pre-pass, the layout shadow oracle) keep their counters on
/// their own context and merge back only what they explicitly choose to.
package enum LayoutPassPurpose: Sendable {
  /// The production measure/place pass, including late-preference relayouts.
  case main
  /// The size-stability cutoff's certificate pre-pass (plan 2026-08-11-002).
  case sizeStabilityPrePass
  /// The layout shadow oracle's observe-only fresh pass.
  case shadowOracle
}

package final class LayoutPassContext: Sendable {
  /// The first indexed container owns the lazy-stack hint for this scroll.
  /// Hosted siblings can also window because placement checks the offset in
  /// their own coordinate space. Descendants still defer to a claimed
  /// ancestor. Identity keeps a flexibility re-measure on the same window.
  private struct MeasureViewportHintEntry: Sendable {
    var hint: MeasureViewportHint
    var claimedBy: Identity?
    var hostedSiblingClaims: [Identity] = []
  }

  private struct MutableState: Sendable {
    var estimatedMeasurementCount = 0
    var scrollViewportContext: ScrollViewportContext?
    var measureViewportHints: [MeasureViewportHintEntry]
    /// One frame per in-flight custom-layout `measureContainer`, innermost
    /// last (plan 2026-08-11-006 Stage 0): author `sizeThatFits` probes
    /// record `(child, proposal)` into the top frame, and the `.custom`
    /// measure case drains it into the container's issued-proposal
    /// snapshot. Empty outside custom measurement, so placement-phase
    /// probes drop silently.
    var issuedProposalProbeFrames: [[Identity: [ProposedSize]]] = []
    /// Per-pass answers of the custom-layout container hooks
    /// (plan 2026-08-31-001): a container's declared outer spacing per
    /// identity, and its explicit alignment answers per identity, proposal,
    /// and guide. The stack engine asks for spacing from many sites per
    /// parent measure and a parent reads a guide once per placement, so the
    /// author hook runs once per question per pass. Living on the pass
    /// context rather than on the layout proxy makes the memo's lifetime
    /// exactly one pass — no stale answer can survive into a later frame.
    var customLayoutSpacingMemo: [Identity: Spacing] = [:]
    var customLayoutAlignmentMemo: [CustomLayoutAlignmentMemoKey: (value: Int, isHalfCell: Bool)?] =
      [:]
    var workMetrics: LayoutWorkMetrics
    var workerCustomLayoutCacheUpdates: [WorkerCustomLayoutCacheUpdate]
    /// Realizations this pass placed, in first-use order.
    var layoutDependentRealizations: [LayoutDependentContentRealization]
    var reconciledBoundaries:
      [Identity: (LayoutDependentContentHandle, LayoutDependentContentRealization)] = [:]
    /// Realizations the pass may place from before this frame's layout: the
    /// seeded ones (late-preference reruns, the shadow oracle's production
    /// records). Serving one counts as a realization cache hit.
    var availableLayoutRealizations: [LayoutDependentContentRealization]
    /// Realizations the frame head produced for this frame's own requests.
    var fulfilledLayoutRealizations: [LayoutDependentContentRealization] = []
    /// Content this pass needed and the frame head has not realized yet.
    var realizationRequests = LayoutRealizationRequests()
    var deniedLayoutRealizationBoundaries: Set<Identity>
    var patchedMeasureSession: LayoutReuseSession?
    var placedFrameTable: PlacedFrameTable
    var customLayoutCompatibilityDepth: Int
    var customLayoutCompatibilityDepthLimit: Int
    var runtimeIssues: [RuntimeIssue]
  }

  /// The conservative nesting budget for native layout-engine re-entry:
  /// custom-layout compatibility recursion and hosted-collection
  /// (`List`/`Table`) windowed row measurement share one counter, because
  /// they consume the same real stack. Each nesting level re-enters the
  /// engine on the native stack. Keeping the sizing and finish frames off the
  /// re-entry chain reduced a debug custom-layout level to about 32 KiB.
  /// This default accounts for the smallest stacks a pass can run on,
  /// the ~512 KiB frame-tail dispatch worker and cooperative-pool threads
  /// that call the engine directly.
  package static let defaultCustomLayoutCompatibilityDepthLimit = 4

  /// The nesting budget for passes guaranteed to run on the main thread
  /// (~8 MiB stack): the composed render pipeline's entry points are all
  /// main-actor, and trees nested deeper than the worker budget are
  /// disqualified from worker offload, so the pipeline's pass context can
  /// afford real-world nesting like one split-pane layout per split.
  /// WASI keeps the conservative default: it runs everything inline
  /// on one small wasm stack with no offload worker.
  package static let mainActorCustomLayoutCompatibilityDepthLimit: Int = {
    #if os(WASI)
      defaultCustomLayoutCompatibilityDepthLimit
    #else
      24
    #endif
  }()

  package let purpose: LayoutPassPurpose
  /// The renderer-owned persistent author-cache store (plan 2026-08-11-004
  /// Stage 2), or `nil` for scratch passes (the shadow oracle, the
  /// size-stability pre-pass) and when `SWIFTTUI_PERSISTENT_LAYOUT_CACHE=0`
  /// disables persistence: a nil store means custom layouts fall back to
  /// per-pass `makeCache`, the pre-Stage-2 behavior.
  package let customLayoutCacheStore: CustomLayoutCacheStore?
  package let layoutReuse: LayoutReuseSession?
  package let invalidatedIdentities: Set<Identity>
  /// A previous-frame session consulted ONLY by the custom-layout
  /// hysteresis-seeding seam (`RetainedMeasurementSeedableLayout`) and the
  /// hosted collections' retained tall-row heights and lazy-stack origin hints when `layoutReuse` is
  /// absent. The layout shadow oracle's scratch context
  /// carries the production session here so the fresh pass evaluates the same
  /// hysteresis inputs (for example `ScrollViewLayout`'s converged
  /// indicator-inset seed, which selects among bistable fixed points) while
  /// every product-reuse tier stays disabled. Seeds are, by the seam's
  /// contract, verified in-pass by fresh measurement, so this cannot hide an
  /// unsound product serve from the oracle.
  package let measurementSeedSession: LayoutReuseSession?
  /// `false` for observe-only passes (the layout shadow oracle's scratch
  /// context): realizing layout-dependent content resolves authored closures
  /// against the live graph — reading AND writing it — so a shadow pass must
  /// consume the production pass's realizations instead of realizing anew.
  private let allowsLiveLayoutRealization: Bool
  private let state: Mutex<MutableState>
  /// Mirrors `!realizationRequests.isEmpty`, read on every scheduled
  /// measurement (see ``abandonsRemainingMeasurement``).
  private let recordedRealizationRequest = Atomic<Bool>(false)
  /// Set for a pass that is committed with placeholders after the pass
  /// limit, which must measure everything it can.
  private let measuresPastRealizationRequests = Atomic<Bool>(false)
  package let retainedValidationRecorder: RetainedValidationRecorder?

  package init(
    purpose: LayoutPassPurpose = .main,
    customLayoutCacheStore: CustomLayoutCacheStore? = nil,
    layoutReuse: LayoutReuseSession? = nil,
    invalidatedIdentities: Set<Identity> = [],
    scrollViewportContext: ScrollViewportContext? = nil,
    customLayoutCompatibilityDepthLimit: Int = defaultCustomLayoutCompatibilityDepthLimit,
    measurementSeedSession: LayoutReuseSession? = nil,
    seededLayoutRealizations: [LayoutDependentContentRealization]? = nil,
    retainedValidationRecorder: RetainedValidationRecorder? = nil
  ) {
    self.retainedValidationRecorder = retainedValidationRecorder
    self.purpose = purpose
    self.customLayoutCacheStore = customLayoutCacheStore
    self.layoutReuse = layoutReuse
    self.invalidatedIdentities = invalidatedIdentities
    self.measurementSeedSession = measurementSeedSession
    allowsLiveLayoutRealization = seededLayoutRealizations == nil
    var initial = Self.freshState(
      scrollViewportContext: scrollViewportContext,
      customLayoutCompatibilityDepthLimit: customLayoutCompatibilityDepthLimit
    )
    initial.layoutDependentRealizations = seededLayoutRealizations ?? []
    initial.availableLayoutRealizations = seededLayoutRealizations ?? []
    state = .init(initial)
  }

  private static func freshState(
    scrollViewportContext: ScrollViewportContext?,
    customLayoutCompatibilityDepthLimit: Int
  ) -> MutableState {
    MutableState(
      scrollViewportContext: scrollViewportContext,
      measureViewportHints: [],
      workMetrics: .init(),
      workerCustomLayoutCacheUpdates: [],
      layoutDependentRealizations: [],
      availableLayoutRealizations: [],
      deniedLayoutRealizationBoundaries: [],
      patchedMeasureSession: nil,
      placedFrameTable: .init(diagnosticsRecorder: GeometryResolutionDiagnosticsRecorder()),
      customLayoutCompatibilityDepth: 0,
      customLayoutCompatibilityDepthLimit: customLayoutCompatibilityDepthLimit,
      runtimeIssues: []
    )
  }

  /// Content this pass needed and the frame head has not realized yet. A
  /// pass with requests is incomplete: its products are built on
  /// placeholders and must be discarded.
  package var realizationRequests: LayoutRealizationRequests {
    state.withLock { $0.realizationRequests }
  }

  /// How many times this frame's layout has been rerun for realization.
  package var realizationRerunCount: Int {
    state.withLock { $0.workMetrics.layoutRealizationReruns }
  }

  package var hasRealizationRequests: Bool {
    recordedRealizationRequest.load(ordering: .relaxed)
  }

  /// Whether measurement should stop computing and answer placeholders: a
  /// pass that has recorded a request is discarded, so whatever it would
  /// still measure is wasted. The requests recorded so far are fulfilled
  /// and the rerun continues from there.
  package var abandonsRemainingMeasurement: Bool {
    recordedRealizationRequest.load(ordering: .relaxed)
      && !measuresPastRealizationRequests.load(ordering: .relaxed)
  }

  /// For the pass committed after the pass limit: keep measuring past
  /// requests so the frame shows everything that is realized.
  package func measurePastRealizationRequests() {
    measuresPastRealizationRequests.store(true, ordering: .relaxed)
  }

  package func recordIndexedChildRealizationRequest(_ request: IndexedChildRealizationRequest) {
    state.withLock { $0.realizationRequests.append(request) }
    recordedRealizationRequest.store(true, ordering: .relaxed)
  }

  /// What a frame's layout had recorded before its first pass: the state a
  /// realization rerun returns to.
  package struct RealizationBaseline: Sendable {
    fileprivate var runtimeIssueCount: Int
    fileprivate var workMetrics: LayoutWorkMetrics
  }

  /// Captured before a frame's first layout pass, for
  /// ``prepareForRealizationRerun(fulfilled:restoring:)``.
  package var realizationBaseline: RealizationBaseline {
    state.withLock {
      RealizationBaseline(runtimeIssueCount: $0.runtimeIssues.count, workMetrics: $0.workMetrics)
    }
  }

  /// Resets this context for another pass of the same frame after the frame
  /// head fulfilled `realizationRequests`. Everything a pass accumulates is
  /// dropped, except the realizations available to the next pass (now
  /// including `fulfilled`), what was recorded before the first pass
  /// (`baseline`), the realization counters, and the caller's scroll context
  /// and pushed measure hints (balanced passes leave those as they were
  /// before the pass). The other work metrics describe the committed pass;
  /// `layoutRealizationDiscardedMeasures` keeps the discarded passes' cost.
  package func prepareForRealizationRerun(
    fulfilled: [LayoutDependentContentRealization],
    restoring baseline: RealizationBaseline
  ) {
    state.withLock { state in
      var next = Self.freshState(
        scrollViewportContext: state.scrollViewportContext,
        customLayoutCompatibilityDepthLimit: state.customLayoutCompatibilityDepthLimit
      )
      // Between the frame tail's passes no hint is pushed; a caller that
      // drives passes inside its own pushed hint keeps it, unclaimed.
      next.measureViewportHints = state.measureViewportHints.map {
        MeasureViewportHintEntry(hint: $0.hint)
      }
      next.availableLayoutRealizations = state.availableLayoutRealizations
      // Late consumers already reconciled these. Realizing them again would
      // undo that, and a navigation path would never get past its first level.
      next.reconciledBoundaries = state.reconciledBoundaries
      next.fulfilledLayoutRealizations = state.fulfilledLayoutRealizations + fulfilled
      next.placedFrameTable = .init(
        diagnosticsRecorder: GeometryResolutionDiagnosticsRecorder(
          carryingContentResolutionFrom: state.placedFrameTable.diagnosticsRecorder
        )
      )
      next.runtimeIssues = Array(state.runtimeIssues.prefix(baseline.runtimeIssueCount))
      let discarded = state.workMetrics
      next.workMetrics = baseline.workMetrics
      next.workMetrics.layoutRealizationReruns = discarded.layoutRealizationReruns + 1
      next.workMetrics.layoutRealizationRequestsFulfilled =
        discarded.layoutRealizationRequestsFulfilled + state.realizationRequests.count
      next.workMetrics.layoutDependentRealizations =
        discarded.layoutDependentRealizations + fulfilled.count
      next.workMetrics.layoutRealizationDiscardedMeasures =
        discarded.layoutRealizationDiscardedMeasures
        + max(0, discarded.measuredNodesComputed - baseline.workMetrics.measuredNodesComputed)
      state = next
    }
    recordedRealizationRequest.store(false, ordering: .relaxed)
  }

  /// Counts approximate serves, including author sizing probes whose products
  /// do not appear in the custom container's pre-measured child array.
  package var estimatedMeasurementCount: Int {
    state.withLock { $0.estimatedMeasurementCount }
  }

  package func recordEstimatedMeasurement() {
    state.withLock { $0.estimatedMeasurementCount += 1 }
  }

  package var scrollViewportContext: ScrollViewportContext? {
    state.withLock { $0.scrollViewportContext }
  }

  /// Carries the current work-stack viewport across native custom-layout re-entry.
  package func withScrollViewportContext<Result>(
    _ viewport: ScrollViewportContext?, _ body: () -> Result
  ) -> Result {
    let previous = state.withLock {
      let previous = $0.scrollViewportContext
      $0.scrollViewportContext = viewport
      return previous
    }
    defer { state.withLock { $0.scrollViewportContext = previous } }
    return body()
  }

  /// The custom-layout re-entry budget this context was constructed with. The
  /// layout shadow oracle reads it so a scratch shadow context inherits the
  /// production pass's budget rather than silently downgrading a main-actor
  /// pass to the worker limit.
  package var customLayoutCompatibilityDepthLimit: Int {
    state.withLock { $0.customLayoutCompatibilityDepthLimit }
  }

  /// The innermost measure-viewport hint, or `nil` outside any scroll
  /// layout's content measurement. Hints are scoped: a scroll layout pushes
  /// before measuring its content and pops after, so a nested scroll's hint
  /// shadows the outer one for exactly the inner content's measurement. A
  /// layout pass is sequential (one work stack, one thread at a time — the
  /// frame tail may run on a worker, but never concurrently with another
  /// pass on the same context), which is what makes a scoped stack sound
  /// here.
  package var currentMeasureViewportHint: MeasureViewportHint? {
    state.withLock { $0.measureViewportHints.last?.hint }
  }

  /// Claims the innermost hint for an indexed container. A hosted sibling
  /// can share the hint with containers outside its own subtree.
  package func claimCurrentMeasureViewportHint(
    for identity: Identity, allowsHostedSibling: Bool = false
  ) -> MeasureViewportHint? {
    state.withLock {
      guard let last = $0.measureViewportHints.indices.last else {
        return nil
      }
      switch $0.measureViewportHints[last].claimedBy {
      case nil:
        $0.measureViewportHints[last].claimedBy = identity
        return $0.measureViewportHints[last].hint
      case identity:
        return $0.measureViewportHints[last].hint
      case let owner? where allowsHostedSibling:
        // Hosted siblings validate their own displacement at placement. Nested
        // indexed content still belongs to its outermost window.
        let others = $0.measureViewportHints[last].hostedSiblingClaims
        if others.contains(identity) { return $0.measureViewportHints[last].hint }
        guard !owner.isAncestor(of: identity), !identity.isAncestor(of: owner),
          !others.contains(where: { $0.isAncestor(of: identity) || identity.isAncestor(of: $0) })
        else { return nil }
        $0.measureViewportHints[last].hostedSiblingClaims.append(identity)
        return $0.measureViewportHints[last].hint
      default:
        return nil
      }
    }
  }

  /// The innermost hint when `identity` holds its claim, read without
  /// claiming. An exhaustive lazy product records it (`claimedHint`): the
  /// stack claimed a hint it could not window, so the product is valid only
  /// for that hint.
  package func currentMeasureViewportHint(
    claimedBy identity: Identity
  ) -> MeasureViewportHint? {
    state.withLock {
      guard let last = $0.measureViewportHints.last, last.claimedBy == identity else {
        return nil
      }
      return last.hint
    }
  }

  package func pushMeasureViewportHint(_ hint: MeasureViewportHint) {
    state.withLock {
      $0.measureViewportHints.append(.init(hint: hint, claimedBy: nil))
    }
  }

  package func popMeasureViewportHint() {
    state.withLock {
      precondition(
        !$0.measureViewportHints.isEmpty,
        "measure viewport hint stack underflow"
      )
      $0.measureViewportHints.removeLast()
    }
  }

  package func withMeasureViewportHint<Result>(
    _ hint: MeasureViewportHint?,
    _ body: () -> Result
  ) -> Result {
    guard let hint else {
      return body()
    }
    pushMeasureViewportHint(hint)
    defer { popMeasureViewportHint() }
    return body()
  }

  package var workMetrics: LayoutWorkMetrics {
    state.withLock {
      var metrics = $0.workMetrics
      metrics.retainedValidation = retainedValidationRecorder?.snapshot
      metrics.geometryResolutionDiagnostics = $0.placedFrameTable.geometryResolutionDiagnostics
      return metrics
    }
  }

  package var workerCustomLayoutCacheUpdates: [WorkerCustomLayoutCacheUpdate] {
    state.withLock { $0.workerCustomLayoutCacheUpdates }
  }

  package var runtimeIssues: [RuntimeIssue] {
    state.withLock { $0.runtimeIssues }
  }

  /// The realizations this pass produced (or was seeded with), in record
  /// order. The layout shadow oracle seeds its scratch context with the
  /// production pass's records so the fresh pass places the same realized
  /// children without touching the live graph.
  package var layoutDependentRealizations: [LayoutDependentContentRealization] {
    state.withLock { $0.layoutDependentRealizations }
  }

  /// Boundaries an observe-only pass could not realize because its seeded
  /// memo did not cover them. Expected empty in practice; the oracle excludes
  /// these subtrees from comparison instead of reporting shape noise.
  package var deniedLayoutRealizationBoundaries: Set<Identity> {
    state.withLock { $0.deniedLayoutRealizationBoundaries }
  }

  /// Installs the measure cutoff's derived session (plan 2026-08-11-002 D4):
  /// the measure pass reads the patched copy through
  /// ``measureSessionForReuse`` while the place pass, the damage resolver,
  /// and diagnostics keep ``layoutReuse``. Installed once by the tail's
  /// pre-pass before the main measure; late-preference relayouts build fresh
  /// contexts, so the patched view never leaks across passes.
  package func installPatchedMeasureSession(_ session: LayoutReuseSession) {
    state.withLock {
      precondition(
        $0.patchedMeasureSession == nil,
        "the patched measure session is installed at most once per pass"
      )
      $0.patchedMeasureSession = session
    }
  }

  /// The session the measure pass's reuse gates consult: the cutoff's
  /// patched derived session when installed, the frame's layout reuse session
  /// otherwise.
  package var measureSessionForReuse: LayoutReuseSession? {
    state.withLock { $0.patchedMeasureSession } ?? layoutReuse
  }

  package var layoutDependentRealizationsByIdentity: [Identity: [ResolvedNode]] {
    state.withLock { state in
      state.layoutDependentRealizations.reduce(into: [:]) { result, realization in
        result[realization.signature.boundaryIdentity] = realization.children
      }
    }
  }

  package var placedFrameTable: PlacedFrameTable {
    state.withLock { $0.placedFrameTable }
  }

  package func updateWorkMetrics(
    _ update: (inout LayoutWorkMetrics) -> Void
  ) {
    state.withLock { update(&$0.workMetrics) }
  }

  /// Branching-oracle issue-site counters (plan 2026-08-11-004 Stage 0) as
  /// plain methods rather than `updateWorkMetrics` closures: the author-probe
  /// and placement call sites sit on frames that stay live across
  /// custom-layout re-entry on the small frame-tail worker stack, and a
  /// closure context there is a per-nesting-level stack cost in -Onone.
  package func recordCustomChildMeasureRequest(
    grade: MeasurementGrade,
    childIdentity: Identity,
    proposal: ProposedSize
  ) {
    state.withLock {
      $0.workMetrics.branching.customChildMeasureRequests += 1
      if grade == .probe {
        $0.workMetrics.branching.customChildMeasureRequestsProbe += 1
      }
      if let top = $0.issuedProposalProbeFrames.indices.last {
        $0.issuedProposalProbeFrames[top][childIdentity, default: []].append(proposal)
      }
    }
  }

  package func pushIssuedProposalProbeFrame() {
    state.withLock { $0.issuedProposalProbeFrames.append([:]) }
  }

  /// The memoized container-spacing answer for `identity` in this pass, if
  /// the hook already ran (plan 2026-08-31-001).
  package func customLayoutSpacingMemo(for identity: Identity) -> Spacing? {
    state.withLock { $0.customLayoutSpacingMemo[identity] }
  }

  package func recordCustomLayoutSpacingMemo(_ spacing: Spacing, for identity: Identity) {
    state.withLock { $0.customLayoutSpacingMemo[identity] = spacing }
  }

  /// The memoized explicit-alignment answer for `key` in this pass, as an
  /// exact guide position. The outer optional is presence; the inner is the
  /// hook's answer (`nil` = "use the guide's default").
  package func customLayoutAlignmentMemo(
    for key: CustomLayoutAlignmentMemoKey
  ) -> (value: Int, isHalfCell: Bool)?? {
    state.withLock { $0.customLayoutAlignmentMemo[key] }
  }

  package func recordCustomLayoutAlignmentMemo(
    _ value: (value: Int, isHalfCell: Bool)?,
    for key: CustomLayoutAlignmentMemoKey
  ) {
    state.withLock { $0.customLayoutAlignmentMemo[key] = value }
  }

  package func popIssuedProposalProbeFrame() {
    state.withLock {
      precondition(
        !$0.issuedProposalProbeFrames.isEmpty,
        "issued-proposal probe frame underflow"
      )
      $0.issuedProposalProbeFrames.removeLast()
    }
  }

  /// The innermost custom container's recorded author probes, or `nil`
  /// outside custom measurement.
  package func currentIssuedProposalProbes() -> [Identity: [ProposedSize]]? {
    state.withLock { $0.issuedProposalProbeFrames.last }
  }

  package func recordCustomPlacementChildMeasureRequests(_ count: Int) {
    state.withLock {
      $0.workMetrics.branching.customPlacementChildMeasureRequests += count
    }
  }

  package func recordWorkerCustomLayoutCacheUpdate(
    _ update: WorkerCustomLayoutCacheUpdate
  ) {
    state.withLock { $0.workerCustomLayoutCacheUpdates.append(update) }
  }

  /// Records a resolve-authored runtime issue into this frame's issue set —
  /// the merge channel for graph-buffered issues (`ViewGraph.
  /// frameRuntimeIssues`) that have no resolved node to ride a preference
  /// on. Deduplicated like the layout-authored issue sites.
  package func recordRuntimeIssue(_ issue: RuntimeIssue) {
    RuntimeIssueTrap.check(issue)
    state.withLock { state in
      if !state.runtimeIssues.contains(issue) {
        state.runtimeIssues.append(issue)
      }
    }
  }

  package func recordPlacedFrame(
    viewNodeID: ViewNodeID? = nil,
    identity: Identity,
    bounds: CellRect,
    clipsToBounds: Bool = false,
    namedCoordinateSpace: NamedCoordinateSpace?
  ) {
    state.withLock {
      $0.placedFrameTable.record(
        viewNodeID: viewNodeID,
        identity: identity,
        bounds: bounds,
        clipsToBounds: clipsToBounds,
        namedCoordinateSpace: namedCoordinateSpace
      )
    }
  }

  package func recordPlacedFrames(
    in node: PlacedNode
  ) {
    state.withLock {
      var work = [node]
      while let current = work.popLast() {
        $0.placedFrameTable.record(
          viewNodeID: current.viewNodeID,
          identity: current.identity,
          bounds: current.bounds,
          clipsToBounds: current.drawMetadata.clipsToBounds,
          namedCoordinateSpace: current.semanticMetadata.namedCoordinateSpace
        )
        work.append(contentsOf: current.children.reversed())
      }
    }
  }

  package func recordPlacedFrameFragment(
    _ fragment: PlacedFrameTableFragment
  ) {
    state.withLock {
      $0.workMetrics.placedFrameTableEntriesReused += $0.placedFrameTable.record(fragment)
    }
  }

  package func enterCustomLayoutCompatibilityBoundary(
    identity: Identity,
    debugName: String,
    phase: CustomLayoutCompatibilityPhase
  ) -> Bool {
    state.withLock { state in
      guard state.customLayoutCompatibilityDepth < state.customLayoutCompatibilityDepthLimit else {
        let issue = RuntimeIssue(
          severity: .error,
          code: .Layout.customLayoutDepthLimitExceeded, origin: .app,
          message:
            "Layout engine re-entry (\(phase.rawValue)) of \(debugName) exceeded the compatibility depth "
            + "limit of \(state.customLayoutCompatibilityDepthLimit).",
          identity: identity
        )
        if !state.runtimeIssues.contains(issue) {
          state.runtimeIssues.append(issue)
        }
        return false
      }

      state.customLayoutCompatibilityDepth += 1
      return true
    }
  }

  /// Records one placement child/measurement mismatch (F166): a placement
  /// request saw a different number of resolved children than measurements
  /// (or an allocation snapshot indexed a different child count), so part of
  /// the subtree is silently not placed — the invisible-content class.
  /// Observability-first like the lifecycle skip counters: a mismatch in a
  /// user app is better reported than crashed. Deduplicated per identity.
  package func recordPlacementChildMismatch(
    identity: Identity,
    behavior: String,
    childCount: Int,
    measurementCount: Int
  ) {
    state.withLock { state in
      let issue = RuntimeIssue(
        severity: .warning,
        code: .Layout.placementChildMismatch, origin: .framework,
        message:
          "placement for \(behavior) saw \(childCount) resolved children but "
          + "\(measurementCount) measurements; the surplus is not placed",
        identity: identity
      )
      if !state.runtimeIssues.contains(issue) {
        state.runtimeIssues.append(issue)
      }
    }
  }

  package func exitCustomLayoutCompatibilityBoundary() {
    state.withLock { state in
      precondition(
        state.customLayoutCompatibilityDepth > 0,
        "custom layout compatibility depth underflow"
      )
      state.customLayoutCompatibilityDepth -= 1
    }
  }

  /// A reader above a late host must place that host's reconciled output
  /// on the next pass. Only use the previous frame-local result for the
  /// exact geometry that produced it. New and moved readers realize normally.
  package func reuseReconciledBoundaries(from previous: LayoutPassContext, in root: ResolvedNode) {
    let carried = previous.state.withLock { $0.reconciledBoundaries }
    let previous = previous.layoutDependentRealizations
    guard !previous.isEmpty else { return }
    var byIdentity: [Identity: LayoutDependentContentRealization] = [:]
    for result in previous { byIdentity[result.signature.boundaryIdentity] = result }
    var reconciled: [Identity: (LayoutDependentContentHandle, LayoutDependentContentRealization)] =
      [:]
    root.walkPreorder { node, _ in
      guard node.customLayoutFallbackSummary.layoutRealizedContentCount > 0 else {
        return .skipChildren
      }
      // Only a reader whose output was changed by reconciliation should
      // skip its author. Ordinary readers must re-run on every live pass.
      if let boundary = node.layoutRealizedContent, var result = byIdentity[node.identity],
        !node.children.isEmpty, node.children.count == result.children.count,
        carried[node.identity]?.0 === boundary.handle || node.children != result.children
      {
        result.children = node.children
        reconciled[node.identity] = (boundary.handle, result)
      }
      return .descend
    }
    state.withLock { $0.reconciledBoundaries = reconciled }
  }

  /// The realized children of a layout-dependent boundary at `context`.
  ///
  /// `nil` means the frame head has not realized this content at this
  /// geometry: the request is recorded and this pass is incomplete. An
  /// observe-only pass records a denial instead and places no children.
  package func layoutDependentContent(
    for boundary: LayoutRealizedContentBoundary,
    in context: LayoutRealizationContext
  ) -> [ResolvedNode]? {
    let signature = LayoutDependentContentSignature(context)
    return state.withLock { state -> [ResolvedNode]? in
      if let seeded = state.availableLayoutRealizations.first(where: {
        $0.signature == signature
      }) {
        state.workMetrics.layoutDependentRealizationCacheHits += 1
        if !state.layoutDependentRealizations.contains(where: { $0.signature == signature }) {
          state.layoutDependentRealizations.append(seeded)
        }
        return seeded.children
      }
      if let (source, item) = state.reconciledBoundaries[signature.boundaryIdentity],
        source === boundary.handle, item.signature == signature
      {
        state.workMetrics.layoutDependentRealizationCacheHits += 1
        if !state.layoutDependentRealizations.contains(where: { $0.signature == signature }) {
          state.layoutDependentRealizations.append(item)
        }
        return item.children
      }
      if let fulfilled = state.fulfilledLayoutRealizations.first(where: {
        $0.signature == signature
      }) {
        if !state.layoutDependentRealizations.contains(where: { $0.signature == signature }) {
          state.layoutDependentRealizations.append(fulfilled)
        }
        return fulfilled.children
      }
      guard allowsLiveLayoutRealization else {
        state.deniedLayoutRealizationBoundaries.insert(signature.boundaryIdentity)
        return []
      }
      // A boundary placed after one this pass left as a placeholder sees a
      // frame table (part of its signature) without the placeholder's
      // content, so content realized for it would be superseded next pass.
      // Defer it: one layout-dependent realization per pass, in placement
      // order, each at the geometry the committed layout gives it. Past
      // `sequentialLayoutRealizationPasses` reruns, batch the rest instead so
      // many independent readers still converge within the pass limit.
      if !state.realizationRequests.layoutDependentContent.isEmpty,
        state.workMetrics.layoutRealizationReruns < Self.sequentialLayoutRealizationPasses
      {
        return nil
      }
      state.realizationRequests.append(
        LayoutDependentContentRealizationRequest(handle: boundary.handle, context: context)
      )
      recordedRealizationRequest.store(true, ordering: .relaxed)
      return nil
    }
  }
}

package enum CustomLayoutCompatibilityPhase: String, Sendable {
  case measurement
  case placement
}

/// Memo key for one custom container's explicit-alignment answer within a
/// pass (plan 2026-08-31-001): the container identity, the proposal it was
/// measured under (the answer may depend on it), the guide's axis, and the
/// guide's identity key.
package struct CustomLayoutAlignmentMemoKey: Hashable, Sendable {
  package var identity: Identity
  package var proposal: ProposedSize
  package var axis: Axis
  package var guide: ObjectIdentifier

  package init(identity: Identity, proposal: ProposedSize, axis: Axis, guide: ObjectIdentifier) {
    self.identity = identity
    self.proposal = proposal
    self.axis = axis
    self.guide = guide
  }
}

package struct WorkerCustomLayoutCacheUpdate: Sendable {
  package var identity: Identity
  private let applyHandler: @Sendable () -> Void

  package init(
    identity: Identity,
    apply: @escaping @Sendable () -> Void
  ) {
    self.identity = identity
    applyHandler = apply
  }

  package func apply() {
    applyHandler()
  }
}

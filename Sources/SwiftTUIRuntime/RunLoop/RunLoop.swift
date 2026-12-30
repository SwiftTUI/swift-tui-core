import SwiftTUICore
import SwiftTUIViews
import Synchronization

package final class RunLoopTerminationRequestState: Sendable {
  private struct State: Sendable {
    var isSessionActive = false
    var hasPendingProgrammaticTermination = false
  }

  private let state = Mutex(State())

  var isSessionActive: Bool {
    get { state.withLock(\.isSessionActive) }
    set { state.withLock { $0.isSessionActive = newValue } }
  }

  var hasPendingProgrammaticTermination: Bool {
    get { state.withLock(\.hasPendingProgrammaticTermination) }
    set { state.withLock { $0.hasPendingProgrammaticTermination = newValue } }
  }

  func requestIfActive() -> Bool {
    state.withLock { state in
      guard state.isSessionActive else { return false }
      state.hasPendingProgrammaticTermination = true
      return true
    }
  }
}

package final class RunLoopPendingFocusResets: Sendable {
  private let namespaces = Mutex<[Namespace.ID]>([])

  func append(_ namespace: Namespace.ID) {
    namespaces.withLock { $0.append(namespace) }
  }

  func drain() -> [Namespace.ID] {
    namespaces.withLock { pending in
      guard !pending.isEmpty else { return [] }
      defer { pending.removeAll(keepingCapacity: true) }
      return pending
    }
  }
}

private final class RunLoopMemoryMetricSnapshotBox: Sendable {
  struct Snapshots: Sendable {
    var viewGraph = MemoryMetricSnapshot(name: "ViewGraph.nodesByIdentity", count: 0)
    var animationController = MemoryMetricSnapshot(
      name: "AnimationController.activeAnimations", count: 0)
    var measurementCache = MemoryMetricSnapshot(
      name: "MeasurementCache.entriesByNodeID", count: 0)
    var customLayoutCacheStore = MemoryMetricSnapshot(
      name: "CustomLayoutCacheStore.entriesByIdentity", count: 0)
    var frameTailRenderer = MemoryMetricSnapshot(
      name: "RetainedFrameIndex.placedByNodeID", count: 0)
    var rasterSurface = MemoryMetricSnapshot(
      name: "RasterSurface.cells", count: 0, approxBytes: 0)
  }

  let storage = Mutex(Snapshots())
}

/// Drives an interactive terminal session for a state-backed view tree.
public final class RunLoop<State: Equatable & Sendable, Content: View>:
  AccessibilityAnnouncementSink
{
  package let rootIdentity: Identity
  package let renderer: DefaultRenderer
  package var hotReloadSession: HotReloadSession?
  #if DEBUG && (os(macOS) || os(Linux))
    package var hotReloadLoader: HotReloadLoader?
    package var hotReloadLoadRequested = false
  #endif
  /// The host I/O. Fixed for the duration of one ``run()``; a session that
  /// keeps this run loop across runs swaps them between runs with
  /// ``reattachHost(presentationSurface:terminalInputReader:signalReader:)``.
  package private(set) var host: any HostMetricsProvider
  package private(set) var terminalInputReader: any TerminalInputReading
  package private(set) var signalReader: (any SignalReading)?
  package lazy var momentumDeadline = scheduler.makeDeadlineHandle()
  package lazy var animationDeadline = scheduler.makeDeadlineHandle()
  package let scheduler: any FrameScheduling
  package let sceneStateStore: SceneStateStore<State>
  package let focusTracker: FocusTracker
  package let keyHandler: StateKeyHandler<State>?
  package let viewBuilder: DeferredStateBodyBuilder<State, Content>
  package let environment: EnvironmentSnapshot
  package let environmentValues: EnvironmentValues
  package let runtimeConfiguration: RuntimeConfiguration
  package let proposalOverride: ProposedSize?
  package let exitKeyBindings: ExitKeyBindings
  package let liveActionRegistry = ActionRegistry()
  package let livePointerHandlerRegistry = PointerHandlerRegistry()
  package let liveGestureRegistry = GestureRegistry()
  package let liveGestureStateRegistry = GestureStateRegistry()
  package let liveDefaultFocusRegistry = DefaultFocusRegistry()
  package let liveFocusBindingRegistry = FocusBindingRegistry()
  package let liveFocusedValuesRegistry = FocusedValuesRegistry()
  package let liveScrollPositionRegistry = ScrollPositionRegistry()
  package let livePreferenceObservationRegistry = PreferenceObservationRegistry()
  package let liveKeyHandlerRegistry = KeyHandlerRegistry()
  package let liveTerminationRegistry = TerminationRegistry()
  package let liveLifecycleRegistry = LifecycleRegistry()
  package let liveTaskRegistry = TaskRegistry()
  package var sceneKeyCommandBuilders: [SceneKeyCommandBuilder] = []
  package var sceneKeyCommands = ResolvedSceneKeyCommands()
  package let liveDropDestinationRegistry = DropDestinationRegistry()
  package let lifecycleCoordinator = LifecycleCoordinator()
  package var progressProbe: RunLoopProgressProbe?
  /// Retains the tracker's invalidation filter: `FocusTracker.invalidator` is
  /// weak, and the filter must outlive the install (see
  /// ``installFocusTrackerInvalidator()``).
  // Visibility note: internal (not `private`) so the focus-narrowing seam in
  // `RunLoop+Rendering.swift` can read pending move endpoints and clear them
  // at the committed-frame boundary.
  var focusTrackerInvalidationFilter: FocusIndicatorInvalidationFilter?
  package var pendingAccessibilityAnnouncements: [AccessibilityAnnouncement] = []
  package let observationBridge = ObservationBridge()
  package let renderSuspensionDiagnostics = RenderSuspensionDiagnostics()
  /// Source-read, pull, and pump-enqueue counters for the `ingress_*`
  /// diagnostic columns (STUI-618). Recorded by the event pump's delivery
  /// closures, drained by each committed frame's sample.
  package let ingressDiagnostics = IngressDiagnostics()
  /// Optional elapsed-work bound on a drain pass with an event pump attached
  /// (plan 2026-09-24-001 §4D, STUI-618): once a pass has acquired a frame
  /// and this much frame-clock time has elapsed since that first
  /// acquisition, the pass returns to input handling before acquiring
  /// another. `nil` (the default) leaves only the acquisition-count bound.
  ///
  /// Off by default because the per-acquisition pull and pending-input check
  /// already give a pulling reader its service opportunity at every frame
  /// boundary. Native stream copy tasks run independently of MainActor; on
  /// a single-threaded cooperative executor they still need a suspension,
  /// which a bare pass return does not provide. The plan reserves this bound
  /// for "where measurement still shows a gap". Setting it splits
  /// a short follow-up chain across passes on a slow machine, which the
  /// outer loop re-enters at once. The cooperative exit flush ignores it.
  package var drainPassWorkBudget: Duration?
  package var terminalHandoffInProgress = false
  package var terminalRenderPassInProgress = false
  package var terminalRenderPassWaiters: [CheckedContinuation<Void, Never>] = []
  package let terminationRequestState = RunLoopTerminationRequestState()
  package let pendingFocusResets = RunLoopPendingFocusResets()

  package var isSessionActive: Bool {
    get { terminationRequestState.isSessionActive }
    set { terminationRequestState.isSessionActive = newValue }
  }
  /// The dismissal channel of the ``TerminalSession`` that owns this run
  /// loop, or `nil` for a run loop no session owns. When set, the resolve
  /// context injects a live `dismissSession` action, and a request ends
  /// ``run()`` without shutting down the scene's lifecycle (see
  /// ``lastRunEndedByDismissal``).
  package var sessionDismissal: SessionDismissal?
  /// Whether the last ``run()`` returned because the session was dismissed.
  /// Its result then reports `.programmatic`; the scene's tasks keep running
  /// and its view graph stays live for the next ``run()``.
  package private(set) var lastRunEndedByDismissal = false
  package var hasPendingProgrammaticTermination: Bool {
    get { terminationRequestState.hasPendingProgrammaticTermination }
    set { terminationRequestState.hasPendingProgrammaticTermination = newValue }
  }
  package var nextTerminalHandoffSessionGeneration: UInt64 = 0
  package var activeTerminalHandoffSessionGeneration: UInt64?

  /// The snapshot that input routes against. It is the snapshot of the frame
  /// being applied, or a focus-convergence candidate that awaits a rerender, so
  /// it can be ahead of what a host was given.
  package var routingSemanticSnapshot = SemanticSnapshot()
  /// The snapshot of the last frame that was presented to a host, and the
  /// authority for accessibility action tokens. A focus-convergence candidate
  /// may replace `routingSemanticSnapshot`, but it cannot issue tokens.
  package var presentedSemanticSnapshot = SemanticSnapshot()
  package var accessibilityTargetLifetimes = AccessibilityTargetLifetimes()
  var browserEditing = BrowserEditingState()
  package let accessibilityFocusCoordinator = AccessibilityFocusCoordinator()
  /// The most recent keyboard focus traversal, kept until the next input
  /// event. If the region the traversal landed on vanishes from the semantic
  /// snapshot before any further input — a control that disables itself as a
  /// consequence of receiving focus (e.g. a button whose enablement reads a
  /// `@FocusedValue` published by the field that just lost focus) — focus
  /// continues in the traversal direction instead of being re-seated
  /// backward into the scope, which would trap the Tab cycle. See
  /// ``processFocusSyncIteration(_:convergence:)``.
  package var pendingFocusTraversal: PendingFocusTraversal?
  /// A collection key selected a target that scrolling has not realized yet.
  /// Consumed at the next focus sync and guarded by the producing graph owner.
  package var pendingKeyFocus: PendingKeyFocus?
  /// The most recent click-focus move, kept until the next input event. If
  /// the region the click landed on vanishes from the semantic snapshot
  /// before any further input — the same self-revoking class as
  /// ``pendingFocusTraversal`` — focus returns to the control focused when
  /// the press began instead of being re-seated into the scope. See
  /// ``processFocusSyncIteration(_:convergence:)``.
  package var pendingClickFocusRestore: PendingClickFocusRestore?
  package var currentFocusedValues = FocusedValues()
  var focusedValuesIdentity: Identity?
  package var previousPreferenceObservations: [PreferenceObservationRegistrationSnapshot] = []
  /// The control that a pointer holds down. A key sets no pressed identity:
  /// Return and Space run the focused control's action and press nothing.
  package var pressedIdentity: Identity?
  /// Pointer-routing state — the armed/captured route, the custom-handler flag,
  /// and the press origin — owned as one value so every reset moves the whole
  /// tuple coherently and a missed field can't mis-route the next gesture. See
  /// ``PointerInteractionState``.
  package var pointerInteraction = PointerInteractionState()
  package var currentInputOrigin: InputOrigin? { InputDispatchContext.origin }
  package var pointerInputOrigin: InputOrigin?
  /// The newest geometry that the run loop has read from the host. The run loop
  /// reads it before it dispatches a pointer event and before it renders, so it
  /// can change before any frame uses it. A change cancels a pointer interaction
  /// that is in progress. See ``reconcileHostGeometry(_:)``.
  package var observedHostGeometry: HostGeometryStamp?
  /// The geometry of the last committed frame, which is the geometry of the
  /// regions that a pointer event is tested against. Between a report and the
  /// frame that answers it, this is older than ``observedHostGeometry``, and
  /// ``acceptsHostPointer(_:)`` then rejects the events that need both to agree.
  package var appliedHostGeometry: HostGeometryStamp?
  package var rejectedHostGeometryPointerCount: UInt64 = 0
  package var cancelledHostGeometryGestureCount: UInt64 = 0
  /// Run-loop-owned scroll momentum (fling) physics. Ticked on the animation
  /// deadline cadence and fed integer offset deltas into
  /// `liveScrollPositionRegistry`; momentum is physics, not an animation tween,
  /// so it deliberately does not route through the animation controller. See
  /// `RunLoop+ScrollMomentum.swift`.
  package let scrollMomentum = ScrollMomentumController()
  /// Samples the captured scroll-pan pointer stream so a release at `.up` can
  /// seed a fling from a coalescing-robust trailing-window velocity estimate.
  package var scrollPanVelocitySampler = PointerVelocitySampler()
  package var hoveredPointerRoute: OwnedRoute?
  package var hoveredPointerHandlers: [PointerHandlerRegistry.HoverHandler] = []
  /// The most recent pointer event's location. Hover is recomputed only on
  /// pointer events; the focus-sync hover reconcile re-hit-tests this stored
  /// location after a frame moves geometry under a stationary pointer.
  package var lastPointerLocation: PointerLocation?
  package var terminalPointerHoverEnabled = false
  package var postActionInvalidationIdentities: Set<Identity> = []
  package var previousRenderedState: State?
  /// Focus identity committed by the previous frame. Compared at the start of
  /// each frame to scope retained-reuse suppression to affected readers and
  /// focus members in `retainedReuseSuppressionScopeForFrame()`. Focus is
  /// deliberately excluded from `EnvironmentSnapshot` equality, so a reused
  /// focus-reading subtree would otherwise show stale focus.
  package var previousFrameFocusIdentity: Identity?
  /// Press identity committed by the previous frame. Tracked for the same
  /// scoped retained-reuse safety gate as focus.
  package var previousFramePressedIdentity: Identity?
  package var nextRenderIntentGeneration: RenderIntentOrdinal = 1
  /// `nextRenderIntentGeneration` as it was when the run loop last asked the
  /// event pump for a wake at once. The ordinal moves on with each frame
  /// the frame driver acquires, so an equal value means that none was
  /// acquired since. See `requestNextWake(using:acquiredFrames:)`.
  package var renderIntentGenerationAtLastImmediateWake: RenderIntentOrdinal?
  /// Puts a wake into the event pump of the session that is running, so the
  /// run loop looks at the scheduler again. `nil` outside `run()`.
  package var eventPumpWake: (@Sendable () -> Void)?
  /// The host's synchronous entry into this session's event pump. `run()`
  /// installs its pump here when `renderMode == .sync`; see
  /// ``SynchronousEventPumpDriver``.
  package var synchronousEventPumpDriver: SynchronousEventPumpDriver?
  package var pendingCoalescedEventBatches = 0
  package var pendingCoalescedWakeCauses: Set<WakeCause> = []
  package var cancelledRenderCount = 0
  /// Consecutive frames that ended `FrameEnding.cancelledBeforeStart`: a newer
  /// render intent cancelled the queued tail. A stale-baseline skip is another
  /// ending and does not count. The forward-progress bound for the pre-start
  /// cancel path: once
  /// this reaches ``maxConsecutivePreStartCancels``, the next queued tail is
  /// not cancellable and runs to its commit-or-drop decision. Without the
  /// bound, a prepared frame whose commit would stop an invalidation source
  /// (a tab leave carrying the leaving tab's `taskCancel`) can be superseded
  /// by that source on every cycle, forever — the gallery tab-leave livelock
  /// (report 2026-07-05-001). Reset on any outcome that ran a tail
  /// (committed, dropped) or otherwise made progress (elided commit,
  /// stale-baseline skip after a sibling's commit).
  package var consecutivePreStartCancelCount = 0
  /// Mirror of `CompletedFramePolicy.maxConsecutiveVisualOnlyDrops` for the
  /// cancelled-before-start path: after this many consecutive pre-start
  /// cancels the next tail must run. The completed-frame policy then still
  /// decides commit-vs-drop, so input coalescing degrades gracefully (a
  /// forced tail that is genuinely visual-only and superseded is dropped,
  /// itself bounded by `progress_starvation`).
  package static var maxConsecutivePreStartCancels: Int { 2 }
  package var nextSemanticFrameSequence: SemanticFrameSequence = 0
  /// Whether the terminal cursor focus policy's last write showed the
  /// hardware cursor, so the default policy hides only a cursor it showed.
  package var terminalCursorFocusShowsCursor = false
  #if !canImport(WASILibc)
    var progressHeartbeat: Task<Void, Never>?
  #endif
  /// The acknowledgement of the last correlated accessibility request, stamped
  /// on every presented semantic frame. Scoped to one host geometry
  /// session: `reconcileHostGeometry(_:)` clears it when the session changes.
  package var latestAccessibilityActionResponse: AccessibilityActionResponse?
  /// Arrivals of the inputs dispatched since the last frame acquisition
  /// whose dispatch asked the scheduler for work (see
  /// ``handle(_:)``). Transferred into the frame at acquisition and
  /// reported as this frame's `answered_inputs` / `input_to_commit_*`
  /// columns. Carried back when a frame is skipped or elided: nothing was
  /// presented, so those inputs are still unanswered and belong to whichever
  /// frame does present.
  package var pendingAnsweredInputs: AnsweredInputs?
  // Schedulers without input attribution still owe a present after input.
  // Keep that obligation separate from the optional diagnostic envelope.
  var pendingUnattributedInput = false
  /// The injected scheduler's request-tally probe, resolved once. `nil` for a
  /// scheduler that does not conform, in which case no input is attributed
  /// and the latency columns stay empty.
  package let schedulerIntentTally: (any IntentRequestTallying)?
  package var previousPresentedRasterSurface: RasterSurface?
  /// The instant the previous acquisition animated to. `deriveFrameInstant`
  /// clamps each new frame instant to be no earlier than this, so animation
  /// time never runs backwards whatever clock closure a driver installs; the
  /// diagnostics derive the per-frame animation-time delta from it.
  package var previousFrameInstant: MonotonicInstant?
  /// Scroll state of the previously *presented* frame — the baseline the
  /// scroll-translation candidate (R2.2) diffs against. `nil` until a frame
  /// with scroll routes presents, and cleared again by a route-free frame.
  package var previousPresentedScrollLedger: ScrollTranslationFrameLedger?
  package var deferredLifecycleCarryForward: [LifecycleCommitEntry] = []
  /// The issues this run loop has reported, each once, with their repeats.
  package var reportedRuntimeIssues = RuntimeIssueTally()
  /// One source supplies both the session baseline and subsequent samples.
  package var readSoundnessCounters: () -> SoundnessCounterSnapshot = { .current() }
  package var lastSeenSoundnessViolationCounts = SoundnessViolationCounts()

  /// Test seam for the **frame clock**: the one clock everything inside a
  /// frame's lifetime reads. Production reads the real monotonic clock; a
  /// runtime test can pin it to a frozen or stepped instant to drive virtual
  /// time deterministically — an off-screen animation's auto-rescheduled
  /// deadlines all land in the real future relative to a frozen `t0`, so they
  /// stay invisible to the drain and cannot perturb frame counts under load.
  ///
  /// Sampled **once per frame**, at the consume, and carried from there as
  /// `frameInstant` (the consume reading, made non-decreasing across
  /// acquisitions — see `deriveFrameInstant`; deadline-triggered frames no
  /// longer animate to their scheduled instant, STUI-618). Every
  /// frame-scoped consumer reads that value rather than the clock: readiness,
  /// the animation timestamp, deadline re-arms, superseded-batch parks, and
  /// the pre-start-cancel / supersession gates. Re-sampling inside a frame is
  /// the defect this seam exists to prevent — the gate deciding a frame's fate
  /// and the consume it gates must agree about what time it is, and under a
  /// virtual clock two samples do not.
  ///
  /// Real-time *waiting* is deliberately outside: the event-pump sleeps, the
  /// outer wake computation, `waitForPendingFrame`, and input/pointer event
  /// stamping all still use the wall clock, because they are about the real
  /// world rather than about this frame.
  ///
  /// So are the *between-frames* readiness probes — `run()`'s
  /// `hasPendingFrame(at:)` checks, its wake request
  /// (`requestNextWake(using:acquiredFrames:)`) and the event pump's
  /// `hadReadyFrameBeforeEvent` — which ask "is there work at all" with no
  /// frame in hand, and predate this seam. They are consistent in production
  /// (where this closure *is* the wall clock) but not under a pinned one: a
  /// far-future `frameClock` makes the drain consume frames the outer probe
  /// says are not ready, and a `frameClock` behind the wall clock leaves a
  /// deadline that the outer probe sees as due and the drain does not take.
  /// For such a deadline the run loop wakes itself once and then waits, so a
  /// test that pins the clock and runs the full loop does not spin. It gets
  /// the deadline's frame by moving the clock and then asking the scheduler
  /// for a frame, which wakes the loop. Most runtime tests that pin the clock
  /// drive the drain directly rather than through `run()`. If one that runs
  /// the full loop needs the two clocks to agree, route these probes through
  /// the seam rather than debugging the frame counts.
  /// See `swift-tui-org/docs/swift-tui/KNOWN-TEST-FLAKES.md`.
  package var frameClock: () -> MonotonicInstant = { .now() }
  /// The session clock (``SessionConfiguration/clock``): the default
  /// ``frameClock``, the between-frame readiness probes of ``run()``, the wake
  /// request, and the event pump's deadline sleeper all read it. Setting it
  /// also resets ``frameClock`` to it.
  package var sessionClock: SessionClock = .system {
    didSet { frameClock = sessionClock.now }
  }
  /// The cadence of animation and scroll-momentum ticks
  /// (``SessionConfiguration/frameInterval``).
  package var frameInterval: Duration = .milliseconds(33) {
    didSet { renderer.internalAnimationController.frameInterval = frameInterval }
  }
  /// A virtual clock may advance its baseline only after a successful acquisition.
  /// Observation reads and unsuccessful readiness probes do not consume a step.
  package var frameClockDidAcquire: ((MonotonicInstant) -> Void)?

  /// Active per-frame diagnostics sink. Installed by the profiling product (via
  /// ``ProfilingRegistry``) or by a runner (via `SceneSessionResources.frameSink`)
  /// when the session is constructed. When `nil` the per-frame emit path is a
  /// single branch and no diagnostics work runs.
  package var frameSink: (any FrameDiagnosticSink)?

  /// Registration tokens for this session's graph-scoped occupancy providers.
  /// Released on deinit, which deregisters them — so a leaked run loop keeps its
  /// providers registered and shows up in `MemoryMetricRegistry.providerCount`.
  private var memoryMetricTokens: [MemoryMetricRegistry.Token] = []

  /// Where the runtime issues of this run loop go. A host with a channel of
  /// its own sets it before ``run()``.
  public var runtimeIssueSink: RuntimeIssueSink = .runLog

  /// Rendering pipeline used by the interactive run loop.
  public var renderMode: RuntimeRenderMode

  package init(
    rootIdentity: Identity,
    renderer: DefaultRenderer,
    host: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneStateStore: SceneStateStore<State>,
    focusTracker: FocusTracker,
    keyHandler: StateKeyHandler<State>? = nil,
    environment: EnvironmentSnapshot = .init(),
    environmentValues: EnvironmentValues = .init(),
    runtimeConfiguration: RuntimeConfiguration = .default,
    proposal: ProposedSize? = nil,
    exitKeyBindings: ExitKeyBindings = .default,
    viewBuilder: DeferredStateBodyBuilder<State, Content>
  ) {
    self.rootIdentity = rootIdentity
    self.renderer = renderer
    // A host surface never receives more cells than it has (STUI-796).
    renderer.boundRasterSurfaceToProposal()
    self.host = host
    self.terminalInputReader = terminalInputReader
    self.signalReader = signalReader
    self.scheduler = scheduler
    schedulerIntentTally = scheduler as? any IntentRequestTallying
    self.sceneStateStore = sceneStateStore
    self.focusTracker = focusTracker
    self.keyHandler = keyHandler
    self.environment = environment
    var sessionEnvironment = environmentValues
    sessionEnvironment.indicatorSession = IndicatorSession()
    self.environmentValues = sessionEnvironment
    self.runtimeConfiguration = runtimeConfiguration
    self.proposalOverride = proposal
    self.exitKeyBindings = exitKeyBindings
    self.viewBuilder = viewBuilder
    renderMode = .environmentDefault()
    let renderSuspensionDiagnostics = self.renderSuspensionDiagnostics
    self.renderer.setFrameRenderSuspensionHooks(
      .init(
        onBegin: { [renderSuspensionDiagnostics] in
          renderSuspensionDiagnostics.beginSuspension()
        },
        onEnd: { [renderSuspensionDiagnostics] in
          renderSuspensionDiagnostics.endSuspension()
        }
      )
    )
    registerMemoryMetricProviders()
    // A scroll command that defers to the next layout requests that frame.
    liveScrollPositionRegistry.deferredCommandInvalidator = scheduler
  }

  private let memoryMetricSnapshots = RunLoopMemoryMetricSnapshotBox()

  private func registerMemoryMetricProviders() {
    let box = memoryMetricSnapshots
    refreshMemoryMetricSnapshots()
    memoryMetricTokens.append(
      MemoryMetricRegistry.shared.register(
        ClosureMemoryMetricProvider { box.storage.withLock(\.viewGraph) }
      )
    )
    memoryMetricTokens.append(
      MemoryMetricRegistry.shared.register(
        ClosureMemoryMetricProvider { box.storage.withLock(\.animationController) }
      )
    )
    if renderer.layoutEngine.cache != nil {
      memoryMetricTokens.append(
        MemoryMetricRegistry.shared.register(
          ClosureMemoryMetricProvider { box.storage.withLock(\.measurementCache) }
        )
      )
    }
    if renderer.customLayoutCacheStore != nil {
      memoryMetricTokens.append(
        MemoryMetricRegistry.shared.register(
          ClosureMemoryMetricProvider { box.storage.withLock(\.customLayoutCacheStore) }
        )
      )
    }
    memoryMetricTokens.append(
      MemoryMetricRegistry.shared.register(
        ClosureMemoryMetricProvider { box.storage.withLock(\.frameTailRenderer) }
      )
    )
    memoryMetricTokens.append(
      MemoryMetricRegistry.shared.register(
        ClosureMemoryMetricProvider { box.storage.withLock(\.rasterSurface) }
      )
    )
  }

  package func refreshMemoryMetricSnapshots() {
    let viewGraphSnapshot = renderer.viewGraph.memoryMetricSnapshot
    let animationSnapshot = renderer.internalAnimationController.memoryMetricSnapshot
    let measurementSnapshot: MemoryMetricSnapshot? = renderer.layoutEngine.cache.map { cache in
      let metrics = cache.metrics
      return MemoryMetricSnapshot(
        name: "MeasurementCache.entriesByNodeID",
        count: cache.count,
        detail: [
          "lookups": metrics.lookups,
          "hits": metrics.hits,
          "misses": metrics.misses,
        ]
      )
    }
    let customLayoutSnapshot: MemoryMetricSnapshot? = renderer.customLayoutCacheStore.map { store in
      let metrics = store.metrics
      return MemoryMetricSnapshot(
        name: "CustomLayoutCacheStore.entriesByIdentity",
        count: store.count,
        detail: [
          "lookups": metrics.lookups,
          "serves": metrics.serves,
          "misses": metrics.misses,
        ]
      )
    }
    let frameTailSnapshot = renderer.frameTailRenderer.memoryMetricSnapshot
    let rasterSnapshot = renderer.frameTailRenderer.rasterMemoryMetricSnapshot
    memoryMetricSnapshots.storage.withLock { snapshots in
      snapshots.viewGraph = viewGraphSnapshot
      snapshots.animationController = animationSnapshot
      if let measurementSnapshot {
        snapshots.measurementCache = measurementSnapshot
      }
      if let customLayoutSnapshot {
        snapshots.customLayoutCacheStore = customLayoutSnapshot
      }
      snapshots.frameTailRenderer = frameTailSnapshot
      snapshots.rasterSurface = rasterSnapshot
    }
  }

  /// Runs the interactive session until input ends, a quit condition occurs, or
  /// the session is cancelled.
  public func run() async throws -> RunLoopResult<State> {
    // Bind the renderer's animation controller and this run loop as the
    // graph's session sinks, and scope the run's task to that graph, so
    // concurrent hosted scenes cannot steal each other's animation,
    // transition, completion, or announcement registrations.
    let sessionScope = bindSessionSinks()
    let terminalHandoff = runtimeTerminalHandoffAction()
    return try await TerminalHandoffAction.$current.withValue(terminalHandoff) {
      try await SessionGraphScope.$current.withValue(sessionScope) {
        try await runWithInstalledAnimationSinks()
      }
    }
  }

  /// Binds the session sinks on the renderer's graph: the animation
  /// controller for animation, transition and completion registrations, and
  /// this run loop for accessibility announcements. The graph holds them
  /// weakly, so a `.task` that outlives its run keeps neither alive. Returns
  /// the graph's scope, which the caller binds as ``SessionGraphScope``.
  private func bindSessionSinks() -> StateGraphScopeID {
    let graph = renderer.viewGraph
    graph.sessionSinks.bindAnimationSinks(renderer.internalAnimationController)
    graph.sessionSinks.accessibilityAnnouncement = self
    return graph.stateGraphScopeID
  }

  /// Re-establishes, synchronously, the ambient registration scope ``run()``
  /// installs — for a caller that re-enters this run loop's work from OUTSIDE
  /// the run task.
  ///
  /// ``run()`` binds the session graph (``SessionGraphScope``, through which
  /// the animation / transition / completion and accessibility-announcement
  /// sinks are found) and the terminal-handoff action as
  /// **task-locals of its own task**, so everything it drives inherits them:
  /// event dispatch, frames, and — because an unstructured `Task` copies the
  /// creating task's locals — the `.task` bodies those frames start.
  ///
  /// A manually driven test session or synchronous re-entry has no run task
  /// to inherit from. Bind these same sinks while dispatching events and
  /// presenting frames. A manual driver can end by releasing the loop, so
  /// inherited tasks must reach it weakly. The `run()` method shuts down the
  /// lifecycle and keeps state available to tasks finishing cancellation.
  ///
  /// Any future synchronous re-entry point belongs inside this scope too.
  package func withRuntimeRegistrationScope<Result>(
    _ operation: () throws -> Result
  ) rethrows -> Result {
    let sessionScope = bindSessionSinks()
    return try TerminalHandoffAction.$current.withValue(runtimeTerminalHandoffAction()) {
      try SessionGraphScope.$current.withValue(sessionScope) {
        try operation()
      }
    }
  }

  /// Installs the focus tracker's invalidator: the scheduler, behind a filter
  /// that drops move notifications for identities whose recompute the
  /// retained-reuse suppression scope already covers (or that need none):
  /// controls with declared focus-indicator-inert slots, and identities
  /// with no runtime-focus reader on their root path (chrome-only members —
  /// the raw identity invalidation would conflict-deny a subtree nothing in
  /// which can vary with the move). Package so test harnesses that drive
  /// frames without `run()` install the same wiring.
  package func installFocusTrackerInvalidator() {
    let renderer = renderer
    let filter = FocusIndicatorInvalidationFilter(
      base: scheduler
    ) { identity in
      renderer.hasFocusIndicatorInertSlots(for: identity)
        || !renderer.hasRuntimeFocusReaderOnPath(to: identity)
    }
    focusTrackerInvalidationFilter = filter
    focusTracker.invalidator = filter
  }

  private func runWithInstalledAnimationSinks() async throws -> RunLoopResult<State> {
    // See ``SoundnessViolationCounts/currentTotals(from:)``: report only
    // violations recorded during this run loop's own lifetime.
    lastSeenSoundnessViolationCounts = .currentTotals(from: readSoundnessCounters())
    // Runs after all session cleanup, even if the setup or a present throws.
    // Shutdown can record violations without leaving a frame to apply.
    defer { finishRuntimeIssueReporting() }
    // The first frame reports them, or the line above when there is none.
    for issue in runtimeConfiguration.issues { RuntimeIssueMailbox.record(issue) }
    sceneStateStore.invalidator = scheduler
    isSessionActive = true
    installFocusTrackerInvalidator()
    observationBridge.attachInvalidator(scheduler)

    lastRunEndedByDismissal = false

    let usesRawTerminalMode = runtimeConfiguration.output == .tui
    let terminalCommandHost =
      host as? any TerminalCommandHost
    // Installed before `enterSession()` can throw, so a failed entry retires the
    // run loop's session too. A host whose entry failed rolls back its own
    // partial state and is not asked to leave a terminal session that it never
    // entered.
    var enteredRawTerminalMode = false
    defer {
      isSessionActive = false
      hasPendingProgrammaticTermination = false
      #if !canImport(WASILibc)
        stopProgressHeartbeat()
      #endif
      // A dismissed session keeps its lifecycle: tasks keep running while
      // detached and the next run continues with the same graph.
      if !lastRunEndedByDismissal {
        lifecycleCoordinator.shutdown()
      }
      deactivateTerminalHandoffSession()
      if enteredRawTerminalMode {
        do { try terminalCommandHost?.exitSession() } catch {
          // recovery-reported: terminal.restoreFailed
          if let issue = RuntimeIssue.terminalRestoreFailed(error) { reportRuntimeIssue(issue) }
        }
      }
    }
    if usesRawTerminalMode {
      try terminalCommandHost?.enterSession()
      enteredRawTerminalMode = true
      synchronizeInputCapabilities()
      if terminalCommandHost != nil {
        activateTerminalHandoffSession()
      }
    }

    // Input and signal callbacks only enqueue and yield a wake into the pump's
    // bounded wake stream, from whatever thread they fire on. A `.sync`
    // session whose host drives a `SynchronousEventPumpDriver` also serves
    // those wakes on the host's own call (see `pumpDirectly`).
    let synchronousDriver = renderMode == .sync ? synchronousEventPumpDriver : nil
    let directPumpState = synchronousDriver.map { _ in DirectRunLoopPumpState<EventPump>() }
    // The pump's copy loops, its deadline sleeper and the presentation
    // surface's write loop are child tasks of this run: cancelled and
    // awaited when the event loop returns, before raw mode is left.
    // `.task` bodies are children of this run too: the scope cancels and
    // awaits them when the run ends.
    return try await LiveViewGraphRegistry.withSession(
      renderer.viewGraph.liveGraphs,
      owner: #isolation
    ) {
      try await lifecycleCoordinator.withTaskScope {
        try await withEventPump(
          directDelivery: directPumpState != nil ? true : nil,
          presentationDrain: (host as? any AsynchronousPresentationWriting)?
            .attachPresentationDrain()
        ) { eventPump in
          try await runEventLoop(
            eventPump: eventPump,
            synchronousDriver: synchronousDriver,
            directPumpState: directPumpState
          )
        }
      }
    }
  }

  private func runEventLoop(
    eventPump: EventPump,
    synchronousDriver: SynchronousEventPumpDriver?,
    directPumpState: DirectRunLoopPumpState<EventPump>?
  ) async throws -> RunLoopResult<State> {
    var session = EventLoopSession(eventPump: eventPump)
    directPumpState?.eventPump = eventPump
    let synchronousPumpToken = directPumpState.flatMap { directPumpState in
      synchronousDriver?.install { [weak self] in
        self?.pumpDirectly(directPumpState)
      }
    }
    defer {
      if let synchronousPumpToken {
        synchronousDriver?.uninstall(synchronousPumpToken)
      }
    }
    renderIntentGenerationAtLastImmediateWake = nil
    eventPumpWake = eventPump.wakeNow
    sessionDismissal?.arm(wake: eventPump.wakeNow)
    defer {
      sessionDismissal?.disarm()
      eventPumpWake = nil
    }
    var iterator = eventPump.stream.makeAsyncIterator()

    scheduler.requestInvalidation(of: [rootIdentity])
    try await presentFrames(in: &session, eventPump: nil, drainPolicy: .initialPresent)

    // After the initial render establishes the view tree and evaluator
    // closures, enable selective dirty evaluation for subsequent frames.
    // This avoids full root re-evaluation when only small subtrees change.
    renderer.enableSelectiveEvaluation()

    requestNextWake(using: eventPump, acquiredFrames: session.acquiredFrames)

    if let exitReason = consumeProgrammaticTerminationRequest() {
      return try await finishProgrammaticTermination(exitReason, in: &session)
    }

    if let result = try await pullStartupInput(in: &session) {
      return result
    }

    // The host's synchronous pump renders while this task is suspended and
    // counts its frames in the pump state. Sync the loop's own count with it
    // on both sides of each point where the pump can run (`iterator.next()`
    // and the yields in `drainPendingEvents`), so neither side's frames are
    // lost.
    directPumpState?.sync(loopFrames: &session.acquiredFrames)
    while await iterator.next() != nil {
      directPumpState?.sync(loopFrames: &session.acquiredFrames)
      if sessionDismissal?.consumeRequest() == true {
        return endRunForDismissal(renderedFrames: session.acquiredFrames)
      }
      if let error = directPumpState?.error {
        throw error
      }
      if let directPumpState, let exitReason = directPumpState.exitReason {
        return RunLoopResult(
          finalState: sceneStateStore.state,
          acquiredFrames: directPumpState.renderedFrames,
          exitReason: exitReason
        )
      }
      if let result = try await serviceWake(in: &session) {
        return result
      }
      directPumpState?.sync(loopFrames: &session.acquiredFrames)
    }

    directPumpState?.sync(loopFrames: &session.acquiredFrames)
    _ = terminationDisposition(for: .inputEnded)
    return sessionResult(of: session, exitReason: .inputEnded)
  }

  /// Ends the current run for a session dismissal. An interaction that
  /// belongs to the departing terminal is cancelled (its release will never
  /// arrive); everything else (graph, state, focus, scroll positions, tasks)
  /// stays for the next run.
  private func endRunForDismissal(renderedFrames: Int) -> RunLoopResult<State> {
    lastRunEndedByDismissal = true
    cancelPointerInteraction()
    return RunLoopResult(
      finalState: sceneStateStore.state,
      acquiredFrames: renderedFrames,
      exitReason: .programmatic
    )
  }

  /// Replaces the host I/O between runs, for a session that reattaches its
  /// live graph to another terminal (or the same one again).
  ///
  /// The new terminal has no prior screen, so this forgets every
  /// presentation baseline and per-terminal mode the previous host had
  /// (raster diff baseline, scroll-translation ledger, pointer-hover
  /// reporting, hardware cursor, host geometry) and forces the next frame
  /// through root evaluation: the next ``run()`` lays the scene out at the
  /// new surface's size and presents it in full.
  package func reattachHost(
    presentationSurface: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)?
  ) {
    precondition(!isSessionActive, "a run loop's host is replaced only between runs")
    self.host = presentationSurface
    self.terminalInputReader = terminalInputReader
    self.signalReader = signalReader
    previousPresentedRasterSurface = nil
    previousPresentedScrollLedger = nil
    observedHostGeometry = nil
    appliedHostGeometry = nil
    latestAccessibilityActionResponse = nil
    terminalPointerHoverEnabled = false
    terminalCursorFocusShowsCursor = false
    renderer.forceRootEvaluation(reason: .terminalHandoff)
  }

  package func synchronizeInputCapabilities() {
    guard let provider = host as? any TerminalInputCapabilityProviding,
      let configurableReader = terminalInputReader as? any TerminalInputCapabilityConfiguring
    else {
      return
    }
    configurableReader.updateInputCapabilities(provider.resolvedInputCapabilities)
  }

}

extension RunLoop {
  /// Serves the host's synchronous pump call: drains and renders whatever
  /// the event pump holds, on the caller's turn.
  fileprivate func pumpDirectly(_ directPumpState: DirectRunLoopPumpState<EventPump>) {
    guard let eventPump = directPumpState.eventPump,
      directPumpState.exitReason == nil,
      directPumpState.error == nil,
      !directPumpState.isProcessing
    else {
      return
    }

    directPumpState.isProcessing = true
    defer {
      directPumpState.isProcessing = false
    }

    do {
      directPumpState.exitReason = try processPendingEventsSynchronously(
        from: eventPump,
        acquiredFrames: &directPumpState.renderedFrames
      )
    } catch {
      directPumpState.error = error
    }
  }
}

/// The run loop's share of a `.sync` session's synchronous pump. Confined to
/// the run loop's isolation: the run loop and the pump closure it installs in
/// its `SynchronousEventPumpDriver` are its only users.
private final class DirectRunLoopPumpState<Pump> {
  var eventPump: Pump?
  /// Frames committed this session, by the synchronous pump and by the run
  /// loop.
  var renderedFrames = 0
  var isProcessing = false
  var exitReason: RunLoopExitReason?
  var error: (any Error)?
  /// The run loop's own count as of its last ``sync(loopFrames:)``.
  private var syncedLoopFrames = 0

  /// Adds the frames the run loop committed since its last sync to
  /// `renderedFrames`, then sets the loop's count to that total, which
  /// includes the frames the synchronous pump committed in the meantime.
  /// Overwriting the total with the loop's count instead would drop them.
  func sync(loopFrames: inout Int) {
    renderedFrames += loopFrames - syncedLoopFrames
    loopFrames = renderedFrames
    syncedLoopFrames = loopFrames
  }
}

@available(*, unavailable)
extension DirectRunLoopPumpState: Sendable {}

final class KeyboardInputAdapter: TerminalInputReading {
  private let inputReader: any InputReading

  init(inputReader: any InputReading) {
    self.inputReader = inputReader
  }

  func inputEvents() -> AsyncStream<InputEvent> {
    let keyEvents = inputReader.events()
    return makeTaskBackedAsyncStream { continuation in
      for await keyPress in keyEvents {
        continuation.yield(InputEvent.key(keyPress))
      }
      continuation.finish()
    }
  }
}

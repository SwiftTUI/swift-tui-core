package import SwiftTUIGraph
import Synchronization

/// Staging gate for bound-at-capture state ownership (plan 2026-08-20-001).
/// Test-settable latch over `SWIFTTUI_STATE_CAPTURE_BINDING`; the bind pass
/// is the only production writer of captures, so with the gate off the
/// capture read rung is inert by construction.
package enum StateCaptureBindingConfiguration {
  private static let enabled = Atomic<Bool>(FeatureGate.stateCaptureBinding.initialIsEnabled())
  package static var isEnabled: Bool {
    get { enabled.load(ordering: .relaxed) }
    set { enabled.store(newValue, ordering: .relaxed) }
  }
}

/// The owner a wrapper copy was bound to when the body that captured it was
/// evaluated. A *resolver* input, not storage: reads and writes re-resolve
/// the live node from these handles on every access — exactly like the
/// graph-slot location closures — so checkpoint rewind and dormant archives
/// observe nothing new.
package struct StateCaptureBinding {
  /// The exact node-lifetime handle the enclosing body evaluation bound.
  package let owner: StateOwnerHandle
  /// The evaluation's resolve identity, for the dead-owner refresh: when the
  /// handle no longer resolves, the identity maps through the live graph's
  /// identity index to the current occupant node (same graph scope only, so
  /// committed removal still falls through).
  package let identity: Identity
  package let graphScope: StateGraphScopeID
  /// The wrapper container's discovered-property path — the same value
  /// `DynamicPropertyPathScope.current` holds during the wrapper's
  /// `update(in:)` — so a capture-minted location names the identical
  /// path-qualified slot.
  package let path: StateSlotPath
  /// Whether the owner's node had no invalidator when the bind pass ran: the
  /// one-shot `DefaultRenderer` snapshot path, whose graph is not a mount
  /// lifetime. Its writes mirror into the authored seed (`State`'s graph-slot
  /// setter), and a write whose capture later misses keeps that mirror, since
  /// a later snapshot of the same view value is its only reader. A capture of
  /// an invalidator-backed owner that misses names a retired mount lifetime,
  /// and its write is discarded (STUI-1173, STUI-1241).
  package let isSnapshotOwner: Bool
  /// The registry of the owner's graph, so a write from a `.task` body or a
  /// callback reaches it without a thread-ambient lookup.
  package let route: LiveGraphRoute

  package init(
    owner: StateOwnerHandle,
    identity: Identity,
    graphScope: StateGraphScopeID,
    path: StateSlotPath,
    isSnapshotOwner: Bool = false,
    liveGraphs: LiveViewGraphRegistry? = LiveViewGraphRegistry.current
  ) {
    self.owner = owner
    self.identity = identity
    self.graphScope = graphScope
    self.path = path
    self.isSnapshotOwner = isSnapshotOwner
    self.route = LiveGraphRoute(liveGraphs)
  }
}

// Carries a route to its graph's registry, so it stays in the isolation
// domain that bound it.
@available(*, unavailable)
extension StateCaptureBinding: Sendable {}

/// Independent routes carried by a prepared private working copy. Owned slots
/// are optional: graphless rendering still captures environment and services.
package struct DynamicPropertyCaptureContext {
  package var ownedSlot: StateCaptureBinding?
  package var environment: EnvironmentValues
  package var focusedValues: CapturedFocusedValuesRoute

  package func appending(_ index: Int) -> Self {
    var copy = self
    if let ownedSlot {
      copy.ownedSlot = StateCaptureBinding(
        owner: ownedSlot.owner,
        identity: ownedSlot.identity,
        graphScope: ownedSlot.graphScope,
        path: ownedSlot.path.appending(index),
        isSnapshotOwner: ownedSlot.isSnapshotOwner,
        liveGraphs: ownedSlot.route.registry
      )
    }
    return copy
  }
}

/// The graph route is live; `snapshot` remains only as the graphless fallback.
package struct CapturedFocusedValuesRoute {
  package var graphScope: StateGraphScopeID?
  package var snapshot: FocusedValues
  /// The registry of the capturing graph; see ``StateCaptureBinding/route``.
  package var route: LiveGraphRoute

  package init(
    graphScope: StateGraphScopeID?,
    snapshot: FocusedValues,
    liveGraphs: LiveViewGraphRegistry? = LiveViewGraphRegistry.current
  ) {
    self.graphScope = graphScope
    self.snapshot = snapshot
    self.route = LiveGraphRoute(liveGraphs)
  }

  package var current: FocusedValues {
    graphScope.flatMap {
      LiveFocusedValuesRegistry.currentFocusedValues(for: $0, in: route.resolved)
    } ?? snapshot
  }
}

@available(*, unavailable)
extension DynamicPropertyCaptureContext: Sendable {}

@available(*, unavailable)
extension CapturedFocusedValuesRoute: Sendable {}

/// Framework-internal capture preparation, separate from the public mutating
/// update pass and its reuse certificate. Typed custom wrappers inherit this
/// preparation through their stored built-ins without a public owner protocol.
package protocol CaptureBindableDynamicProperty {
  /// Overwrites the private copy immediately before authored code consumes it.
  mutating func bindCapture(_ context: DynamicPropertyCaptureContext)
}

/// Census over capture binding and imperative-state resolution: which bind
/// outcomes and which resolution rungs served. Counters are DEBUG-only (the
/// release body of `record` is empty); the event vocabulary is available in
/// every configuration so call sites need no conditional compilation.
package enum StateCaptureCensus {
  package enum Event: String, CaseIterable, Sendable {
    // Bind-pass outcomes.
    case bindBound = "state.captureBind.bound"
    case bindSkippedTier = "state.captureBind.skippedTier"
    case bindNoOwner = "state.captureBind.noOwner"
    case focusUnprepared = "focus.capture.unprepared"
    case focusRetired = "focus.capture.retiredOwner"
    case gestureUnprepared = "gesture.capture.unprepared"
    case gestureRetired = "gesture.capture.retiredOwner"
    // Imperative read-path rungs (plan Stage 0 ladder census + capture rungs).
    case captureHit = "state.capture.hit"
    case captureRefreshedOwner = "state.capture.refreshedOwner"
    case captureMiss = "state.capture.miss"
    case ladderExactOwner = "state.ladder.exactOwner"
    case seedFallback = "state.ladder.seedFallback"
  }

  #if DEBUG
    private static let counts = Mutex<[Event: Int]>([:])

    /// Suite-scale census instrument (plan 2026-08-20-001 Stages 0/4/5):
    /// when `SWIFTTUI_STATE_CAPTURE_CENSUS_FILE` names a file, every
    /// ladder/seed/miss/skip event appends one line there — `sort | uniq -c`
    /// over a full-suite run is the rung census that gates ladder deletion.
    /// Hit-path events (`captureHit`, `captureRefreshedOwner`, `bindBound`)
    /// stay counter-only: they are hot and carry no deletion signal.
    private static let censusFilePath: String? =
      FeatureFlags.environmentValue(.stateCaptureCensusFile)

    private static func emitCensusLine(for event: Event) {
      guard let censusFilePath else {
        return
      }
      switch event {
      case .captureHit, .captureRefreshedOwner, .bindBound:
        return
      case .bindSkippedTier, .bindNoOwner, .captureMiss, .ladderExactOwner,
        .seedFallback, .focusUnprepared, .focusRetired, .gestureUnprepared, .gestureRetired:
        DebugLogRouter.emit(
          "[STATE-CENSUS] \(event.rawValue)\n",
          toFileAt: censusFilePath
        )
      }
    }
  #endif

  @inline(__always)
  package static func record(_ event: Event) {
    #if DEBUG
      counts.withLock { $0[event, default: 0] += 1 }
      emitCensusLine(for: event)
    #endif
  }

  #if DEBUG
    package static func count(of event: Event) -> Int {
      counts.withLock { $0[event] ?? 0 }
    }

    package static func resetForTesting() {
      counts.withLock { $0.removeAll(keepingCapacity: false) }
    }
  #endif
}

import SwiftTUIPrimitives
import Synchronization

package enum ReuseDenialReason: String, CaseIterable, Sendable {
  case cacheCanReuseDenied = "cache-can-reuse-denied"
  case cacheDirty = "cache-dirty"
  case cacheEnvMismatch = "cache-env-mismatch"
  case cacheEnvironmentMismatch = "cache-environment-mismatch"
  case cacheForeignParentedChild = "cache-foreign-parented-child"
  case cacheMiss = "cache-miss"
  case cacheNoRetainedSupport = "cache-no-retained-support"
  case cacheNodeDeparted = "cache-node-departed"
  case cacheNotPresent = "cache-not-present"
  case cacheStaleIslandDescendant = "cache-stale-island-descendant"
  case cacheStaleSignature = "cache-stale-signature"
  case cacheStaleSnapshot = "cache-stale-snapshot"
  case cacheTransaction = "cache-transaction"
  case cacheTransactionMismatch = "cache-transaction-mismatch"
  case cacheVisited = "cache-visited"
  case canReuseDenied = "can-reuse-denied"
  case dirty = "dirty"
  case dynamicPropertyChanged = "dynamic-property-changed"
  case dynamicPropertyUncertified = "dynamic-property-uncertified"
  case envMismatch = "env-mismatch"
  case foreignParentedChild = "foreign-parented-child"
  case invalidatedEmpty = "invalidated-empty"
  case invalidationConflict = "invalidation-conflict"
  case noNode = "no-node"
  case noRetainedSupport = "no-retained-support"
  case notPresent = "not-present"
  case staleIslandDescendant = "stale-island-descendant"
  case staleSnapshot = "stale-snapshot"
  case suppressed = "suppressed"
  case transaction = "transaction"
  case visited = "visited"

  /// Records a node-level denial reached through the resolved-node cache.
  package var cached: Self {
    switch self {
    case .canReuseDenied: .cacheCanReuseDenied
    case .dirty: .cacheDirty
    case .envMismatch: .cacheEnvMismatch
    case .foreignParentedChild: .cacheForeignParentedChild
    case .noRetainedSupport: .cacheNoRetainedSupport
    case .notPresent: .cacheNotPresent
    case .staleIslandDescendant: .cacheStaleIslandDescendant
    case .staleSnapshot: .cacheStaleSnapshot
    case .transaction: .cacheTransaction
    case .visited: .cacheVisited
    default: self
    }
  }
}

/// Diagnostic-only trace of **why retained reuse was denied** per node, armed by
/// `SWIFTTUI_TRACE=reuse` (default off). Inert and zero-cost when disabled.
///
/// Each resolve pass that recomputes a node instead of reusing it records the
/// reason (suppressed / env-mismatch / dirty / invalidation-conflict / …); for
/// `env-mismatch` it also records which environment keys differ. ``ViewGraph``
/// dumps and resets the per-frame histogram at `beginFrame`, so the
/// stream shows one `[REUSE-TRACE]` line per frame. Used to find what re-resolves
/// the background on sheet/palette open.
/// Process-global by design (F119): this subsystem's state is `Atomic`/`Mutex`
/// statics, safe to record from any isolation domain, but keyed by per-graph
/// frame IDs, so two concurrently rendering graphs interleave counters and
/// trace lines. The fix shape, if multi-session tracing needs it, is scoping
/// to the `ViewGraph` instance.
package enum ReuseDenialTrace {
  package static let fileEnvironmentVariableName = SwiftTUIEnvironmentVariable.reuseTraceFile
    .rawValue

  private static let _isEnabled = Atomic<Bool>(
    DebugTraceSelection.current.isArmed(.reuse, switch: .reuseTrace, file: .reuseTraceFile)
  )
  package static var isEnabled: Bool {
    get { _isEnabled.load(ordering: .relaxed) }
    set { _isEnabled.store(newValue, ordering: .relaxed) }
  }

  /// The file that each `[REUSE-TRACE]` line is appended to (created if
  /// missing). `SWIFTTUI_REUSE_TRACE_FILE` names it, and arms the trace. When
  /// `nil`, the lines go to `reuse.log` in the debug bundle or in the run's
  /// directory. Resolved once on first emit; settable for tests.
  private static let _outputFilePath = Mutex<String?>(
    FeatureFlags.environmentValue(.reuseTraceFile)
  )
  package static var outputFilePath: String? {
    get { _outputFilePath.withLock { $0 } }
    set { _outputFilePath.withLock { $0 = newValue } }
  }

  private static let _reasonCounts = Mutex<[ReuseDenialReason: Int]>([:])
  package private(set) static var reasonCounts: [ReuseDenialReason: Int] {
    get { _reasonCounts.withLock { $0 } }
    set { _reasonCounts.withLock { $0 = newValue } }
  }
  private static let _environmentKeyDiffCounts = Mutex<[String: Int]>([:])
  package private(set) static var environmentKeyDiffCounts: [String: Int] {
    get { _environmentKeyDiffCounts.withLock { $0 } }
    set { _environmentKeyDiffCounts.withLock { $0 = newValue } }
  }
  private static let _invalidatedIdentityPaths = Mutex<Set<String>>([])
  package private(set) static var invalidatedIdentityPaths: Set<String> {
    get { _invalidatedIdentityPaths.withLock { $0 } }
    set { _invalidatedIdentityPaths.withLock { $0 = newValue } }
  }
  private static let _suppressionScopeDescriptions = Mutex<[String]>([])
  package private(set) static var suppressionScopeDescriptions: [String] {
    get { _suppressionScopeDescriptions.withLock { $0 } }
    set { _suppressionScopeDescriptions.withLock { $0 = newValue } }
  }

  package static func record(_ reason: ReuseDenialReason) {
    guard isEnabled else { return }
    _reasonCounts.withLock { $0[reason, default: 0] += 1 }
  }

  /// Identity paths denied for `suppressed` this frame (capped), so a
  /// multi-hundred-node `suppressed=` count can be decomposed by subtree —
  /// e.g. tab-strip chrome vs content payload on a focus-move frame.
  private static let _suppressedIdentityPaths = Mutex<[String]>([])
  package private(set) static var suppressedIdentityPaths: [String] {
    get { _suppressedIdentityPaths.withLock { $0 } }
    set { _suppressedIdentityPaths.withLock { $0 = newValue } }
  }

  private static let maxRecordedSuppressedIdentityPaths = 512

  package static func recordSuppressedIdentity(_ path: String) {
    guard isEnabled,
      suppressedIdentityPaths.count < maxRecordedSuppressedIdentityPaths
    else { return }
    _suppressedIdentityPaths.withLock { $0.append(path) }
  }

  package static func recordEnvironmentKeyDiff(_ key: String) {
    guard isEnabled else { return }
    _environmentKeyDiffCounts.withLock { $0[key, default: 0] += 1 }
  }

  /// Records the set of invalidated identity paths seen on a conflict (deduped),
  /// to reveal which dirty ancestor blocks the background's descendants.
  package static func recordInvalidatedIdentity(_ path: String) {
    guard isEnabled else { return }
    _invalidatedIdentityPaths.withLock { _ = $0.insert(path) }
  }

  /// Identity paths denied for `invalidation-conflict` this frame (capped) —
  /// the `suppressed-paths` counterpart for the conflict reason, so a
  /// multi-hundred-node `invalidation-conflict=` count can be decomposed into
  /// the denied nodes themselves, not just the invalidated identities that
  /// caused the denials.
  private static let _conflictIdentityPaths = Mutex<[String]>([])
  package private(set) static var conflictIdentityPaths: [String] {
    get { _conflictIdentityPaths.withLock { $0 } }
    set { _conflictIdentityPaths.withLock { $0 = newValue } }
  }

  private static let maxRecordedConflictIdentityPaths = 512

  package static func recordConflictIdentity(_ path: String) {
    guard isEnabled,
      conflictIdentityPaths.count < maxRecordedConflictIdentityPaths
    else { return }
    _conflictIdentityPaths.withLock { $0.append(path) }
  }

  /// Identity paths denied for `no-node` this frame (capped) — the door
  /// consulted an identity with no live graph node, so the resolve minted a
  /// fresh subtree there. Decomposes a `no-node=` storm into the identities
  /// that failed to map (the coalesced flip+scroll seam's signature: a
  /// selective frame re-minting a committed subtree wholesale).
  private static let _noNodeIdentityPaths = Mutex<[String]>([])
  package private(set) static var noNodeIdentityPaths: [String] {
    get { _noNodeIdentityPaths.withLock { $0 } }
    set { _noNodeIdentityPaths.withLock { $0 = newValue } }
  }

  private static let maxRecordedNoNodeIdentityPaths = 512

  package static func recordNoNodeIdentity(_ path: String) {
    guard isEnabled,
      noNodeIdentityPaths.count < maxRecordedNoNodeIdentityPaths
    else { return }
    _noNodeIdentityPaths.withLock { $0.append(path) }
  }

  /// Test seam: observes each frame's reason histogram at `dumpAndReset`,
  /// before the per-frame reset erases it. Lets a deterministic fixture pin a
  /// specific frame's counter (e.g. the palette dismissal frame's
  /// `invalidation-conflict`) without parsing the emitted trace text.
  package typealias FrameSummaryObserver =
    @Sendable (_ frameID: UInt64, _ reasonCounts: [ReuseDenialReason: Int]) -> Void
  private static let _onFrameSummary = Mutex<FrameSummaryObserver?>(nil)
  package static var onFrameSummary: FrameSummaryObserver? {
    get { _onFrameSummary.withLock { $0 } }
    set { _onFrameSummary.withLock { $0 = newValue } }
  }

  /// Records a description of one leg of the frame's retained-reuse
  /// suppression scope (focus or press moves), so a
  /// multi-hundred-node `suppressed=` count can be attributed to the member
  /// identities whose ancestor/descendant matching produced it. Recorded by
  /// the run loop when it composes the scope; appears as a `| scope:` segment
  /// on the frame's trace line.
  package static func recordSuppressionScopeDescription(_ description: String) {
    guard isEnabled else { return }
    _suppressionScopeDescriptions.withLock { $0.append(description) }
  }

  /// Records one dirty-plan's frontier target identities (per resolve pass),
  /// so overlapping-target multiplicity — the same subtree resolved by more
  /// than one frontier evaluator in a frame — is attributable from the trace.
  private static let _planTargetDescriptions = Mutex<[String]>([])
  package private(set) static var planTargetDescriptions: [String] {
    get { _planTargetDescriptions.withLock { $0 } }
    set { _planTargetDescriptions.withLock { $0 = newValue } }
  }

  package static func recordPlanTargets(_ paths: [String]) {
    guard isEnabled else { return }
    _planTargetDescriptions.withLock { $0.append(paths.joined(separator: "+")) }
  }

  package static func reset() {
    _reasonCounts.withLock { $0.removeAll(keepingCapacity: true) }
    _environmentKeyDiffCounts.withLock { $0.removeAll(keepingCapacity: true) }
    _invalidatedIdentityPaths.withLock { $0.removeAll(keepingCapacity: true) }
    _suppressionScopeDescriptions.withLock { $0.removeAll(keepingCapacity: true) }
    _suppressedIdentityPaths.withLock { $0.removeAll(keepingCapacity: true) }
    _conflictIdentityPaths.withLock { $0.removeAll(keepingCapacity: true) }
    _noNodeIdentityPaths.withLock { $0.removeAll(keepingCapacity: true) }
    _planTargetDescriptions.withLock { $0.removeAll(keepingCapacity: true) }
  }

  /// Writes the accumulated histogram (if non-empty) and resets it.
  /// Called at `ViewGraph.beginFrame`, so each line summarizes the frame that
  /// just finished resolving.
  package static func dumpAndReset(frameID: UInt64) {
    if isEnabled, !reasonCounts.isEmpty {
      onFrameSummary?(frameID, reasonCounts)
    }
    guard isEnabled, !reasonCounts.isEmpty || !suppressionScopeDescriptions.isEmpty
    else {
      reset()
      return
    }
    var line = "[REUSE-TRACE] frame=\(frameID) recompute-reasons:"
    for (reason, count) in reasonCounts.sorted(by: { $0.value > $1.value }) {
      line += " \(reason.rawValue)=\(count)"
    }
    if !environmentKeyDiffCounts.isEmpty {
      line += " | env-diffs:"
      for (key, count) in environmentKeyDiffCounts.sorted(by: { $0.value > $1.value }) {
        line += " \(key)=\(count)"
      }
    }
    if !invalidatedIdentityPaths.isEmpty {
      line += " | invalidated: " + invalidatedIdentityPaths.sorted().joined(separator: ",")
    }
    if !suppressionScopeDescriptions.isEmpty {
      line += " | scope: " + suppressionScopeDescriptions.joined(separator: ";")
    }
    if !suppressedIdentityPaths.isEmpty {
      line += " | suppressed-paths: " + suppressedIdentityPaths.joined(separator: ",")
    }
    if !conflictIdentityPaths.isEmpty {
      line += " | conflict-paths: " + conflictIdentityPaths.joined(separator: ",")
    }
    if !noNodeIdentityPaths.isEmpty {
      line += " | no-node-paths: " + noNodeIdentityPaths.joined(separator: ",")
    }
    if !planTargetDescriptions.isEmpty {
      line += " | plan-targets: " + planTargetDescriptions.joined(separator: ";")
    }
    line += "\n"
    emit(line)
    reset()
  }

  private static func emit(_ message: String) {
    DebugLogRouter.emitTrace(message, override: outputFilePath, fileName: "reuse.log")
  }
}

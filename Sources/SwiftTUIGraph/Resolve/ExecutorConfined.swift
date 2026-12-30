/// Single audited unchecked-Sendable carrier that lets a session's
/// `@TaskLocal` reference its owning actor's non-`Sendable` state across
/// `await` points, child tasks, and OS thread hops without locks or global
/// singletons.
///
/// Every read verifies the caller is executing on `owner`'s serial executor
/// via `preconditionIsolated` (release-checked, matching
/// `withCheckedMainActorAccess`), turning any cross-executor access into an
/// immediate, attributable crash rather than a data race.
///
/// This file is the sole allowlisted unchecked-Sendable site in
/// `Scripts/check_concurrency_safety_policies.sh`. Do not copy this pattern
/// elsewhere; route per-session non-`Sendable` state through
/// `LiveViewGraphRegistry` instead.
package final class ExecutorConfined<Value>: @unchecked Sendable {
  private enum Owner {
    case mainActor
    case custom(any Actor)
  }

  private let owner: Owner
  private let storage: Value

  package init(_ value: Value, owner: any Actor) {
    self.owner = owner === MainActor.shared ? .mainActor : .custom(owner)
    self.storage = value
  }

  package var ownerActor: any Actor {
    switch owner {
    case .mainActor: MainActor.shared
    case .custom(let actor): actor
    }
  }

  /// Returns the confined value after confirming execution on `owner`'s
  /// serial executor.
  @inline(__always)
  package func get() -> Value {
    switch owner {
    case .mainActor:
      MainActor.preconditionIsolated(
        "ExecutorConfined accessed off the main actor — session state was "
          + "reached from a different executor or @concurrent worker."
      )
    case .custom(let actor):
      actor.preconditionIsolated(
        "ExecutorConfined accessed off its owning actor — session state was "
          + "reached from a different executor or @concurrent worker."
      )
    }
    return storage
  }
}

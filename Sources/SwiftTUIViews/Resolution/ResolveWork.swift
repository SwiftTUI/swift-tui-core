import SwiftTUICore
import Synchronization

/// A typed child result and its explicit continuation. Scheduling never invokes
/// another work item inline: the driver owns every descent and resume step.
package struct ResolveWork<Value> {
  private let scope: ResolveContinuationScope
  private let start: (ResolveWorkDriver, @escaping (Value) -> Void) -> Void

  private init(
    scope: ResolveContinuationScope = ResolveContinuationScope(),
    _ start:
      @escaping (
        ResolveWorkDriver, @escaping (Value) -> Void
      ) -> Void
  ) {
    self.scope = scope
    self.start = start
  }

  package static func value(_ value: Value) -> Self {
    Self { _, complete in complete(value) }
  }

  package static func deferred(_ build: @escaping () -> Self) -> Self {
    Self { driver, complete in build().enqueue(on: driver, complete: complete) }
  }

  package func map<Next>(
    _ transform: @escaping (Value) -> Next
  ) -> ResolveWork<Next> {
    let continuationScope = ResolveContinuationScope()
    return ResolveWork<Next>(scope: continuationScope) { driver, complete in
      enqueue(on: driver) { value in
        driver.enqueue(scope: continuationScope) { complete(transform(value)) }
      }
    }
  }

  package func flatMap<Next>(
    _ transform: @escaping (Value) -> ResolveWork<Next>
  ) -> ResolveWork<Next> {
    let continuationScope = ResolveContinuationScope()
    return ResolveWork<Next>(scope: continuationScope) { driver, complete in
      enqueue(on: driver) { value in
        driver.enqueue(scope: continuationScope) {
          transform(value).enqueue(on: driver, complete: complete)
        }
      }
    }
  }

  private func enqueue(
    on driver: ResolveWorkDriver,
    complete: @escaping (Value) -> Void
  ) {
    driver.enqueue(scope: scope) { start(driver, complete) }
  }

  package func run() -> Value {
    ResolveWorkDiagnostics.withDrain { depth in
      if FeatureFlags.isEnabled(.assertIterativeResolve, default: false) {
        precondition(depth == 1, "Nested synchronous resolve drain")
      }
      return drainToCompletion()
    }
  }

  private func drainToCompletion() -> Value {
    let driver = ResolveWorkDriver()
    var result: Value?
    var completed = false
    enqueue(on: driver) { value in
      result = value
      completed = true
    }
    driver.drain()
    precondition(completed, "Resolve work did not complete")
    return result!
  }
}

private final class ResolveWorkDriver {
  private struct Job {
    let scope: ResolveContinuationScope
    let operation: () -> Void
  }

  private var jobs: [Job] = []

  func enqueue(scope: ResolveContinuationScope, _ job: @escaping () -> Void) {
    jobs.append(Job(scope: scope, operation: job))
  }

  func drain() {
    while let job = jobs.popLast() { job.scope.run(job.operation) }
  }
}

/// Only the effective scope is reinstalled for a step. Ancestral scopes do not
/// add native stack frames; their mutable ledgers remain owned by continuations.
/// The immutable capture is shared by queued work instead of copying and
/// retaining each ambient field whenever a continuation is enqueued.
private final class ResolveContinuationScope {
  let node = ViewNodeContext.current
  let authoring = currentStateOwnerScope()
  let environment = EnvironmentValuesStorage.current
  let entity = ResolveEntityRouteStorage.current
  let lifetime = ResolveLifetimeScopeContext.current
  let styleLedger = StyleRouteInstallationLedgerStorage.current
  let forksStyles = StyleRouteInstallationLedgerStorage.forksPerDeclaredChild
  let observation = MemoObservationCertificateScope.current
  let dormantPolicy = DormantStateSlotPolicyScope.current

  func run(_ body: () -> Void) {
    HandlerInvocationScope.evaluating { runEvaluation(body) }
  }

  private func runEvaluation(_ body: () -> Void) {
    StyleRouteInstallationLedgerStorage.withForksPerDeclaredChild(forksStyles) {
      runScopes(body)
    }
  }

  private func runScopes(_ body: () -> Void) {
    ViewNodeContext.withCurrentValue(node) {
      withStateOwnerScope(authoring) {
        EnvironmentValuesStorage.binding(environment) {
          withResolveEntityRoute(entity) {
            ResolveLifetimeScopeContext.withValue(lifetime) {
              StyleRouteInstallationLedgerStorage.withCurrent(styleLedger) {
                MemoObservationCertificateScope.withValue(observation) {
                  DormantStateSlotPolicyScope.$current.withValue(dormantPolicy) {
                    ViewUpdateGuard.withViewUpdate(body)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Diagnostic only; no graph or continuation survives a completed run. A
/// drain is synchronous, so its depth is per thread; the maximum is
/// process-wide.
package enum ResolveWorkDiagnostics {
  private static let depth = ThreadScopedValue<Int>()
  private static let maximum = Atomic<Int>(0)

  /// The synchronous drains active on this thread.
  package static var activeDrains: Int {
    depth.current ?? 0
  }

  package static var maximumDrains: Int {
    maximum.load(ordering: .relaxed)
  }

  package static func reset() {
    precondition(activeDrains == 0)
    maximum.store(0, ordering: .relaxed)
  }

  static func withDrain<Result>(_ body: (Int) -> Result) -> Result {
    let next = activeDrains + 1
    maximum.max(next, ordering: .relaxed)
    return depth.withValue(next) { body(next) }
  }
}

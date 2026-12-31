import SwiftTUICore
import Synchronization

/// Criteria used to determine when an animation is considered complete
/// for the purposes of firing completion callbacks.
///
/// Matches SwiftUI's `AnimationCompletionCriteria`.
public struct AnimationCompletionCriteria: Equatable, Sendable {
  package let barrier: AnimationCompletionBarrier

  /// Fires when the animation reaches its final value, even if visual
  /// overshoot is still in progress.
  public static let logicallyComplete = AnimationCompletionCriteria(barrier: .logicallyComplete)

  /// Fires after the system fully removes the animation.
  public static let removed = AnimationCompletionCriteria(barrier: .removed)
}

/// Monotonic allocator for `AnimationBatchID` values.  Each call to
/// `withAnimation` gets a fresh ID so the animation controller can
/// associate every animation enqueued in that scope with a single
/// completion closure.
enum AnimationBatchIDAllocator {
  private static let counter = Atomic<UInt64>(0)

  static func next() -> AnimationBatchID {
    AnimationBatchID(counter.wrappingAdd(1, ordering: .relaxed).newValue)
  }
}

/// Executes `body` with the specified animation applied to any state
/// changes that occur during its execution.
///
/// State writes inside `body` carry animation intent to the next frame.
/// In that frame, the animation controller samples the start and end values.
/// Then it interpolates the values over the animation curve.
///
/// The function runs synchronously in the caller's isolation. It binds the
/// transaction for the body's duration only (a `Task` the body starts does
/// not inherit it); each state write inside `body` forwards it to the
/// session that owns the written state.
///
/// Passing `nil` explicitly disables animation for the scope.
@discardableResult
public func withAnimation<Result>(
  _ animation: Animation? = .default,
  _ body: () throws -> Result
) rethrows -> Result {
  let request: AnimationRequest
  if let animation {
    let box = animation.animationBox
    // A frame head's draft (bound on this thread) learns the concrete
    // animation now. Elsewhere the box itself carries it: the controller
    // re-hydrates an unregistered box when the write's frame processes it.
    if AnimationRegistrationStorage.isBound {
      AnimationRegistrationStorage.boundSink?.registerAnimationBox(box, payload: animation)
    }
    request = .animate(box)
  } else {
    request = .disabled
  }
  return try AnimationContextStorage.withContext({ $0.request = request }, body)
}

/// Executes `body` and applies the animation intent of `transaction` to its state changes.
/// This function is the transaction-valued form of ``withAnimation(_:_:)``.
/// It matches `withTransaction` in SwiftUI.
///
/// A default (`.inherit`) transaction leaves the enclosing scope's intent
/// in place. `disablesAnimations` suppresses it. A transaction that contains an
/// animation scopes that animation exactly like `withAnimation`.
///
/// Like ``withAnimation(_:_:)``, the function runs synchronously in the
/// caller's isolation.
@discardableResult
public func withTransaction<Result>(
  _ transaction: Transaction,
  _ body: () throws -> Result
) rethrows -> Result {
  // Completions added with `addAnimationCompletion` open one batch for the
  // scope (the `withAnimation(_:completionCriteria:_:completion:)` path),
  // so every animation the body starts reports to every registered closure.
  try withCompletionBatch(transaction.pendingCompletions) {
    // Continuity and custom key values are scoped for every request shape
    // so state writes inside `body` can thread them onto their invalidation
    // segments. A metadata-only transaction (request `.inherit`) still
    // passes the enclosing scope's animation intent through untouched.
    try AnimationContextStorage.withContext(
      {
        $0.isExplicitTransactionScope = true
        $0.isContinuous = transaction.isContinuous
        $0.customValues = transaction.customValues
        $0.tracksVelocity = transaction.tracksVelocity
      }
    ) {
      try withTransactionRequestScope(transaction, body)
    }
  }
}

/// Executes `body` under the current transaction with one field changed:
/// the key-path form of ``withTransaction(_:_:)``, matching SwiftUI's
/// `withTransaction(_:_:_:)`.
///
/// The transaction starts from the enclosing scope's continuity and custom
/// key values and inherits its animation intent, so
/// `withTransaction(\.disablesAnimations, true) { ... }` inside a
/// `withAnimation` scope snaps just the writes in `body`.
@discardableResult
public func withTransaction<Result, Value>(
  _ keyPath: WritableKeyPath<Transaction, Value>,
  _ value: Value,
  _ body: () throws -> Result
) rethrows -> Result {
  var transaction = Transaction(
    request: .inherit,
    isContinuous: AnimationContextStorage.currentIsContinuous,
    customValues: AnimationContextStorage.currentCustomValues,
    tracksVelocity: AnimationContextStorage.currentTracksVelocity
  )
  transaction[keyPath: keyPath] = value
  return try withTransaction(transaction, body)
}

/// Opens a completion batch for `completions` around `body`: allocates the
/// batch ID, wraps every closure in its registration-time state owner scope,
/// and scopes the batch so each state write inside `body` carries its ID and
/// hands the closures to the written graph's sink. An empty list runs `body`
/// unchanged.
private func withCompletionBatch<Result>(
  _ completions: [TransactionCompletion],
  _ body: () throws -> Result
) rethrows -> Result {
  guard !completions.isEmpty else {
    return try body()
  }
  let snapshot = currentImperativeStateOwnerScopeSnapshot()
  let entries = completions.map { completion in
    let closure = completion.closure
    let scoped: () -> Void
    if let snapshot {
      scoped = { withImperativeStateOwnerScope(snapshot) { closure() } }
    } else {
      scoped = closure
    }
    return PendingAnimationCompletionBatch.Entry(barrier: completion.barrier, closure: scoped)
  }
  let batch = PendingAnimationCompletionBatch(
    batchID: AnimationBatchIDAllocator.next(),
    entries: entries
  )
  // Finish after unwinding the body's transaction, including when it throws:
  // completions no write delivered go to the sink in reach (a frame head's
  // draft, or the session the task works for), else run now.
  defer { batch.finish(fallback: SessionSinkLookup.fallbackAnimationCompletion) }
  return try AnimationContextStorage.withCompletionBatch(batch, body)
}

private func withTransactionRequestScope<Result>(
  _ transaction: Transaction,
  _ body: () throws -> Result
) rethrows -> Result {
  switch transaction.request {
  case .inherit:
    return try body()
  case .disabled:
    return try withAnimation(nil, body)
  case .animate(let box):
    if let animation = box.unwrap(as: Animation.self) {
      return try withAnimation(animation, body)
    }
    // A box that did not originate from a public `Animation` (package
    // internals) was registered at its origin; scope it directly.
    return try AnimationContextStorage.withContext({ $0.request = transaction.request }, body)
  }
}

/// Executes `body` with the specified animation and fires `completion`
/// when the animation completes.
///
/// The function creates a new `AnimationBatchID` for the scope.
/// Each state write inside `body` goes through the scheduler with that batch ID.
/// The animation controller fires `completion` after all animations and removal overlays in the batch drain.
/// If the body submits no state invalidation, the completion runs after the
/// body returns. Completions authored during a frame respect its commit and
/// lifecycle ordering, including frame cancellation.
///
/// `completionCriteria` is carried on the registration so the
/// controller can distinguish `.logicallyComplete` (curve returned nil)
/// from `.removed` (removal overlay purged). For a state change that does not
/// remove content, `.removed` fires with `.logicallyComplete` because there is
/// no retained removal overlay to drain.
///
/// `completion` is a plain closure in the caller's isolation, like every
/// other authored action closure on this surface (``Button``'s `action`,
/// `.onAppear`, toolbar and key-command handlers). The first state write in
/// `body` hands it to the session that owns the written state, which fires
/// it in that same isolation, so it can write view state directly. A scope
/// whose writes reach no session (an `@Observable` model written outside any
/// view, or no write at all) hands it to the session the current task works
/// for, else runs it right after `body`.
///
/// The closure is wrapped in its registration-time state-owner-scope
/// snapshot (the internal `ImperativeStateOwnerScopeSnapshot`), the same way
/// toolbar and key handlers are. The controller fires completions outside a
/// resolve pass, and a `@State` write without a bound state owner scope only
/// updates the seed a *fresh* node uses: nothing invalidates, which is
/// indistinguishable from the write not happening. The snapshot stores
/// identity instead of the `ViewNode`, so a completion that fires after its
/// owner is gone is inert and does not restore a dead node. A write from a
/// body-created closure whose owner was removed is discarded, not seeded, so
/// it never reaches a later mount.
@discardableResult
public func withAnimation<Result>(
  _ animation: Animation? = .default,
  completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
  _ body: () throws -> Result,
  completion: @escaping () -> Void
) rethrows -> Result {
  try withCompletionBatch(
    [TransactionCompletion(barrier: completionCriteria.barrier, closure: completion)]
  ) {
    try withAnimation(animation, body)
  }
}

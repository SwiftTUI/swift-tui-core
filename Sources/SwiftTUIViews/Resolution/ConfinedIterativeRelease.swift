import SwiftTUICore

/// `IterativeRelease` for a value that is not `Sendable`, such as an erased
/// view: its last owner releases it with a worklist in place of recursion.
///
/// The value stays on the isolation that made it. A release runs to its end on
/// one thread, so each thread drains a queue of its own.
package final class ConfinedIterativeRelease<Value> {
  private var storage: Value?

  package init(_ value: Value) {
    storage = value
  }

  package var value: Value { storage! }

  deinit {
    // The queue must hold the last reference before the drain starts.
    let queue = ConfinedReleaseQueue.current
    queue.enqueue(storage!)
    storage = nil
    queue.drain()
  }
}

private final class ConfinedReleaseQueue {
  private static let perThread = PerThreadInstance { ConfinedReleaseQueue() }
  static var current: ConfinedReleaseQueue { perThread.instance }

  private var pending: [Any] = []
  private var isDraining = false

  func enqueue(_ value: Any) {
    pending.append(value)
  }

  /// A nested release only enqueues. The outermost one drains.
  func drain() {
    guard !isDraining else { return }
    isDraining = true
    defer { isDraining = false }
    while let next = pending.popLast() {
      withExtendedLifetime(next) {}
    }
  }
}

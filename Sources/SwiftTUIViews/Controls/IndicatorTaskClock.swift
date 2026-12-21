/// A virtual driver installs the first deadline before it acknowledges the
/// indicator. The view task remains suspended until its owner cancels it.
@MainActor
package protocol IndicatorTickDriver: Sendable {
  func run(every interval: Duration, tick: @escaping @MainActor () -> Void) async
}

/// Task-scoped cadence dependency; production uses the continuous clock.
package enum IndicatorTaskClock {
  @TaskLocal package static var driver: (any IndicatorTickDriver)?

  /// Only indeterminate progress and active spinners use this clock. A normal
  /// session sleeps between ticks. A harness runs the same tick synchronously
  /// at each virtual deadline, inside the original task's state owner scope.
  @MainActor
  static func run(every interval: Duration, tick: @escaping @MainActor () -> Void) async {
    if let driver {
      let owner = currentImperativeStateOwnerScopeSnapshot()
      await driver.run(every: interval) {
        withImperativeStateOwnerScope(owner, tick)
      }
      return
    }
    while !Task.isCancelled {
      // recovery-ok: cancellation is checked even if the sleeper returned normally.
      try? await sleep(interval)
      guard !Task.isCancelled else { return }
      tick()
    }
  }

  /// The cadence dependency as a nominal type. A task-local whose value type
  /// is an `async` function type crashed release builds inside
  /// `swift_task_localValuePush` with null value-type metadata (Swift 6.3.3,
  /// macOS and Linux); a struct's metadata is static, so the binding is sound.
  package struct Sleep: Sendable {
    private let sleep: @Sendable (Duration) async throws -> Void

    package init(_ sleep: @escaping @Sendable (Duration) async throws -> Void) {
      self.sleep = sleep
    }

    package func callAsFunction(_ duration: Duration) async throws {
      try await sleep(duration)
    }
  }

  @TaskLocal package static var sleep = Sleep { duration in
    try await Task.sleep(for: duration)
  }

  /// Binds `sleep` around the synchronous `operation`, so a task started
  /// inside it inherits the binding. Tests bind through here.
  package static func withSleep(_ sleep: Sleep, perform operation: () throws -> Void) rethrows {
    try $sleep.withValue(sleep, operation: operation)
  }
}

import SwiftTUICore

/// A virtual driver installs the first deadline before it acknowledges the
/// indicator. The view task remains suspended until its owner cancels it.
package protocol IndicatorTickDriver {
  var now: MonotonicInstant { get }
  func run(every interval: Duration, tick: @escaping () -> Void) async
}

/// Task-scoped cadence dependency; production uses the continuous clock.
package enum IndicatorTaskClock {
  /// The driver belongs to the session that bound it. Reading it on another
  /// isolation stops the process.
  @TaskLocal package static var driver: ExecutorConfined<any IndicatorTickDriver>?

  /// Quotient and remainder in integer time units keep coincident deadlines exact.
  package static func sample(elapsed: Duration, interval: Duration) -> (
    phase: UInt64, delay: Duration
  ) {
    let time = max(0, elapsed.attosecondCount)
    let step = max(1, interval.attosecondCount)
    return (UInt64(truncatingIfNeeded: time / step), Duration(attosecondCount: step - time % step))
  }

  static func phase(every interval: Duration, session: IndicatorSession?, fallback: UInt64)
    -> UInt64
  {
    if let driver = driver?.get() {
      return sample(elapsed: driver.now.offset, interval: interval).phase
    }
    return session?.currentPhase[interval] ?? fallback
  }

  /// Harnesses supply a virtual frame clock or individual controlled sleeps.
  /// In a live scene, aligned deadlines publish one phase to every subscriber.
  static func run(
    every interval: Duration,
    session: IndicatorSession?,
    tick: @escaping (UInt64) -> Void
  ) async {
    let dispatch = HandlerDescriptorIntake.DeferredDispatch.authored()
    if let driver = driver?.get() {
      await driver.run(every: interval) {
        let phase = sample(elapsed: driver.now.offset, interval: interval).phase
        dispatch { tick(phase) }
      }
      return
    }
    if let sleep {
      var elapsed = Duration.zero
      while !Task.isCancelled {
        // recovery-ok: cancellation is checked even if the sleeper returned normally.
        try? await sleep(interval)
        guard !Task.isCancelled else { return }
        elapsed = SaturatingConversion.adding(elapsed, interval)
        tick(sample(elapsed: elapsed, interval: interval).phase)
      }
      return
    }
    let clock = session ?? IndicatorSession()
    await clock.run(every: interval) { phase in dispatch { tick(phase) } }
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

  @TaskLocal package static var sleep: Sleep?

  /// Binds `sleep` around the synchronous `operation`, so a task started
  /// inside it inherits the binding. Tests bind through here.
  package static func withSleep(_ sleep: Sleep, perform operation: () throws -> Void) rethrows {
    try $sleep.withValue(sleep, operation: operation)
  }
}

/// One timeline per run loop. Broadcasting before the actor yields ensures
/// selective evaluation cannot present siblings on opposite sides of a tick.
package final class IndicatorSession: Equatable {
  private let origin = MonotonicInstant.now()
  private var subscribers: [Duration: [ObjectIdentifier: (UInt64) -> Void]] = [:]
  private(set) var currentPhase: [Duration: UInt64] = [:]

  package init() {}

  package static func == (lhs: IndicatorSession, rhs: IndicatorSession) -> Bool {
    lhs === rhs
  }

  private final class Registration {}

  func run(every interval: Duration, tick: @escaping (UInt64) -> Void) async {
    let registration = Registration()
    let id = ObjectIdentifier(registration)
    subscribers[interval, default: [:]][id] = tick
    defer {
      withExtendedLifetime(registration) {
        subscribers[interval]?[id] = nil
        if subscribers[interval]?.isEmpty == true {
          subscribers[interval] = nil
          currentPhase[interval] = nil
        }
      }
    }
    while !Task.isCancelled {
      let now = IndicatorTaskClock.sample(elapsed: origin.duration(to: .now()), interval: interval)
      if currentPhase[interval] != now.phase {
        currentPhase[interval] = now.phase
        if let listeners = subscribers[interval] {
          for callback in listeners.values { callback(now.phase) }
        }
      }
      // recovery-ok: the next loop condition handles cancellation.
      try? await Task.sleep(for: now.delay)
    }
  }
}

private enum IndicatorSessionKey: EnvironmentKey, ReaderAttributedEnvironmentKey {
  static let defaultValue: ConfinedValue<IndicatorSession>? = nil
}

extension EnvironmentValues {
  package var indicatorSession: IndicatorSession? {
    get { self[IndicatorSessionKey.self]?.value() }
    set { self[IndicatorSessionKey.self] = newValue.map { ConfinedValue($0) } }
  }

  package var indicatorSessionHandle: ConfinedValue<IndicatorSession>? {
    self[IndicatorSessionKey.self]
  }
}

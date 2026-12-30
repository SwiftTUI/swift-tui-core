import SwiftTUICore

/// A session's frame clock (``SessionConfiguration/clock``) in the run loop's
/// ``MonotonicInstant`` domain: the reading the run loop takes for each frame
/// and for its between-frame probes, and the sleep its deadline wakes use.
///
/// ``system`` is the process monotonic clock that `MonotonicInstant.now()`
/// reads, so the default session keeps one time domain with input stamps.
/// Any other clock is mapped onto that domain at the instant the
/// `SessionClock` is made: its readings advance from `MonotonicInstant.now()`
/// at that moment by exactly as much as the clock advances, and sleeps wait
/// on the clock itself. A manually stepped clock therefore drives every
/// frame-domain deadline of the session.
package struct SessionClock: Sendable {
  private let reading: @Sendable () -> MonotonicInstant
  private let sleeping: @Sendable (MonotonicInstant) async throws -> Void

  /// The process monotonic clock.
  package static let system = SessionClock(
    reading: { .now() },
    sleeping: { deadline in
      let delay = MonotonicInstant.now().duration(to: deadline)
      if delay > .zero {
        try await Task.sleep(for: delay)
      } else {
        try Task.checkCancellation()
      }
    }
  )

  private init(
    reading: @escaping @Sendable () -> MonotonicInstant,
    sleeping: @escaping @Sendable (MonotonicInstant) async throws -> Void
  ) {
    self.reading = reading
    self.sleeping = sleeping
  }

  /// Maps `clock` onto the run loop's time domain. A `ContinuousClock` maps to
  /// ``system``.
  package init(_ clock: any Clock<Duration>) {
    if clock is ContinuousClock {
      self = .system
    } else {
      self.init(mapping: clock)
    }
  }

  private init<C: Clock<Duration>>(mapping clock: C) {
    let origin = clock.now
    let base = MonotonicInstant.now()
    reading = { base.advanced(by: origin.duration(to: clock.now)) }
    sleeping = { deadline in
      try await clock.sleep(until: origin.advanced(by: base.duration(to: deadline)), tolerance: nil)
    }
  }

  /// The current instant.
  package func now() -> MonotonicInstant {
    reading()
  }

  /// Suspends until `deadline`, or throws `CancellationError` when the task
  /// is cancelled first.
  package func sleep(until deadline: MonotonicInstant) async throws {
    try await sleeping(deadline)
  }
}

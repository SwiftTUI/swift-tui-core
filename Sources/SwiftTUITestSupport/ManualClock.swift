import Synchronization

/// A `Clock` that moves only when a test calls ``advance(by:)``.
///
/// Pass it as `SessionConfiguration.clock` to run a session's frames on
/// virtual time: animation and scroll-momentum deadlines, the run loop's
/// deadline wakes and its readiness probes all read it, so each
/// ``advance(by:)`` releases exactly the frames due by then.
@_spi(Testing) public final class ManualClock: Clock, Sendable {
  @_spi(Testing) public struct Instant: InstantProtocol, Hashable, Sendable {
    @_spi(Testing) public var offset: Duration

    @_spi(Testing) public init(offset: Duration = .zero) {
      self.offset = offset
    }

    @_spi(Testing) public func advanced(by duration: Duration) -> Instant {
      Instant(offset: offset + duration)
    }

    @_spi(Testing) public func duration(to other: Instant) -> Duration {
      other.offset - offset
    }

    @_spi(Testing) public static func < (lhs: Instant, rhs: Instant) -> Bool {
      lhs.offset < rhs.offset
    }
  }

  private struct Sleeper {
    var id: UInt64
    var deadline: Instant
    var continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var now = Instant()
    var sleepers: [Sleeper] = []
    var cancelledIDs: Set<UInt64> = []
    var nextID: UInt64 = 0
  }

  private let state = Mutex(State())
  private let sleepersChanged = ConditionSignal()

  @_spi(Testing) public init() {}

  @_spi(Testing) public var now: Instant {
    state.withLock { $0.now }
  }

  @_spi(Testing) public var minimumResolution: Duration { .zero }

  /// Tasks suspended in ``sleep(until:tolerance:)`` right now.
  @_spi(Testing) public var sleeperCount: Int {
    state.withLock { $0.sleepers.count }
  }

  /// Waits until exactly `count` tasks are suspended in
  /// ``sleep(until:tolerance:)``. Also returns when the task is cancelled.
  @_spi(Testing) public func waitForSleepers(_ count: Int) async {
    await sleepersChanged.wait { self.sleeperCount == count }
  }

  @_spi(Testing) public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws
  {
    let id = state.withLock { state -> UInt64 in
      state.nextID &+= 1
      return state.nextID
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let outcome = state.withLock { state -> Bool? in
          if state.cancelledIDs.remove(id) != nil { return false }
          if deadline <= state.now { return true }
          state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
          return nil
        }
        switch outcome {
        case true?: continuation.resume()
        case false?: continuation.resume(throwing: CancellationError())
        case nil: sleepersChanged.notify()
        }
      }
    } onCancel: {
      let sleeper = state.withLock { state -> Sleeper? in
        guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
          state.cancelledIDs.insert(id)
          return nil
        }
        return state.sleepers.remove(at: index)
      }
      sleepersChanged.notify()
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  /// Moves the clock forward and resumes every sleeper whose deadline has
  /// arrived, in deadline order.
  @_spi(Testing) public func advance(by duration: Duration) {
    let due = state.withLock { state -> [Sleeper] in
      state.now = state.now.advanced(by: duration)
      let now = state.now
      let due = state.sleepers.filter { $0.deadline <= now }.sorted { $0.deadline < $1.deadline }
      state.sleepers.removeAll { $0.deadline <= now }
      return due
    }
    sleepersChanged.notify()
    for sleeper in due {
      sleeper.continuation.resume()
    }
  }
}

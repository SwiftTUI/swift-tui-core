import SwiftTUICore
import Synchronization

/// Wakes the run loop on its own account: when a future deadline arrives, or
/// at once. A cooperative input reader can share its existing idle poll with
/// the deadline wake.
///
/// The deadline sleeper is one loop, ``run(clock:)``, that the event pump's
/// owner runs in a child task of the session run. ``schedule(deadline:)``
/// replaces the armed deadline (as cancelling and re-arming a sleep did) and
/// interrupts a sleep in progress, so the loop always sleeps toward the latest
/// request and a superseded deadline never wakes the run loop.
///
/// All mutable state is guarded by a `Mutex`, making this type safe for
/// concurrent access from multiple tasks.
package final class DeadlineWakeState: Sendable {
  private struct State: Sendable {
    var continuation: AsyncStream<Void>.Continuation?
    /// The armed deadline, `nil` once it has fired or was cleared.
    var deadline: MonotonicInstant?
    /// Advances on every ``schedule(deadline:)`` and ``cancel()``.
    var generation: UInt64 = 0
    /// The one suspended ``waitForSchedule(after:)``, by wait id.
    var waiter: (id: UInt64, continuation: CheckedContinuation<Void, Never>)?
    /// A wait whose task was cancelled before it suspended.
    var cancelledWaitID: UInt64?
    var nextWaitID: UInt64 = 0
    /// Shared idle-poll deadline for a cooperative input reader.
    var pollDeadline: ContinuousClock.Instant?
  }

  private let state = Mutex(State())
  private let polling: Bool

  init(polling: Bool = false) {
    self.polling = polling
  }

  func setContinuation(_ continuation: AsyncStream<Void>.Continuation) {
    state.withLock { $0.continuation = continuation }
  }

  /// Arms the wake for `deadline`, replacing any armed one.
  func schedule(deadline: MonotonicInstant) {
    let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
      state.deadline = deadline
      state.generation &+= 1
      return Self.takeWaiter(&state)
    }
    waiter?.resume()
  }

  /// Arms the shared poll deadline for a cooperative input reader.
  func schedule(sleepDuration: Duration, now: ContinuousClock.Instant = .now) {
    if polling {
      state.withLock { state in
        state.pollDeadline = now.advanced(by: sleepDuration)
      }
      return
    }
    schedule(deadline: MonotonicInstant.now().advanced(by: sleepDuration))
  }

  /// A timer-only WASI poll blocks input until it returns. Bound that one
  /// poll by both the normal input backoff and the nearest frame deadline.
  /// Once due, deliver exactly one wake without holding the state lock.
  func nextPollDelay(maximum: Duration, now: ContinuousClock.Instant = .now) -> Duration {
    let (delay, wake) = state.withLock { state -> (Duration, AsyncStream<Void>.Continuation?) in
      guard let deadline = state.pollDeadline else { return (maximum, nil) }
      if now < deadline { return (min(maximum, now.duration(to: deadline)), nil) }
      state.pollDeadline = nil
      return (maximum, state.continuation)
    }
    wake?.yield()
    return delay
  }

  /// Yields into the event pump stream now. The stream buffers one wake, so
  /// this joins a wake that is already waiting there. An armed deadline is
  /// left alone: the run loop asks for its next wake again at the end of the
  /// turn this one starts.
  func wakeNow() {
    state.withLock { $0.continuation }?.yield()
  }

  /// Disarms the deadline. The sleeper loop ends when its task is cancelled.
  func cancel() {
    let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
      state.pollDeadline = nil
      state.deadline = nil
      state.generation &+= 1
      return Self.takeWaiter(&state)
    }
    waiter?.resume()
  }

  /// The deadline sleeper. Runs until its task is cancelled.
  func run(clock: SessionClock) async {
    var seen: UInt64 = 0
    while !Task.isCancelled {
      let armed = state.withLock { state -> (UInt64, MonotonicInstant?) in
        (state.generation, state.deadline)
      }
      guard armed.0 != seen || armed.1 != nil else {
        await waitForSchedule(after: seen)
        continue
      }
      seen = armed.0
      guard let deadline = armed.1 else { continue }
      let elapsed = await sleep(until: deadline, unlessRescheduledAfter: seen, clock: clock)
      guard elapsed else { continue }
      let continuation = state.withLock { state -> AsyncStream<Void>.Continuation? in
        // A request after this deadline was armed supersedes it.
        guard state.generation == seen else { return nil }
        state.deadline = nil
        return state.continuation
      }
      continuation?.yield()
    }
  }

  /// Sleeps until `deadline`. Returns `false` instead when a newer request
  /// arrives first or the task is cancelled.
  private func sleep(
    until deadline: MonotonicInstant,
    unlessRescheduledAfter generation: UInt64,
    clock: SessionClock
  ) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        do {
          try await clock.sleep(until: deadline)
          return true
        } catch {
          // recovery-ok: a cancelled wait did not reach the deadline.
          return false
        }
      }
      group.addTask {
        await self.waitForSchedule(after: generation)
        return false
      }
      let elapsed = await group.next() ?? false
      group.cancelAll()
      return elapsed && !Task.isCancelled
    }
  }

  /// Returns once a request newer than `generation` exists, or when the
  /// calling task is cancelled.
  private func waitForSchedule(after generation: UInt64) async {
    let id = state.withLock { state -> UInt64 in
      state.nextWaitID &+= 1
      return state.nextWaitID
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeNow = state.withLock { state -> Bool in
          if state.generation != generation || state.cancelledWaitID == id {
            state.cancelledWaitID = nil
            return true
          }
          state.waiter = (id, continuation)
          return false
        }
        if resumeNow {
          continuation.resume()
        }
      }
    } onCancel: {
      let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
        guard let waiter = state.waiter, waiter.id == id else {
          state.cancelledWaitID = id
          return nil
        }
        state.waiter = nil
        return waiter.continuation
      }
      waiter?.resume()
    }
  }

  private static func takeWaiter(
    _ state: inout State
  ) -> CheckedContinuation<Void, Never>? {
    let waiter = state.waiter
    state.waiter = nil
    return waiter?.continuation
  }
}

/// Finishes the event pump's wake stream once every input source feeding it
/// has ended.
package final class EventPumpCompletion: Sendable {
  private let remainingStreams: Mutex<Int>

  init(remainingStreams: Int) {
    self.remainingStreams = Mutex(remainingStreams)
  }

  func streamFinished<Element>(
    _ continuation: AsyncStream<Element>.Continuation
  ) {
    let shouldFinish = remainingStreams.withLock { remainingStreams in
      remainingStreams -= 1
      return remainingStreams == 0
    }
    if shouldFinish {
      continuation.finish()
    }
  }
}

extension RunLoop {
  enum EventPumpTiming {
    static var coalescedPointerDrainYieldCount: Int { 4 }
  }

  package struct RenderEventDrain {
    var events: [RuntimeEvent]
    var coalescedEventBatches: Int
  }

  package func isCoalesciblePointerRuntimeEvent(
    _ event: RuntimeEvent
  ) -> Bool {
    event.coalescibleMouse != nil
  }
}

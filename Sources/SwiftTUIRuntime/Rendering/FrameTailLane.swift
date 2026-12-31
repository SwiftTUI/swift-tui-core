import Synchronization

/// One renderer's serial admission to its frame-tail work.
///
/// A lane owns no thread. It admits one job at a time in arrival order; the
/// admitted job then runs wherever the frame-tail policy places it (inline, or
/// on a shared task executor). A job waiting for admission is *queued* in the
/// ``FrameTailJobCancellationToken`` sense: it has not started and can still be
/// cancelled before start. When its token is cancelled before start, the
/// waiting job leaves the lane at once instead of waiting for the jobs ahead
/// of it, so the head that awaits it is not held up by a busy lane.
final class FrameTailLane: Sendable {
  private struct Waiter: Sendable {
    var id: UInt64
    var continuation: CheckedContinuation<Bool, Never>
  }

  private struct State: Sendable {
    var isBusy = false
    var nextWaiterID: UInt64 = 0
    var waiters: [Waiter] = []
  }

  private let state = Mutex(State())

  /// Waits for admission. Returns `false`, without admission, when `token`
  /// was cancelled before start while the job waited; every `true` must be
  /// paired with one ``release()``.
  func acquire(abandoningWhenCancelled token: FrameTailJobCancellationToken?) async -> Bool {
    let admittedNow = state.withLock { state in
      guard !state.isBusy else {
        return false
      }
      state.isBusy = true
      return true
    }
    if admittedNow {
      return true
    }

    return await withCheckedContinuation { continuation in
      let waiterID = state.withLock { state -> UInt64? in
        guard state.isBusy else {
          state.isBusy = true
          return nil
        }
        let id = state.nextWaiterID
        state.nextWaiterID &+= 1
        state.waiters.append(Waiter(id: id, continuation: continuation))
        return id
      }
      guard let waiterID else {
        continuation.resume(returning: true)
        return
      }
      // Fires inline when the token already left the queue. A token claimed
      // (started) by its caller before the job reached the lane keeps waiting;
      // only a cancel-before-start abandons the wait.
      token?.onRelease { [self] in
        guard token?.currentState == .cancelledBeforeStart else {
          return
        }
        abandon(waiterID)
      }
    }
  }

  /// Ends the current admission and admits the next waiting job, if any.
  func release() {
    let next = state.withLock { state -> Waiter? in
      precondition(state.isBusy, "frame-tail lane released while idle")
      guard !state.waiters.isEmpty else {
        state.isBusy = false
        return nil
      }
      return state.waiters.removeFirst()
    }
    next?.continuation.resume(returning: true)
  }

  /// Number of jobs waiting for admission; for tests.
  var waitingCount: Int {
    state.withLock { $0.waiters.count }
  }

  private func abandon(_ waiterID: UInt64) {
    let waiter = state.withLock { state -> Waiter? in
      guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else {
        return nil
      }
      return state.waiters.remove(at: index)
    }
    waiter?.continuation.resume(returning: false)
  }
}

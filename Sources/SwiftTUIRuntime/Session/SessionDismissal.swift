import Synchronization

/// The channel between a ``TerminalSession``'s live `dismissSession` action
/// and the run loop of its current run.
///
/// One per session, so the action a view captured keeps addressing the
/// session across runs. The run loop arms it with its event-pump wake for
/// the duration of each run and disarms it when the run ends. A request
/// while disarmed (between runs, or after the session ended) is dropped, not
/// latched, so it cannot end the next run the moment it starts.
///
/// `Sendable` because the action is nonisolated: a view may call it from a
/// `.task` on any executor.
package final class SessionDismissal: Sendable {
  private struct State: Sendable {
    var wake: (@Sendable () -> Void)?
    var isRequested = false
  }

  private let state = Mutex(State())

  package init() {}

  /// Accepts requests until ``disarm()``; `wake` makes the run loop look at
  /// ``consumeRequest()``.
  package func arm(wake: @escaping @Sendable () -> Void) {
    state.withLock { $0 = State(wake: wake) }
  }

  package func disarm() {
    state.withLock { $0 = State() }
  }

  /// Requests that the current run end with ``SessionExit/dismissed``. A
  /// no-op outside a run.
  package func request() {
    let wake = state.withLock { state -> (@Sendable () -> Void)? in
      guard let wake = state.wake else { return nil }
      state.isRequested = true
      return wake
    }
    wake?()
  }

  /// Whether a request arrived since the last call, clearing it.
  package func consumeRequest() -> Bool {
    state.withLock { state in
      defer { state.isRequested = false }
      return state.isRequested
    }
  }
}

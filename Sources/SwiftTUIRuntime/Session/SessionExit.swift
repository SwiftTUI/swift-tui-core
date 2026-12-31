/// How a ``TerminalSession/run(on:)`` call ended without an error.
public enum SessionExit: Sendable, Equatable {
  /// A view called `dismissSession`. The session keeps its view graph and
  /// state, and a later ``TerminalSession/run(on:)`` reattaches it.
  case dismissed
  /// The session ended: an exit key, a termination request, a signal, or end
  /// of input. The associated value says which.
  case terminated(RunLoopExitReason)
}

/// Errors ``TerminalSession/run(on:)`` throws.
public enum TerminalSessionError: Error, CustomStringConvertible {
  /// `run` was called on a different isolation than the one that created the
  /// session. Defense in depth for the compile-time binding of the session to
  /// its creator's actor.
  case isolationMismatch
  /// `run` was called while another `run` of the same session is active.
  case alreadyRunning
  /// The scene declaration could not be launched.
  case launch(AppLaunchError)
  /// The transport failed to deliver output or to set up the terminal.
  case transport(any Error)
  /// The runtime failed while running the scene.
  case runtime(any Error)

  public var description: String {
    switch self {
    case .isolationMismatch:
      "TerminalSession.run was called on a different isolation than the one that created it."
    case .alreadyRunning:
      "TerminalSession.run was called while the session is already running."
    case .launch(let error):
      error.description
    case .transport(let error):
      "Terminal transport failed: \(error)"
    case .runtime(let error):
      "Runtime failed: \(error)"
    }
  }
}

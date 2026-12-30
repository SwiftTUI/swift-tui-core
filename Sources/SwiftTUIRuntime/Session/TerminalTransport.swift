public import SwiftTUICore

/// A byte-level connection to one terminal: where a ``TerminalSession`` reads
/// input and writes presentation output.
///
/// A transport is a `Sendable` boundary value. It carries no view state and
/// no engine objects, so it can be created on any isolation (for example a
/// SwiftNIO channel handler) and passed to the actor that runs the session.
///
/// - The session calls ``events()`` once per ``TerminalSession/run(on:)`` and
///   iterates it until the sequence ends (end of input) or the run finishes.
/// - ``write(_:)`` is asynchronous on purpose: a transport applies
///   backpressure by not returning until it accepted the bytes. A thrown
///   error ends the run with ``TerminalSessionError/transport(_:)``.
/// - Terminal setup and teardown sequences (alternate screen, cursor, mouse
///   reporting) are written by the session through ``write(_:)``. Device
///   state that is not expressed in bytes, such as POSIX raw mode for a local
///   TTY, belongs to the transport.
public protocol TerminalTransport: Sendable {
  /// The event sequence ``events()`` returns.
  associatedtype Events: AsyncSequence<TerminalEvent, Never>

  /// What the connected terminal supports. Read once when a run starts.
  var capabilities: TerminalCapabilityProfile { get }

  /// The terminal grid size when a run starts. Later changes arrive as
  /// ``TerminalEvent/resize(_:)``.
  var initialSize: CellSize { get }

  /// The terminal's events for one run.
  func events() -> Events

  /// Writes presentation bytes, in order. Returns once the transport accepted
  /// them.
  func write(_ bytes: [UInt8]) async throws
}

/// A transport that drives a native local terminal through the existing
/// `TerminalHost` machinery (raw mode, capability probes, Kitty keyboard,
/// clipboard, appearance queries) instead of the byte-level
/// ``TerminalTransport`` requirements.
///
/// P3 contract between the transports (P3a) and the session (P3b): when the
/// transport passed to ``TerminalSession/run(on:)`` conforms, the session runs
/// on the returned resources, so the standard-I/O path keeps every
/// `TerminalHost` feature. Other transports go through the byte-level bridge.
package protocol NativeTerminalTransport: TerminalTransport {
  /// Builds the presentation surface, input reader and signal reader for one
  /// run. Called on the run's isolation; the resources never leave it.
  func makeNativeSessionResources(
    runtimeConfiguration: RuntimeConfiguration,
    environment: [String: String]
  ) throws -> SceneSessionResources
}

public import SwiftTUICore

/// A transport fed by the caller: events come in through an ``Input`` handle
/// and output goes to a caller-supplied `write` function.
///
/// Use it for terminals that are not a local device, such as an SSH channel
/// or a WebSocket:
///
/// ```swift
/// let (transport, input) = StreamTransport.makeStream(
///   initialSize: CellSize(width: 80, height: 24),
///   capabilities: .trueColor,
///   write: { bytes in try await outbound.write(bytes) }
/// )
/// ```
///
/// Input is bounded: at most ``inputBufferCapacity`` events wait for the
/// session, and ``Input/send(_:)`` suspends while that many are queued. Output
/// is awaited: the session does not issue the next ``write(_:)`` until the
/// `write` function returned, so a slow consumer slows presentation instead of
/// growing a buffer. Writes arrive in the order the session issues them.
///
/// The transport works on every platform, WASI included: it needs no threads
/// and no file descriptors.
///
/// Every ``events()`` call reads the same queue, one consumer at a time. A run
/// that ends (or is cancelled) leaves unread events queued for the next run;
/// ``Input/finish()`` ends input for every later run too.
public struct StreamTransport: TerminalTransport {
  /// How many events ``Input/send(_:)`` queues before it suspends.
  public static let inputBufferCapacity = TransportEventBuffer.defaultCapacity

  public let capabilities: TerminalCapabilityProfile
  public let initialSize: CellSize
  private let buffer: TransportEventBuffer
  private let writer: @Sendable ([UInt8]) async throws -> Void

  /// The caller's side of a ``StreamTransport``: delivers terminal events to
  /// the session. `Sendable`, so a channel handler on any isolation can own it.
  public struct Input: Sendable {
    let buffer: TransportEventBuffer

    /// Delivers one event. Suspends while the session's input buffer is full.
    /// Events sent after ``finish()`` are dropped. If the calling task is
    /// cancelled while suspended, the event is dropped and `send` returns.
    ///
    /// Concurrent senders are queued in the order they suspended; send from
    /// one task when ordering across events matters.
    public func send(_ event: TerminalEvent) async {
      await buffer.send(event)
    }

    /// Ends input. The session sees end of input after the events already
    /// sent. A `send` still suspended for room when `finish` is called
    /// returns without delivering its event. Calling `finish` again has no
    /// effect.
    public func finish() {
      buffer.finish()
    }
  }

  /// Creates a transport and the input handle that feeds it.
  ///
  /// - Parameters:
  ///   - initialSize: The terminal grid size when the run starts.
  ///   - capabilities: What the remote terminal supports.
  ///   - write: Receives presentation bytes in order. Return once they are
  ///     accepted; throw to end the run.
  public static func makeStream(
    initialSize: CellSize,
    capabilities: TerminalCapabilityProfile,
    write: @escaping @Sendable ([UInt8]) async throws -> Void
  ) -> (transport: StreamTransport, input: Input) {
    makeStream(
      initialSize: initialSize,
      capabilities: capabilities,
      bufferCapacity: inputBufferCapacity,
      write: write
    )
  }

  /// ``makeStream(initialSize:capabilities:write:)`` with an explicit input
  /// queue depth, for tests.
  package static func makeStream(
    initialSize: CellSize,
    capabilities: TerminalCapabilityProfile,
    bufferCapacity: Int,
    write: @escaping @Sendable ([UInt8]) async throws -> Void
  ) -> (transport: StreamTransport, input: Input) {
    let buffer = TransportEventBuffer(capacity: bufferCapacity)
    let transport = StreamTransport(
      capabilities: capabilities,
      initialSize: initialSize,
      buffer: buffer,
      writer: write
    )
    return (transport, Input(buffer: buffer))
  }

  private init(
    capabilities: TerminalCapabilityProfile,
    initialSize: CellSize,
    buffer: TransportEventBuffer,
    writer: @escaping @Sendable ([UInt8]) async throws -> Void
  ) {
    self.capabilities = capabilities
    self.initialSize = initialSize
    self.buffer = buffer
    self.writer = writer
  }

  /// The events sent through ``Input``, ending after ``Input/finish()``. A
  /// cancelled iteration ends without consuming further events.
  public func events() -> some AsyncSequence<TerminalEvent, Never> {
    TransportEventSequence(buffer: buffer)
  }

  /// Hands `bytes` to the `write` function given to
  /// ``makeStream(initialSize:capabilities:write:)`` and returns when it
  /// returns, rethrowing its error.
  public func write(_ bytes: [UInt8]) async throws {
    try await writer(bytes)
  }
}

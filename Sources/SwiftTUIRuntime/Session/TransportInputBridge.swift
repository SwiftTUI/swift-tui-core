import SwiftTUICore
import Synchronization

/// The terminal grid size of one bridged run.
///
/// Written by the event pump (a child task of the run) when the transport
/// reports a resize, read by the presentation surface on the run loop's
/// isolation.
final class TransportSurfaceSize: Sendable {
  private let size: Mutex<CellSize>

  init(_ initialSize: CellSize) {
    size = Mutex(Self.normalized(initialSize))
  }

  var current: CellSize {
    size.withLock { $0 }
  }

  func update(_ newSize: CellSize) {
    size.withLock { $0 = Self.normalized(newSize) }
  }

  /// A zero-sized grid cannot be laid out. Transports that do not know the
  /// size yet (for example before an SSH `pty-req`) fall back to 80x24 until
  /// their first resize.
  private static func normalized(_ size: CellSize) -> CellSize {
    guard size.width > 0, size.height > 0 else {
      return CellSize(width: 80, height: 24)
    }
    return size
  }
}

/// Input side of the byte-level bridge from a ``TerminalTransport`` to the
/// run loop's reader protocols.
///
/// One bridge belongs to one run. Input bytes go through
/// ``InjectedTerminalInputReader`` (the same parser and control-message
/// filter every injected host uses); resizes update ``size`` and wake the
/// run loop with `.windowChange` through an ``InProcessSignalReader``.
final class TransportInputBridge: Sendable {
  let inputReader: InjectedTerminalInputReader
  let signalReader: InProcessSignalReader
  let size: TransportSurfaceSize

  init(initialSize: CellSize) {
    let signalReader = InProcessSignalReader()
    let size = TransportSurfaceSize(initialSize)
    self.signalReader = signalReader
    self.size = size
    // Hosted control messages (resize/style frames) are not part of the
    // transport contract; a resize arrives as `TerminalEvent.resize`. The
    // control parser still strips them so they never reach key decoding.
    inputReader = InjectedTerminalInputReader()
  }

  /// Delivers the transport's events until the sequence ends or the calling
  /// child task is cancelled. The end of the sequence is end of input.
  func pump<Events: AsyncSequence<TerminalEvent, Never>>(_ events: Events) async {
    for await event in events {
      deliver(event)
    }
    if !Task.isCancelled {
      endInput()
    }
  }

  func deliver(_ event: TerminalEvent) {
    switch event {
    case .input(let bytes):
      guard !bytes.isEmpty else { return }
      inputReader.send(bytes)
    case .resize(let newSize):
      size.update(newSize)
      signalReader.send(.windowChange)
    case .focus:
      // The run loop has no window-focus input event yet, and the bridge
      // does not enable focus reporting (`CSI ? 1004 h`), so focus changes
      // carry no behavior in P3.
      break
    }
  }

  /// Ends input: the run loop finishes its current frame and returns
  /// ``RunLoopExitReason/inputEnded``.
  func endInput() {
    inputReader.finish()
  }

  /// Retires both readers after the run.
  func finish() {
    inputReader.finish()
    signalReader.finish()
  }
}

public import SwiftTUICore

/// One event a ``TerminalTransport`` delivers to a ``TerminalSession``.
///
/// Events are raw. The session owns decoding: `input` bytes go through the
/// same terminal input parser the standard-input reader uses, so escape
/// sequences, bracketed paste and mouse reports behave identically on every
/// transport. The end of a transport's event sequence means end of input.
public enum TerminalEvent: Sendable, Equatable {
  /// Bytes the terminal sent (key presses, paste, mouse and probe replies).
  case input([UInt8])
  /// The terminal grid changed size.
  case resize(CellSize)
  /// The terminal window gained (`true`) or lost (`false`) focus.
  case focus(Bool)
}

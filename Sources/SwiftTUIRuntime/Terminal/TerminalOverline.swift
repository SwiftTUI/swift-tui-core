extension TerminalCapabilityProfile {
  /// Check the session identity. A generic xterm TERM or a true-color
  /// profile alone gives no evidence of SGR 53 support.
  var supportsOverline: Bool {
    switch terminalName {
    case "wezterm": return true
    case "ghostty":
      guard let terminalVersion else { return false }
      let version = terminalVersion.drop(while: { $0 == "v" })
      let parts = version.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count >= 2, let major = UInt(parts[0]), let minor = UInt(parts[1]) else {
        return false
      }
      return (major, minor) >= (1, 4)
    default: return false
    }
  }
}

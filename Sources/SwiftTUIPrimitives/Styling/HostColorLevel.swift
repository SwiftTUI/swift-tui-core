/// The colour repertoire a host can display, in increasing order of precision.
/// A view can use a pattern or label when colour alone cannot convey a value.
public enum HostColorLevel: String, Comparable, CaseIterable, Sendable {
  case none
  case ansi16
  case ansi256
  case trueColor

  public static func < (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.none, .ansi16), (.none, .ansi256), (.none, .trueColor),
      (.ansi16, .ansi256), (.ansi16, .trueColor), (.ansi256, .trueColor):
      true
    default:
      false
    }
  }
}

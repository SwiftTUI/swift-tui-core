import SwiftTUICore

package enum TerminalProgress: Equatable, Sendable {
  case normal(Int)
  case failed(Int)
  case indeterminate
}

package enum TerminalProgressPreference: PreferenceKey {
  package static var defaultValue: TerminalProgress? { nil }

  package static func reduce(value: inout TerminalProgress?, nextValue: () -> TerminalProgress?) {
    if let next = nextValue() { value = next }
  }
}

extension ProgressView {
  /// Reports this indicator in the terminal tab or taskbar, where supported.
  ///
  /// Apply this to one progress view in a scene. If several opt in, the last
  /// one in view order wins. The host clears the indicator when that view
  /// leaves the tree. Snapshots, pipes and browser-only sessions emit nothing.
  ///
  /// - Parameter isError: Show the terminal's error state at the current percentage.
  public func terminalProgress(isError: Bool = false) -> some View {
    let percent = Int((100 * progressFraction(value: value, total: total)).rounded())
    let report: TerminalProgress =
      isError ? .failed(percent) : isIndeterminate ? .indeterminate : .normal(percent)
    return preference(key: TerminalProgressPreference.self, value: report)
  }
}

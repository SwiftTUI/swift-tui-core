import SwiftTUICore

/// The horizontal reading order for controls with directional chrome.
public enum LayoutDirection: Sendable {
  case leftToRight
  case rightToLeft
}

private enum LayoutDirectionKey: EnvironmentKey, ReaderAttributedEnvironmentKey {
  static let defaultValue = LayoutDirection.leftToRight
}

extension EnvironmentValues {
  /// The direction used by controls that mirror their chrome, including
  /// ``SwitchToggleStyle``. Defaults to ``LayoutDirection/leftToRight``.
  /// This does not change the bidirectional ordering of authored text.
  public var layoutDirection: LayoutDirection {
    get { self[LayoutDirectionKey.self] }
    set { self[LayoutDirectionKey.self] = newValue }
  }
}

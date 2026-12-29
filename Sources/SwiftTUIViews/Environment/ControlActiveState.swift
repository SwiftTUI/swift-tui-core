import SwiftTUICore

/// Whether the window containing a control currently has input focus.
public enum ControlActiveState: Equatable, Sendable {
  case key
  case inactive
}

private enum ControlActiveStateKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = ControlActiveState.key
}

extension EnvironmentValues {
  /// Terminal windows report focus changes through DEC mode 1004. A host
  /// without window-focus reporting keeps the default value, `.key`.
  public var controlActiveState: ControlActiveState {
    get { self[ControlActiveStateKey.self] }
    set { self[ControlActiveStateKey.self] = newValue }
  }
}

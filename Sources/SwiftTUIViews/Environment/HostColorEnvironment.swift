public import SwiftTUICore

private enum HostColorLevelKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = HostColorLevel.trueColor
}

extension EnvironmentValues {
  /// The colour depth available before layout. Browser and snapshot hosts
  /// default to true colour. Shared scenes choose the lower of the two levels.
  public var colorLevel: HostColorLevel {
    get { self[HostColorLevelKey.self] }
    set { self[HostColorLevelKey.self] = newValue }
  }
}

/// The subset of runtime keys documented in command help.
@_spi(Launch) public enum LaunchEnvironment {
  public static let accessibilityPalette = SwiftTUIEnvironmentVariable.accessibilityPalette.rawValue
  public static let accessible = SwiftTUIEnvironmentVariable.accessible.rawValue
  public static let ascii = SwiftTUIEnvironmentVariable.ascii.rawValue
  public static let bind = SwiftTUIEnvironmentVariable.bind.rawValue
  public static let companion = SwiftTUIEnvironmentVariable.companion.rawValue
  public static let companionPort = SwiftTUIEnvironmentVariable.companionPort.rawValue
  public static let cursorFollowsFocus = SwiftTUIEnvironmentVariable.cursorFollowsFocus.rawValue
  public static let debug = SwiftTUIEnvironmentVariable.debug.rawValue
  public static let debugDir = SwiftTUIEnvironmentVariable.debugDir.rawValue
  public static let differentiateWithoutColor = SwiftTUIEnvironmentVariable
    .differentiateWithoutColor.rawValue
  public static let increaseContrast = SwiftTUIEnvironmentVariable.increaseContrast.rawValue
  public static let json = SwiftTUIEnvironmentVariable.json.rawValue
  public static let kittyKeyboard = SwiftTUIEnvironmentVariable.kittyKeyboard.rawValue
  public static let open = SwiftTUIEnvironmentVariable.open.rawValue
  public static let port = SwiftTUIEnvironmentVariable.port.rawValue
  public static let reader = SwiftTUIEnvironmentVariable.reader.rawValue
  public static let reduceMotion = SwiftTUIEnvironmentVariable.reduceMotion.rawValue
  public static let reduceTransparency = SwiftTUIEnvironmentVariable.reduceTransparency.rawValue
  public static let stableOutput = SwiftTUIEnvironmentVariable.stableOutput.rawValue
  public static let web = SwiftTUIEnvironmentVariable.web.rawValue
  public static let webScene = SwiftTUIEnvironmentVariable.webScene.rawValue
}

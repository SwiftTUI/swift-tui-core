public import SwiftTUIRuntime

public struct WebHostConfig: Equatable, Sendable {
  package static let defaultPortRange = 9123...9132

  public var bind: String
  private var requestedPort: Int?
  /// The first port to try. Assigning a value requests that exact port.
  public var port: Int {
    get { requestedPort ?? Self.defaultPortRange.lowerBound }
    set { requestedPort = newValue }
  }
  public var openBrowser: Bool
  public var sceneID: WindowIdentifier?
  /// App-owned browser assets; `nil` uses the bundled Canvas-only page.
  public var browserAssetsPath: String?

  /// Without an explicit port, try the loopback range 9123 through 9132.
  public init(
    bind: String = "127.0.0.1",
    openBrowser: Bool = false,
    sceneID: WindowIdentifier? = nil,
    browserAssetsPath: String? = nil
  ) {
    self.bind = bind
    self.openBrowser = openBrowser
    self.sceneID = sceneID
    self.browserAssetsPath = browserAssetsPath
  }

  /// Bind only the requested port. Zero lets the system choose a free port.
  public init(
    bind: String = "127.0.0.1",
    port: Int,
    openBrowser: Bool = false,
    sceneID: WindowIdentifier? = nil,
    browserAssetsPath: String? = nil
  ) {
    self.init(
      bind: bind, openBrowser: openBrowser, sceneID: sceneID,
      browserAssetsPath: browserAssetsPath)
    requestedPort = port
  }

  public init(_ webConfig: RuntimeConfiguration.WebConfig) {
    self.init(
      bind: webConfig.bind,
      port: webConfig.port,
      openBrowser: webConfig.openBrowser,
      sceneID: webConfig.sceneID
    )
  }

  package var candidatePorts: [Int] {
    requestedPort.map { [$0] } ?? Array(Self.defaultPortRange)
  }
}

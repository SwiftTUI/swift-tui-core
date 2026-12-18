import Synchronization

/// The web adapter registers a factory. Only the terminal session starts and stops it.
@_spi(Launch) public enum CompanionRegistration {
  package typealias Factory =
    @MainActor @Sendable ([SharedSceneEndpoint], RuntimeConfiguration) async throws ->
    SharedSceneCompanionSession
  private static let storage = Mutex<Factory?>(nil)
  package static func install(_ factory: @escaping Factory) {
    storage.withLock { $0 = factory }
  }
  package static var runner: Factory? { storage.withLock { $0 } }
  public static var isInstalled: Bool { storage.withLock { $0 != nil } }
  @_spi(Testing) public static func resetForTesting() { storage.withLock { $0 = nil } }
}

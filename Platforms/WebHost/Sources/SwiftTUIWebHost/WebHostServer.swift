package import SwiftTUIPrimitives

#if os(Linux)
  package import FoundationEssentials
#else
  package import Foundation
#endif

package struct WebHostSceneDescriptor: Equatable, Sendable {
  package var id: WindowIdentifier
  package var title: String?
  package var isDefault: Bool

  package init(
    id: WindowIdentifier,
    title: String? = nil,
    isDefault: Bool = true
  ) {
    self.id = id
    self.title = title
    self.isDefault = isDefault
  }
}

/// One server has one launch observer. A client disconnect never finishes this stream.
/// The listener can fail on its worker thread before the observer starts waiting.
package actor WebHostServerLifetime {
  private nonisolated let termination = AsyncThrowingStream<Void, any Error>.makeStream()
  private var shutdown: Task<Void, Never>?

  package init() {}

  nonisolated func listenerFailed(_ cause: String) {
    termination.continuation.finish(throwing: WebHostServerError.listenerStopped(cause))
  }

  nonisolated func waitForStop() async throws {
    for try await _ in termination.stream {}
  }

  /// Copies of the session join the same teardown, including a concurrent explicit stop.
  func stop(_ operation: @escaping @Sendable () async -> Void) async {
    if let shutdown { return await shutdown.value }
    let task = Task {
      await operation()
      termination.continuation.finish()
    }
    shutdown = task
    await task.value
  }
}

package struct WebHostServerSession: Sendable {
  package var baseURL: URL
  package var webSocketURL: URL
  package var token: WebHostToken
  package var channel: WebHostSceneChannel
  package var channels: [WindowIdentifier: WebHostSceneChannel]

  private let lifetime: WebHostServerLifetime
  private let stopAdmission: @Sendable () -> Void
  private let stopHandler: @Sendable () async -> Void

  package init(
    baseURL: URL,
    webSocketURL: URL,
    token: WebHostToken,
    channel: WebHostSceneChannel,
    channels: [WindowIdentifier: WebHostSceneChannel],
    lifetime: WebHostServerLifetime = .init(),
    stopAdmission: @escaping @Sendable () -> Void = {},
    stopHandler: @escaping @Sendable () async -> Void
  ) {
    self.baseURL = baseURL
    self.webSocketURL = webSocketURL
    self.token = token
    self.channel = channel
    self.channels = channels
    self.lifetime = lifetime
    self.stopAdmission = stopAdmission
    self.stopHandler = stopHandler
  }

  /// Stop admission, retire each channel's lease and unblock its reader, then
  /// join the socket workers. Explicit stop and launch teardown can race.
  package func stop() async {
    await lifetime.stop {
      stopAdmission()
      for channel in channels.values { await channel.shutdown() }
      await stopHandler()
    }
  }

  package func waitForStop() async throws {
    try await lifetime.waitForStop()
  }

  package func url(
    path: String,
    includeToken: Bool = true
  ) -> URL {
    var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
    components.path = path
    if includeToken {
      components.queryItems = [
        URLQueryItem(name: "token", value: token.rawValue)
      ]
    }
    return components.url!
  }
}

package protocol WebHostServer: Sendable {
  func start(
    configuration: WebHostConfig,
    token: WebHostToken,
    scenes: [WebHostSceneDescriptor]
  ) async throws -> WebHostServerSession
}

package enum WebHostServerError: Error, Equatable, Sendable, CustomStringConvertible {
  case invalidScenes
  case unsupportedPort(Int)
  case unsupportedBindAddress(String)
  case unableToDetermineListeningPort
  case listenerSetupFailed(code: Int32)
  case listenerStopped(String)

  package var description: String {
    switch self {
    case .invalidScenes:
      return "WebHost requires a nonempty set of uniquely identified scenes."
    case .unsupportedPort(let port):
      return "Unsupported WebHost port: \(port)."
    case .unsupportedBindAddress(let address):
      return "Unsupported WebHost bind address: \(address)."
    case .unableToDetermineListeningPort:
      return "Unable to determine WebHost listening port."
    case .listenerStopped(let cause):
      return "The WebHost listener stopped (\(cause))."
    case .listenerSetupFailed(let code):
      return "WebHost listener setup failed (errno \(code))."
    }
  }
}

package enum WebHostSocketMessage: Equatable, Sendable {
  case text(String)
  case data([UInt8])
  case close(code: UInt16, reason: String)

  package static var normalClose: WebHostSocketMessage {
    .close(code: 1000, reason: "")
  }
}

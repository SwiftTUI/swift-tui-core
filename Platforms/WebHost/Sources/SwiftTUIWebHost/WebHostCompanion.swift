@_spi(Launch) import SwiftTUIRuntime

#if os(Linux)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Attaches transport to existing scene owners; never constructs app state.
@_spi(Launch) public enum WebHostCompanion {
  /// Registers the loopback transport without starting a listener.
  public static func install() {
    CompanionRegistration.install { endpoints, configuration in
      try await start(endpoints: endpoints, configuration: configuration)
    }
  }

  @MainActor
  package static func start(
    endpoints: [SharedSceneEndpoint], configuration: RuntimeConfiguration,
    server: any WebHostServer = WebHostLoopbackServer(), token: WebHostToken = WebHostToken()
  ) async throws -> SharedSceneCompanionSession {
    let session = try await server.start(
      configuration: WebHostConfig(
        bind: "127.0.0.1", port: configuration.companionPort,
        browserAssetsPath: configuration.browserAssetsPath),
      token: token,
      scenes: endpoints.enumerated().map { index, endpoint in
        .init(
          id: endpoint.descriptor.id, title: endpoint.descriptor.title,
          isDefault: index == 0)
      })
    // Validate all channels before installing any side of a connection.
    let channels = endpoints.compactMap { session.channels[$0.descriptor.id] }
    guard channels.count == endpoints.count else {
      await session.stop()
      throw WebHostServerError.invalidScenes
    }
    let connections = zip(endpoints, channels).map { endpoint, channel in
      let transport = WebSocketHostWireTransport(
        surfaceSize: endpoint.host.surfaceSize, sink: channel,
        announcesDebugBuild: RunLog.isDebugBuild)
      endpoint.host.attachBrowser(transport, isConnected: { transport.isConnected })
      let input = WebSocketInputReader(
        channel: channel, transport: transport, signalReader: endpoint.browserSignals,
        sharedViewportRequired: true)
      endpoint.input.attachBrowser(input)
      endpoint.resources.runtimeIssueSink = endpoint.resources.runtimeIssueSink.combined(
        with: RuntimeIssueSink { issue in
          // recovery-ok: the run log has the issue, and the transport reports
          // a connection that takes no more records.
          if transport.isConnected { try? transport.notifyRuntimeIssue(issue) }
        })
      return (input, transport)
    }
    return SharedSceneCompanionSession(
      url: session.url(path: "/").absoluteString,
      waitForStop: { try await session.waitForStop() },
      stop: {
        await session.stop()
        for (input, transport) in connections {
          await input.join()
          await transport.join()
        }
      })
  }
}

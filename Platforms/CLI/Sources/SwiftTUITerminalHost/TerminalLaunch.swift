@_spi(Launch) public import SwiftTUIRuntime

#if os(Linux)
  import FoundationEssentials
#else
  import Foundation
#endif

// The attach subsystem (PTY + Unix sockets) is POSIX-only; its dependency
// edge is platform-conditional, and these gates mirror that allowlist as a
// platform test rather than `canImport`: the whole-file-guarded attach
// module still builds (empty) on excluded platforms, so a stale module in
// the shared build directory makes `canImport` answer by build history.
#if os(macOS) || os(iOS) || os(Linux)
  @_exported import SwiftTUICLIAttach
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(ucrt)
  import CRT
#endif

/// Resolve the compatibility registration once, before the launch acquires any resources.
@MainActor
struct TerminalLaunchServices {
  let terminalAttachments: Bool
  let companion: CompanionRegistration.Factory?
  var makeTerminal: @MainActor (NativeScene, Bool) throws -> TerminalSceneSupervisor = {
    try TerminalSceneSupervisor(scene: $0, terminalAttachments: $1)
  }

  static var installed: Self {
    #if os(macOS) || os(iOS) || os(Linux)
      Self(terminalAttachments: true, companion: CompanionRegistration.runner)
    #else
      Self(terminalAttachments: false, companion: CompanionRegistration.runner)
    #endif
  }
}

/// Executes a parsed terminal request. Only a run creates a native scene host.
@_spi(Launch) public enum TerminalLaunch {
  public static func outputWidth() -> Int? {
    // recovery-ok: redirected output has no terminal width.
    try? PlatformTerminalController.make().windowSize(of: STDOUT_FILENO).width
  }

  @MainActor
  public static func launch<A: App>(
    _ app: A,
    configuration: RuntimeConfiguration,
    verb: RunnerVerb
  ) async throws {
    if configuration.printCompanionURL && !configuration.inspectKeyboard {
      try printCompanionURLs(appName: appNameFromType(A.self))
      return
    }
    let sessionName = String(reflecting: A.self)
    let appName = appNameFromType(A.self)

    switch verb {
    case .run(let instanceName):
      if configuration.inspectKeyboard && !interactiveTerminal {
        throw TerminalRunnerError.keyboardInspectorRequiresTTY
      }
      let configuration = TerminalKeyboardInspector.localConfiguration(configuration)
      guard configuration.web == nil else { throw TerminalRunnerError.webHostNotLinked }
      let selections =
        configuration.inspectKeyboard
        ? collectWindowSceneSelections(from: TerminalKeyboardInspector.scene)
        : collectWindowSceneSelections(from: app.body)

      // Runs after the teardown, when the terminal shows the shell again.
      defer {
        BodyChangeOutput.flushSuppressed()
        RunLog.current.finishRun()
      }
      try await launchApp(
        selections: selections,
        sessionName: sessionName,
        appName: appName,
        instanceName: instanceName,
        configuration: configuration,
        services: .installed
      )
    case .listInstances:
      listInstances(appName: appName)
    case .listScenes(let selector):
      try listScenes(appName: appName, selector: selector)
    case .attach(let sceneID, let selector):
      try await attach(appName: appName, sceneID: sceneID, selector: selector)
    }
  }

  @MainActor
  static func launchApp(
    selections: [SelectedWindowScene],
    sessionName: String,
    appName: String,
    instanceName: String?,
    configuration: RuntimeConfiguration,
    services: TerminalLaunchServices
  ) async throws {
    try await NativeSceneHost.run(
      selections: selections, configuration: configuration, lifetime: .primaryTerminal
    ) { launch in
      if configuration.output == .tui {
        for scene in launch.scenes {
          try scene.selection.placement.validate(
            window: scene.selection.identifier, primary: scene.isFirst,
            reader: configuration.terminalReader)
        }
      }
      let startsCompanion = shouldStartCompanion(
        configuration: configuration, isInteractive: interactiveTerminal,
        installed: services.companion != nil)
      if startsCompanion && services.companion == nil {
        throw TerminalRunnerError.webHostNotLinked
      }
      let hasReader = configuration.output == .tui && !configuration.inspectKeyboard
      if !services.terminalAttachments && !hasReader && launch.scenes.count > 1 {
        throw TerminalSceneSupervisorError.secondaryScenesRequireAttachSubsystem
      }
      #if !(os(macOS) || os(iOS) || os(Linux))
        guard !services.terminalAttachments else { throw SceneAttachUnavailableError() }
      #endif

      var terminals: [TerminalSceneSupervisor] = []
      for scene in launch.scenes {
        try Task.checkCancellation()
        let terminal = try services.makeTerminal(scene, services.terminalAttachments)
        launch.onStop { terminal.stop() }
        launch.onClose { await terminal.close() }
        terminals.append(terminal)
      }

      let endpoints = terminals.compactMap(\.endpoint)
      if hasReader {
        let hub = TerminalReaderSceneHub(endpoints: endpoints)
        endpoints.first?.input.connectTerminalReader(to: hub)
        launch.onStop { hub.reset() }
      }

      var companionURL: String?
      if startsCompanion, let start = services.companion {
        try Task.checkCancellation()
        let companion: SharedSceneCompanionSession
        do {
          companion = try await start(endpoints, configuration)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          throw CompanionLaunchError(underlying: String(describing: error))
        }
        launch.onStop { await companion.stop() }
        if let wait = companion.waitForStop {
          launch.addService { try await wait() }
        }
        companionURL = companion.url
      }

      try Task.checkCancellation()
      #if os(Windows)
        if let companionURL {
          do {
            let discovery = try WindowsCompanionRegistration(app: appName, url: companionURL)
            launch.onStop { discovery.remove() }
          } catch {
            throw CompanionLaunchError(underlying: String(describing: error))
          }
        }
      #endif

      #if os(macOS) || os(iOS) || os(Linux)
        let identifier = instanceName ?? String(getpid())
        let registry: SceneInfoRegistry?
        let server: SceneDiscoveryServer?
        if services.terminalAttachments {
          // Legacy POSIX clients publish instance discovery even with --companion off.
          let scenes = SceneInfoRegistry(
            entries: terminals.map { terminal in
              .init(
                id: terminal.scene.selection.identifier,
                title: terminal.scene.selection.title,
                ptyPath: terminal.attachPtyPath, isPrimary: terminal.scene.isFirst)
            })
          registry = scenes
          server = SceneDiscoveryServer(
            appName: appName, identifier: identifier, sceneProvider: { scenes.scenes() },
            companionURL: companionURL, attachHandler: { scenes.attachResponse(for: $0) })
        } else {
          registry = nil
          server = companionURL.map {
            SceneDiscoveryServer(appName: appName, identifier: identifier, companionURL: $0)
          }
        }
        if let server {
          let listener = try server.listen()
          launch.onStop { listener.withdraw() }
          launch.onClose { listener.close() }
          launch.addService { try await listener.run() }
        }
      #endif

      for terminal in terminals {
        launch.addScene(terminal.scene) {
          #if os(macOS) || os(iOS) || os(Linux)
            let id = terminal.scene.selection.identifier
            return try await terminal.run(sessionName: sessionName) { attached in
              if attached {
                registry?.markAttached(sceneID: id)
              } else {
                registry?.markDetached(sceneID: id)
              }
            }.exitReason
          #else
            return try await terminal.run(sessionName: sessionName).exitReason
          #endif
        }
      }
    }
  }

  public static func shouldStartCompanion(configuration: RuntimeConfiguration, isInteractive: Bool)
    -> Bool
  {
    shouldStartCompanion(
      configuration: configuration, isInteractive: isInteractive,
      installed: CompanionRegistration.isInstalled)
  }

  private static func shouldStartCompanion(
    configuration: RuntimeConfiguration, isInteractive: Bool, installed: Bool
  ) -> Bool {
    guard !configuration.inspectKeyboard, configuration.web == nil, configuration.output == .tui
    else { return false }
    switch configuration.companion {
    case .off: return false
    case .on: return true
    case .auto: return isInteractive && installed
    }
  }

  private static var interactiveTerminal: Bool {
    #if os(Windows)
      _isatty(STDIN_FILENO) != 0 && _isatty(STDOUT_FILENO) != 0
    #else
      isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
    #endif
  }

  #if os(macOS) || os(iOS) || os(Linux)
    private static func printCompanionURLs(appName: String) throws {
      let instances = SocketClient.discoverInstances(appName: appName)
      guard !instances.isEmpty else { throw SocketClientError.noRunningInstances }
      for instance in instances {
        switch try discoveryRequest(.companion, socketPath: instance.socketPath) {
        case .companionURL(let url): print("Instance \(instance.identifier): \(url)")
        case .error(let message): print("Instance \(instance.identifier): ERR \(message)")
        default: throw SocketClientError.unexpectedResponse("Expected companion URL")
        }
      }
    }

    private static func listInstances(appName: String) {
      let instances = SocketClient.discoverInstances(appName: appName)
      if instances.isEmpty {
        print("No running instances found.")
        return
      }

      for instance in instances {
        if let name = instance.name {
          print("  \(name)  (PID \(instance.pid.map(String.init) ?? "?"))")
        } else {
          print("  PID \(instance.identifier)")
        }
      }
    }

    /// Selects a specific instance by selector strategy.
    ///
    /// Lives on the portable side (moved out of `SocketClient`) because the
    /// selector vocabulary is CLI-parsing state this module owns; the attach
    /// module only discovers instances. Internal (not private) so the
    /// selection strategy stays testable.
    static func selectInstance(
      appName: String,
      selector: InstanceSelector
    ) throws(SocketClientError) -> InstanceInfo {
      let instances = SocketClient.discoverInstances(appName: appName)
      guard !instances.isEmpty else { throw .noRunningInstances }

      switch selector {
      case .mostRecent:
        guard let instance = instances.last else { throw .noRunningInstances }
        return instance
      case .pid(let pid):
        let pidString = String(pid)
        guard let instance = instances.first(where: { $0.identifier == pidString }) else {
          throw .instanceNotFound("pid:\(pid)")
        }
        return instance
      case .name(let name):
        guard let instance = instances.first(where: { $0.identifier == name || $0.name == name })
        else {
          throw .instanceNotFound(name)
        }
        return instance
      }
    }

    private static func listScenes(
      appName: String,
      selector: InstanceSelector
    ) throws {
      let instance = try selectInstance(
        appName: appName,
        selector: selector
      )

      let response = try discoveryRequest(.list, socketPath: instance.socketPath)
      if case .error(let message) = response {
        print("ERR \(message)")
        return
      }
      guard case .sceneList(let scenes) = response else {
        throw SocketClientError.unexpectedResponse("Expected scene list")
      }

      for scene in scenes {
        let status = scene.isAttached ? "(attached)" : "(no client)"
        let title = scene.title.map { " — \($0)" } ?? ""
        print("  \(scene.id)\(title)  \(status)")
      }
    }

    private static func attach(
      appName: String,
      sceneID: String,
      selector: InstanceSelector
    ) async throws {
      let instance = try selectInstance(
        appName: appName,
        selector: selector
      )

      let response = try discoveryRequest(
        .attach(sceneID: WindowIdentifier(sceneID)), socketPath: instance.socketPath)
      if case .error(let message) = response {
        print("ERR \(message)")
        return
      }
      guard case .attachOK(let ptyPath) = response else {
        throw SocketClientError.unexpectedResponse("Expected PTY path")
      }
      try await AttachProxy.run(slavePath: ptyPath)
    }
  #else
    @MainActor
    private static func printCompanionURLs(appName: String) throws {
      #if os(Windows)
        let urls = try WindowsCompanionRegistration.urls(app: appName)
        guard !urls.isEmpty else { throw WindowsCompanionNotRunningError() }
        for url in urls { print(url) }
      #else
        throw SceneAttachUnavailableError()
      #endif
    }

    private static func listInstances(appName: String) {
      print(SceneAttachUnavailableError().description)
    }

    private static func listScenes(
      appName: String,
      selector: InstanceSelector
    ) throws {
      throw SceneAttachUnavailableError()
    }

    private static func attach(
      appName: String,
      sceneID: String,
      selector: InstanceSelector
    ) async throws {
      throw SceneAttachUnavailableError()
    }
  #endif

  // MARK: - Helpers

  private static func appNameFromType<A>(_ type: A.Type) -> String {
    let fullName = String(reflecting: type)
    if let lastDot = fullName.lastIndex(of: ".") {
      return String(fullName[fullName.index(after: lastDot)...])
    }
    return fullName
  }

  #if os(macOS) || os(iOS) || os(Linux)
    private static func discoveryRequest(_ request: SocketRequest, socketPath: String) throws
      -> SocketResponse
    {
      let reply = try SocketClient.sendRequest(socketPath: socketPath, request: request.encode())
      return try SocketResponse.parse(reply, for: request) {
        try JSONDecoder().decode([SceneInfo].self, from: Data($0.utf8))
      }
    }
  #endif
}

// periphery:ignore - used only on platforms without the attach module
/// Thrown (or printed, for the non-throwing verb) when an attach-bearing verb
/// runs on a platform without the POSIX-only `SwiftTUICLIAttach` module.
private struct SceneAttachUnavailableError: Error, CustomStringConvertible {
  var description: String {
    "Scene attach is not supported on this platform: instance discovery and "
      + "attachment need the POSIX-only attach subsystem (PTY + Unix sockets)."
  }
}

public enum TerminalRunnerError: Error, Equatable, Sendable, CustomStringConvertible {
  case webHostNotLinked
  /// The local keyboard inspector has no safe interactive input or output terminal.
  case keyboardInspectorRequiresTTY

  public var description: String {
    switch self {
    case .keyboardInspectorRequiresTTY:
      return "--inspect-keyboard requires interactive terminal input and output."
    case .webHostNotLinked:
      return "--web requires the web host, but this executable did not install it. "
        + "Link the SwiftTUI" + "WebHostCLI product and call "
        + "SwiftTUILauncher.installWebHost() before SwiftTUILauncher.run(...), or remove --web."
    }
  }
}

private struct CompanionLaunchError: Error, CustomStringConvertible {
  var underlying: String
  var description: String {
    "Unable to start the loopback browser accessibility companion: \(underlying) "
      + "Retry with --companion-port 0, or explicitly choose --companion off for terminal-only operation."
  }
}

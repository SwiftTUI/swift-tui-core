@_spi(Launch) import SwiftTUIRuntime

#if os(Linux)
  import FoundationEssentials
#else
  import Foundation
#endif

#if os(macOS) || os(iOS) || os(Linux)
  import SwiftTUICLIAttach
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif
#endif

/// Adapts a native scene to a primary terminal, a secondary PTY or a detached surface.
/// The reader, browser and attached terminals all reach the same running scene.
@MainActor
final class TerminalSceneSupervisor {
  typealias SessionRunner =
    @MainActor (TerminalSceneSupervisor, String) async throws -> RunLoopResult<SceneSessionState>

  let scene: NativeScene
  let endpoint: SharedSceneEndpoint?
  private let resources: SceneSessionResources
  private let sessionRunner: SessionRunner
  #if os(macOS) || os(iOS) || os(Linux)
    private let deviceInput: InputReader?
    private let deviceSignals: SignalReader?
    private let ptyPair: ScenePty?
    var attachPtyPath: String? { ptyPair?.slavePath }
  #endif
  #if os(macOS)
    private let nativePreferenceObserver: NativeAccessibilityPreferenceObserver?
  #endif

  init(
    scene: NativeScene,
    terminalAttachments: Bool,
    resources suppliedResources: SceneSessionResources? = nil,
    sessionRunner: SessionRunner? = nil
  ) throws {
    self.scene = scene
    let configuration = scene.configuration
    let device: SceneSessionResources
    #if os(macOS) || os(iOS) || os(Linux)
      var pty: ScenePty?
    #endif
    if let suppliedResources {
      device = suppliedResources
    } else if scene.isFirst {
      device = PrimaryTerminal.makeResources(
        configuration: configuration, selection: scene.selection)
    } else if terminalAttachments {
      #if os(macOS) || os(iOS) || os(Linux)
        let pair = try ScenePty()
        pty = pair
        device = Self.terminalResources(pty: pair, configuration: configuration)
      #else
        throw TerminalSceneSupervisorError.secondaryScenesRequireAttachSubsystem
      #endif
    } else {
      device = SceneSessionResources(
        host: DetachedTerminalHost(), terminalInputReader: DetachedTerminalInput(),
        runtimeConfiguration: configuration)
    }
    #if os(macOS) || os(iOS) || os(Linux)
      ptyPair = pty
      deviceInput = device.terminalInputReader as? InputReader
      deviceSignals = device.signalReader as? SignalReader
    #endif
    #if os(macOS)
      nativePreferenceObserver = NativeAccessibilityPreferenceObserver(resources: device)
    #endif

    let hasReader = configuration.output == .tui && !configuration.inspectKeyboard
    // JSON and keyboard inspection retain the direct primary input path. A secondary
    // always has an endpoint, so losing its input never ends or restarts its session.
    if hasReader || !scene.isFirst {
      let shared = SharedSceneEndpoint(
        descriptor: scene.selection.descriptor,
        resources: hasReader ? device.withTerminalReader() : device, isPrimary: scene.isFirst)
      endpoint = shared
      resources = shared.resources
    } else {
      endpoint = nil
      resources = device
    }
    self.sessionRunner =
      sessionRunner ?? { adapter, name in
        try await adapter.scene.run(sessionName: name, resources: adapter.resources)
      }
  }

  convenience init(
    selection: SelectedWindowScene,
    isPrimary: Bool,
    resources: SceneSessionResources? = nil,
    sessionRunner: SessionRunner? = nil
  ) throws {
    try self.init(
      scene: NativeScene(
        selection: selection, configuration: resources?.runtimeConfiguration ?? .default,
        isFirst: isPrimary),
      terminalAttachments: true, resources: resources, sessionRunner: sessionRunner)
  }

  func run(
    sessionName: String,
    onAttachmentChanged: @escaping @Sendable (Bool) -> Void = { _ in }
  ) async throws -> RunLoopResult<SceneSessionState> {
    if scene.isFirst {
      return try await PrimaryTerminal.run(signalReader: resources.signalReader) {
        try await self.sessionRunner(self, sessionName)
      }
    }

    #if os(macOS) || os(iOS) || os(Linux)
      if let endpoint, let ptyPair {
        endpoint.terminalEnded = { onAttachmentChanged(false) }
        defer { endpoint.terminalEnded = nil }

        // A JSON secondary has no reader or browser to receive its first frame.
        // Wait for its first client only, then retain the same graph across reconnects.
        if scene.configuration.output == .json {
          while !(await ptyPair.hasAttachedClient()) {
            try await Task.sleep(for: .milliseconds(100))
          }
          try endpoint.setTerminalAttached(true)
          onAttachmentChanged(true)
        }

        // Scope exit cancels and joins this child before the launch closes the PTY.
        async let _: Void = monitor(ptyPair, endpoint: endpoint, changed: onAttachmentChanged)
        return try await sessionRunner(self, sessionName)
      }
    #endif
    return try await sessionRunner(self, sessionName)
  }

  func stop() {
    endpoint?.stop()
  }

  func close() async {
    await endpoint?.join()
    #if os(macOS) || os(iOS) || os(Linux)
      await deviceSignals?.retireSignalSources()
      await deviceInput?.waitForReadSourcesToDrain()
      await ptyPair?.close()
    #endif
  }

  #if os(macOS) || os(iOS) || os(Linux)
    private static func terminalResources(
      pty: ScenePty, configuration: RuntimeConfiguration
    ) -> SceneSessionResources {
      let profile = TerminalCapabilityProfile.detect(
        environment: ProcessInfo.processInfo.environment, isTTY: isatty(pty.masterFD) != 0
      ).applying(configuration)
      let terminal = POSIXTerminalHost(
        inputFileDescriptor: pty.masterFD, outputFileDescriptor: pty.masterFD,
        detectedCapabilityProfile: profile)
      let reader = InputReader(fileDescriptor: pty.masterFD)
      terminal.inputSuspensionGate = reader
      return SceneSessionResources(
        host: terminal, terminalInputReader: reader, runtimeConfiguration: configuration)
    }

    private func monitor(
      _ pty: ScenePty, endpoint: SharedSceneEndpoint, changed: @Sendable (Bool) -> Void
    ) async {
      while !Task.isCancelled {
        let attached = await pty.hasAttachedClient()
        guard !Task.isCancelled else { return }
        if attached != endpoint.host.terminalIsAttached {
          do { try endpoint.setTerminalAttached(attached) } catch {
            // recovery-reported: terminal.outputFailed
            if let issue = RuntimeIssue.terminalOutputFailed(error, during: .attach) {
              RuntimeIssueMailbox.record(issue)
            }
            endpoint.detachTerminal()
          }
          changed(endpoint.host.terminalIsAttached)
        }
        // recovery-ok: cancellation ends the monitor on the next iteration.
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
  #endif
}

enum TerminalSceneSupervisorError: Error, Equatable, Sendable, CustomStringConvertible {
  case secondaryScenesRequireAttachSubsystem

  var description: String {
    "Secondary scenes need an available reader, browser or terminal attachment."
  }
}

private final class DetachedTerminalHost: HostMetricsProvider {
  let surfaceSize = CellSize(width: 80, height: 24)
  let supportsUserExit = false
}

private final class DetachedTerminalInput: TerminalInputReading {
  func inputEvents() -> AsyncStream<InputEvent> { AsyncStream { $0.finish() } }
}

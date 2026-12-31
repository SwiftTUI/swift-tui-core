import SwiftTUIViews

/// Attachment point for frames and input, never a second graph owner.
@MainActor
package final class SharedSceneEndpoint {
  package let descriptor: SceneDescriptor
  package let host: SharedSceneHost
  package let input: SharedSceneInputReader
  package let browserSignals: InProcessSignalReader
  private let signals: SharedSceneSignalReader
  package let resources: SceneSessionResources
  package var terminalEnded: (@MainActor () -> Void)?

  package init(descriptor: SceneDescriptor, resources: SceneSessionResources, isPrimary: Bool) {
    self.descriptor = descriptor
    host = SharedSceneHost(
      terminal: resources.host, terminalIsAttached: isPrimary,
      toleratesTerminalDetach: !isPrimary)
    input = SharedSceneInputReader(
      terminal: resources.terminalInputReader, attached: isPrimary, endsSession: isPrimary)
    browserSignals = InProcessSignalReader()
    signals = SharedSceneSignalReader(terminal: resources.signalReader, browser: browserSignals)
    #if !canImport(WASILibc)
      if let region = host.bottomRegionForInput {
        signals.onTerminalResize = { [resizes = region.resizes] in resizes.advance() }
        (host.terminal as? TerminalReaderHost)?.modeChanged = { [browserSignals] in
          browserSignals.send(.windowChange)
        }
      }
    #endif
    self.resources = SceneSessionResources(
      host: host, terminalInputReader: input,
      signalReader: signals,
      scheduler: resources.scheduler, sceneHostKind: resources.sceneHostKind,
      environmentValues: resources.environmentValues, frameSink: resources.frameSink,
      progressProbe: resources.progressProbe, runtimeConfiguration: resources.runtimeConfiguration,
      renderMode: resources.renderMode
    )
    self.resources.runtimeIssueSink = resources.runtimeIssueSink
    // A failed write can precede EOF. Retire the same input lease in either
    // case so a queued action cannot reach the next terminal connection.
    input.terminalEnded = { [weak self] in self?.connectionEnded() }
    host.terminalOutputFailed = { [weak self] in self?.connectionEnded() }
  }

  private func connectionEnded() {
    detachTerminal()
    terminalEnded?()
  }

  package func setTerminalAttached(_ attached: Bool) throws {
    try host.setTerminalAttached(attached)
    followTerminal(attached)
  }

  package func detachTerminal() {
    host.detachTerminal()
    followTerminal(false)
  }

  private func followTerminal(_ attached: Bool) {
    input.updateInputCapabilities(host.resolvedInputCapabilities)
    input.setTerminalAttached(attached)
    browserSignals.send(.windowChange)
  }

  package func join() async {
    await input.join()
    await signals.join()
  }

  package func stop() {
    input.finish()
    signals.stop()
    browserSignals.finish()
  }
}

@MainActor
private final class SharedSceneSignalReader: @preconcurrency SignalSourceArming {
  private let terminal: (any SignalReading)?
  private let browser: InProcessSignalReader
  var onTerminalResize: (@Sendable () -> Void)?
  private var forwarders: [Task<Void, Never>] = []
  private var finish: (() -> Void)?
  private var stopped = false

  init(terminal: (any SignalReading)?, browser: InProcessSignalReader) {
    self.terminal = terminal
    self.browser = browser
  }

  @MainActor func armSignalSources() async {
    if let source = terminal as? any SignalSourceArming { await source.armSignalSources() }
  }

  func events() -> AsyncStream<String> { stream { $0.name } }
  func runtimeSignals() -> AsyncStream<RuntimeSignal> { stream { $0 } }

  private func stream<Element: Sendable>(
    _ transform: @escaping @Sendable (RuntimeSignal) -> Element
  ) -> AsyncStream<Element> {
    // Each endpoint has one event pump. Never reopen sources after launch teardown.
    guard !stopped, finish == nil else { return AsyncStream { $0.finish() } }
    let sources = [terminal?.runtimeSignals(), browser.runtimeSignals()]
    let (stream, continuation) = AsyncStream<Element>.makeStream()
    let tasks = sources.enumerated().compactMap { index, source -> Task<Void, Never>? in
      guard let source else { return nil }
      let resize = index == 0 ? onTerminalResize : nil
      // Terminal rendering can hold MainActor between acquisitions. Forward
      // already-delivered signals independently so the pump can service them.
      return Task.detached {
        for await signal in source {
          guard !Task.isCancelled else { break }
          if signal == .windowChange { resize?() }
          continuation.yield(transform(signal))
        }
      }
    }
    continuation.onTermination = { _ in for task in tasks { task.cancel() } }
    forwarders = tasks
    finish = { continuation.finish() }
    return stream
  }

  func stop() {
    stopped = true
    finish?()
    finish = nil
  }

  func join() async {
    for task in forwarders { await task.value }
    forwarders.removeAll()
  }
}

/// The companion owns its listener; the terminal continues to own all graphs.
package struct SharedSceneCompanionSession: Sendable {
  package let url: String
  package let waitForStop: (@Sendable () async throws -> Void)?
  package let stop: @Sendable () async -> Void

  package init(
    url: String, waitForStop: (@Sendable () async throws -> Void)? = nil,
    stop: @escaping @Sendable () async -> Void
  ) {
    self.waitForStop = waitForStop
    self.url = url
    self.stop = stop
  }
}

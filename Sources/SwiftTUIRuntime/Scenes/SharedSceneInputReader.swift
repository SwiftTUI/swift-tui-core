/// Combines input at the scene owner. Browser departure never finishes the
/// scene; secondary terminal readers can restart without restarting its graph.
@MainActor
package final class SharedSceneInputReader: @preconcurrency ScopedInputReading,
  @preconcurrency TerminalInputCapabilityConfiguring, TerminalInputHandoffSuspending
{
  private let terminal: any TerminalInputReading
  private nonisolated let handoff: (any TerminalInputHandoffSuspending)?
  private let terminalEndsSession: Bool
  private let stream: AsyncStream<RuntimeEvent>
  private let continuation: AsyncStream<RuntimeEvent>.Continuation
  private var terminalTask: Task<Void, Never>?
  private var retiringTerminal: Task<Void, Never>?
  private var browserTask: Task<Void, Never>?
  private var terminalLease: InputConnectionLease?
  private var terminalGeneration: UInt64?
  private var terminalWanted: Bool
  private var started = false
  private var finished = false
  private var browser: (any ScopedInputReading)?
  package var terminalEnded: (@MainActor () -> Void)?

  package init(terminal: any TerminalInputReading, attached: Bool, endsSession: Bool) {
    self.terminal = terminal
    self.handoff = terminal as? any TerminalInputHandoffSuspending
    terminalEndsSession = endsSession
    terminalWanted = attached
    (stream, continuation) = AsyncStream.makeStream()
  }

  package func attachBrowser(_ reader: any ScopedInputReading) {
    precondition(browser == nil, "One browser ingress owns the scene connection channel")
    browser = reader
    if started { startBrowserInput() }
  }

  /// A reader on the primary terminal can operate a dormant scene's existing graph.
  package func sendReaderEvent(_ event: InputEvent) {
    guard !finished else { return }
    continuation.yield(.input(event, origin: .terminal))
  }

  package func connectTerminalReader(to hub: TerminalReaderSceneHub) {
    (terminal as? TerminalReaderInput)?.sceneHub = hub
  }

  package func scopedInputEvents() -> AsyncStream<RuntimeEvent> {
    if !started {
      started = true
      if terminalWanted { startTerminalInput() }
      startBrowserInput()
      continuation.onTermination = { [weak self] _ in
        Task { @MainActor in self?.finish() }
      }
    }
    return stream
  }

  package func inputEvents() -> AsyncStream<InputEvent> {
    let events = scopedInputEvents()
    return AsyncStream { continuation in
      let task = Task { @MainActor in
        for await event in events {
          if let input = event.input { continuation.yield(input) }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  package func setTerminalAttached(_ attached: Bool) {
    terminalWanted = attached
    if attached {
      if started { startTerminalInput() }
    } else {
      terminalLease?.retire()
      terminalLease = nil
      if let terminalTask {
        terminalTask.cancel()
        retiringTerminal = terminalTask
        self.terminalTask = nil
      }
    }
  }

  private func startTerminalInput() {
    guard !finished, terminalTask == nil else { return }
    let previous = retiringTerminal
    retiringTerminal = nil
    let lease = InputConnectionLease()
    terminalLease = lease
    terminalTask = Task { @MainActor [weak self, terminal] in
      // Do not start another read on the same descriptor during detachment.
      await previous?.value
      guard !Task.isCancelled else { return }
      for await event in terminal.inputEvents() {
        guard !Task.isCancelled, let self else { return }
        var input = RuntimeEvent.input(event, origin: .terminal, lease: lease)
        if case .drop = event { input.terminalDropGeneration = terminalGeneration }
        continuation.yield(input)
      }
      guard !Task.isCancelled, let self, terminalLease === lease else { return }
      terminalTask = nil
      if terminalEndsSession {
        // Retain the final input burst before EOF, just as the ordinary reader does.
        finish(retireTerminalInput: false)
      } else {
        lease.retire()
        terminalWanted = false
        terminalEnded?()
      }
    }
  }

  private func startBrowserInput() {
    guard !finished, browserTask == nil, let browser else { return }
    let events = browser.scopedInputEvents()
    browserTask = Task { @MainActor [weak self] in
      for await event in events {
        guard !Task.isCancelled, let self else { return }
        continuation.yield(event)
      }
    }
  }

  package func finish(retireTerminalInput: Bool = true) {
    guard !finished else { return }
    finished = true
    if retireTerminalInput { terminalLease?.retire() }
    terminalTask?.cancel()
    browserTask?.cancel()
    continuation.finish()
  }

  /// The adapter closes its descriptor after the forwarding tasks have returned.
  package func join() async {
    await retiringTerminal?.value
    await terminalTask?.value
    await browserTask?.value
    retiringTerminal = nil
    terminalTask = nil
    browserTask = nil
  }

  package func updateInputCapabilities(_ capabilities: ResolvedTerminalInputCapabilities) {
    terminalGeneration = capabilities.terminalGeneration
    (terminal as? any TerminalInputCapabilityConfiguring)?.updateInputCapabilities(capabilities)
  }

  package nonisolated var hasIncompleteEnvelope: Bool {
    handoff?.hasIncompleteEnvelope ?? false
  }

  package nonisolated func replayProbeInput(_ bytes: [UInt8]) {
    handoff?.replayProbeInput(bytes)
  }

  package nonisolated func replayProbeInput(
    _ bytes: [UInt8], keyboardProtocol: TerminalKeyboardProtocol
  ) {
    handoff?.replayProbeInput(bytes, keyboardProtocol: keyboardProtocol)
  }

  package nonisolated func withInputSuspended<T>(_ body: () throws -> T) rethrows -> T {
    if let handoff { return try handoff.withInputSuspended(body) }
    return try body()
  }

  package func withInputSuspended<T: Sendable>(
    _ body: @MainActor @Sendable () async throws -> T
  ) async rethrows -> T {
    if let handoff { return try await handoff.withInputSuspended(body) }
    return try await body()
  }
}

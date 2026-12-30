import SwiftTUIViews

@_spi(Testing)
public enum HostedSceneSessionError: Error, Equatable, Sendable, CustomStringConvertible {
  case sceneNotFound(WindowIdentifier)

  public var description: String {
    switch self {
    case .sceneNotFound(let identifier):
      return "No scene found for identifier \(identifier.rawValue)."
    }
  }
}

/// Runs a window scene with an in-memory host and injected input for tests.
@_spi(Testing)
@MainActor
public final class HostedSceneSession {
  public let host: NativeRasterHost

  private let sessionName: String
  private var inputReader: InjectedTerminalInputReader
  private var signalReader: InProcessSignalReader
  private let scheduler: any FrameScheduling
  private let sceneStateStore: SceneStateStore<SceneSessionState>
  private let focusTracker: FocusTracker
  private let selection: SelectedWindowScene
  private let runtimeIssueSink: RuntimeIssueSink
  private var runGeneration: UInt64 = 0
  private var runTask: Task<RunLoopExitReason, any Error>?
  private var activeRunGeneration: UInt64?
  private var viewTasks: HostedViewTasks?
  /// Serves input on the host's own call. Only the Android host needs it:
  /// its main executor runs only when the Kotlin render poll drains it, so a
  /// wake left to the run loop would wait for that poll.
  private let synchronousEventPumpDriver: SynchronousEventPumpDriver? = {
    #if os(Android)
      SynchronousEventPumpDriver()
    #else
      nil
    #endif
  }()

  public init<A: App>(
    for app: A,
    sceneID: WindowIdentifier,
    host: NativeRasterHost,
    runtimeIssueSink: RuntimeIssueSink = .runLog
  ) throws {
    let sessionName = "\(String(reflecting: A.self)).\(sceneID.rawValue)"
    let selections = collectWindowSceneSelections(from: app.body)
    guard !selections.isEmpty else { throw AppLaunchError.noScenes }
    try validateWindowSceneIdentifiers(selections.map(\.descriptor))
    guard
      let selection = selections.first(where: {
        $0.identifier == sceneID
      })
    else {
      throw HostedSceneSessionError.sceneNotFound(sceneID)
    }

    self.selection = selection
    self.sessionName = sessionName
    signalReader = InProcessSignalReader()
    self.host = host
    inputReader = InjectedTerminalInputReader()
    scheduler = FrameScheduler()
    sceneStateStore = SceneStateStore(
      initialState: SceneSessionState(),
      invalidationIdentities: [selection.rootIdentity]
    )
    focusTracker = FocusTracker(
      invalidationIdentities: [selection.rootIdentity]
    )
    self.runtimeIssueSink = runtimeIssueSink
  }

  public func start() async throws -> RunLoopExitReason {
    if let runTask, let generation = activeRunGeneration {
      defer { finishRun(generation: generation) }
      return try await runTask.value
    }

    runGeneration &+= 1
    let generation = runGeneration
    activeRunGeneration = generation
    let resources = SceneSessionResources(
      host: host,
      terminalInputReader: inputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: .custom("test-\(selection.identifier.rawValue)")
    )
    resources.runtimeIssueSink = runtimeIssueSink
    resources.synchronousEventPumpDriver = synchronousEventPumpDriver
    viewTasks = HostedViewTasks()
    resources.hostedViewTasks = viewTasks

    let task = Task { @MainActor
      [selection, sessionName, sceneStateStore, focusTracker, resources] in
      let result = try await selection.run(
        sessionName: sessionName,
        resources: resources,
        sceneStateStore: sceneStateStore,
        focusTracker: focusTracker
      )
      return result.exitReason
    }

    runTask = task
    defer { finishRun(generation: generation) }
    return try await task.value
  }

  /// Sends terminal input bytes. To resize or restyle the surface, update
  /// the test host and call ``requestSurfaceRefresh()``.
  public func sendInput(
    _ bytes: [UInt8]
  ) {
    inputReader.send(bytes)
    synchronousEventPumpDriver?.pumpPendingEvents()
  }

  public func send(
    _ event: InputEvent
  ) {
    inputReader.send(event)
    synchronousEventPumpDriver?.pumpPendingEvents()
  }

  public func send(
    _ events: [InputEvent]
  ) {
    inputReader.send(events)
    synchronousEventPumpDriver?.pumpPendingEvents()
  }

  @_spi(Runners) @discardableResult public func flushPendingInputEventsForTesting()
    -> [InputEvent]
  {
    let events = inputReader.flushPendingCoalescedMouseEvents()
    synchronousEventPumpDriver?.pumpPendingEvents()
    return events
  }
  public func requestSurfaceRefresh() {
    signalReader.send(.windowChange)
    synchronousEventPumpDriver?.pumpPendingEvents()
  }

  /// Closes input to request shutdown. Returns immediately, before the run
  /// loop necessarily exits or cancels its remaining view tasks.
  public func stop() {
    _ = beginStop()
  }

  /// Requests shutdown and waits for the current run loop to exit, or returns
  /// nil if there is no active run. Shutdown requests cancellation of mounted
  /// view tasks without synthesizing disappearances. Cleanup can still be
  /// running when this method returns.
  public func stopAndWait() async throws -> RunLoopExitReason? {
    try await stopAndWait(for: nil)
  }

  /// Also waits for this run's `.task` and `.task(id:)` operations to finish,
  /// including cleanup after a prior removal or replacement. With no active
  /// run, waits for the most recent run's cleanup and returns nil. A restart
  /// does not extend an existing wait.
  ///
  /// Call from outside the view tasks being joined. A task that ignores
  /// cancellation can keep this wait pending indefinitely. Use
  /// ``stopAndWait()`` when you only need the run loop to exit.
  public func stopAndWaitForViewTasks() async throws -> RunLoopExitReason? {
    try await stopAndWait(for: viewTasks)
  }

  private func stopAndWait(for tasks: HostedViewTasks?) async throws -> RunLoopExitReason? {
    let generation = activeRunGeneration
    guard let runTask = beginStop() else {
      await tasks?.waitForCompletion()
      return nil
    }
    let result = await runTask.result
    // Every waiter settles the same generation idempotently before returning.
    // A late waiter from an old run cannot retire a newer run's readers.
    finishRun(generation: generation)
    await tasks?.waitForCompletion()
    return try result.get()
  }

  private func beginStop() -> Task<RunLoopExitReason, any Error>? {
    inputReader.finish()
    signalReader.finish()
    guard let runTask else {
      finishRun(generation: nil)
      return nil
    }
    return runTask
  }

  /// Each run owns readers that buffer input sent before start. Once closed,
  /// replace them so the next run can accept input.
  private func finishRun(generation: UInt64?) {
    guard activeRunGeneration == generation else { return }
    activeRunGeneration = nil
    inputReader.finish()
    signalReader.finish()
    signalReader = InProcessSignalReader()
    inputReader = InjectedTerminalInputReader()
    runTask = nil
  }
}

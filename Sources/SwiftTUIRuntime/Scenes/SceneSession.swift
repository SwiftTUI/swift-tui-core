import SwiftTUIViews

@_spi(Launch) public struct SceneSessionState: Equatable, Sendable {
  @_spi(Launch) public init() {}

  // The session carries no equatable model data. Storage changes invalidate
  // their readers directly and never replace the run loop's state value.
  public static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// The host that owns a scene session.
@_spi(Launch) public enum SceneHostKind: Hashable, Sendable {
  case terminal, web, hostWire
  case custom(String)

  public var name: String {
    switch self {
    case .terminal: "terminal"
    case .web: "web"
    case .hostWire: "host-wire"
    case .custom(let name): name
    }
  }
}

@_spi(Launch) public final class SceneSessionResources {
  var hostedViewTasks: HostedViewTasks?
  @_spi(Launch) public let host: any HostMetricsProvider
  @_spi(Launch) public let terminalInputReader: any TerminalInputReading
  @_spi(Launch) public let signalReader: (any SignalReading)?
  @_spi(Launch) public let scheduler: any FrameScheduling
  @_spi(Launch) public let sceneHostKind: SceneHostKind
  @_spi(Launch) public let environmentValues: [String: String]
  @_spi(Launch) public let frameSink: (any FrameDiagnosticSink)?
  @_spi(Launch) public let progressProbe: RunLoopProgressProbe?
  /// Where the runtime issues of the session go. A host with a channel of its
  /// own sets it before the session runs.
  @_spi(Launch) public var runtimeIssueSink: RuntimeIssueSink = .runLog
  @_spi(Launch) public let runtimeConfiguration: RuntimeConfiguration
  @_spi(Launch) public let renderMode: RuntimeRenderMode?
  /// The host's synchronous entry into the session's event pump, used when
  /// `renderMode` is `.sync`. See ``SynchronousEventPumpDriver``.
  package var synchronousEventPumpDriver: SynchronousEventPumpDriver?
  /// Where the session's renderer runs asynchronous frame tails; `nil` keeps
  /// the renderer's current policy (``FrameTailPolicy/default`` for a new one).
  package var frameTailPolicy: FrameTailPolicy?

  @_spi(Launch) public init(
    host: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    progressProbe: RunLoopProgressProbe?,
    runtimeConfiguration: RuntimeConfiguration = .default,
    renderMode: RuntimeRenderMode?
  ) {
    self.host = host
    #if !canImport(WASILibc)
      if let terminal = host as? POSIXTerminalHost {
        if runtimeConfiguration.keyboardReporting != .automatic {
          terminal.keyboardReporting = runtimeConfiguration.keyboardReporting
        }
        if let hint = runtimeConfiguration.keyboardProtocolHint {
          terminal.keyboardProtocolHint = hint
        }
        if terminal.inputSuspensionGate == nil {
          terminal.inputSuspensionGate = terminalInputReader as? any TerminalInputSuspending
        }
      }
    #endif
    self.terminalInputReader = terminalInputReader
    self.signalReader = signalReader
    self.scheduler = scheduler
    self.sceneHostKind = sceneHostKind
    self.environmentValues = environmentValues
    self.frameSink = frameSink
    self.progressProbe = progressProbe
    self.runtimeConfiguration = runtimeConfiguration
    self.renderMode = renderMode
  }

  @_spi(Launch) public convenience init(
    host: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    progressProbe: RunLoopProgressProbe?,
    runtimeConfiguration: RuntimeConfiguration = .default
  ) {
    self.init(
      host: host,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: progressProbe,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: nil
    )
  }

  @_spi(Launch) public convenience init(
    host: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    runtimeConfiguration: RuntimeConfiguration = .default,
    renderMode: RuntimeRenderMode?
  ) {
    self.init(
      host: host,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: nil,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: renderMode
    )
  }

  @_spi(Launch) public convenience init(
    host: any HostMetricsProvider,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    runtimeConfiguration: RuntimeConfiguration = .default
  ) {
    self.init(
      host: host,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: nil,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: nil
    )
  }

  @_spi(Launch) public convenience init(
    host: any TerminalHost,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    progressProbe: RunLoopProgressProbe?,
    runtimeConfiguration: RuntimeConfiguration = .default,
    renderMode: RuntimeRenderMode?
  ) {
    let metricsHost: any HostMetricsProvider = host
    self.init(
      host: metricsHost,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: progressProbe,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: renderMode
    )
  }

  @_spi(Launch) public convenience init(
    host: any TerminalHost,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    progressProbe: RunLoopProgressProbe?,
    runtimeConfiguration: RuntimeConfiguration = .default
  ) {
    let metricsHost: any HostMetricsProvider = host
    self.init(
      host: metricsHost,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: progressProbe,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: nil
    )
  }

  @_spi(Launch) public convenience init(
    host: any TerminalHost,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    runtimeConfiguration: RuntimeConfiguration = .default,
    renderMode: RuntimeRenderMode?
  ) {
    let metricsHost: any HostMetricsProvider = host
    self.init(
      host: metricsHost,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: nil,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: renderMode
    )
  }

  @_spi(Launch) public convenience init(
    host: any TerminalHost,
    terminalInputReader: any TerminalInputReading,
    signalReader: (any SignalReading)? = nil,
    scheduler: any FrameScheduling = FrameScheduler(),
    sceneHostKind: SceneHostKind = .terminal,
    environmentValues: [String: String] = [:],
    frameSink: (any FrameDiagnosticSink)? = nil,
    runtimeConfiguration: RuntimeConfiguration = .default
  ) {
    let metricsHost: any HostMetricsProvider = host
    self.init(
      host: metricsHost,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: frameSink,
      progressProbe: nil,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: nil
    )
  }
}

@_spi(Launch) public enum SceneSession {
  @_spi(Launch) public static func run<Content: View>(
    configuration: WindowSceneConfiguration<Content>,
    sessionName: String,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker,
    resources: SceneSessionResources
  ) async throws -> RunLoopResult<SceneSessionState> {
    try await makeRunLoop(
      configuration: configuration, sessionName: sessionName,
      sceneStateStore: sceneStateStore, focusTracker: focusTracker, resources: resources
    ).run()
  }
}

extension SceneSession {
  /// Builds the scene's run loop without running it, for an owner that keeps
  /// the loop (and with it the view graph) across several runs.
  package static func makeRunLoop<Content: View>(
    configuration: WindowSceneConfiguration<Content>,
    sessionName: String,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker,
    resources: SceneSessionResources,
    liveGraphs: LiveViewGraphRegistry = .init()
  ) throws -> any SceneRunLoopHandle {
    #if DEBUG && (os(macOS) || os(Linux))
      if resources.sceneHostKind == .terminal,
        let spool = FeatureFlags.environmentValue(.hotReloadSpool),
        !spool.isEmpty
      {
        let loader = try HotReloadLoader(
          spoolPath: spool,
          logicalModule: FeatureFlags.environmentValue(.hotReloadModule))
        let session = HotReloadSession(
          content: HotReloadGeneration {
            configuration.makeScopedRootView()
          })
        let host = makeRunLoop(
          configuration: configuration, sessionName: sessionName,
          sceneStateStore: sceneStateStore, focusTracker: focusTracker, resources: resources,
          liveGraphs: liveGraphs
        ) { HotReloadHost(session: session) }
        host.runLoop.installHotReloadSession(session)
        host.runLoop.hotReloadLoader = loader
        return host
      }
    #endif
    return makeRunLoop(
      configuration: configuration, sessionName: sessionName,
      sceneStateStore: sceneStateStore, focusTracker: focusTracker, resources: resources,
      liveGraphs: liveGraphs
    ) { configuration.makeScopedRootView() }
  }

  private static func makeRunLoop<Content: View, Root: View>(
    configuration: WindowSceneConfiguration<Content>,
    sessionName: String,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker,
    resources: SceneSessionResources,
    liveGraphs: LiveViewGraphRegistry = .init(),
    @ViewBuilder content: @escaping () -> Root
  ) -> SceneRunLoopHost<Root> {
    let environmentSnapshot = EnvironmentSnapshot(
      values: resources.environmentValues
    )
    // The environment names the stores by handles in the session's own table.
    // Outside this scope they would go to the calling thread's table, which a
    // session that resumes on another thread cannot reach.
    let environmentValues = LiveViewGraphRegistry.withBound(liveGraphs) {
      var environmentValues = EnvironmentValues()
      if let store = configuration.appStorageStore {
        environmentValues.appStorageStore = store
      }
      // The scene state outlives the run loop, so a restarted scene keeps its
      // `@SceneStorage` values.
      environmentValues.sceneStorageStore = sceneStateStore.attachment(SettingsStore.self) {
        SettingsStore()
      }
      return environmentValues
    }

    let runLoop = RunLoop<SceneSessionState, WindowHostView<Root>>(
      rootIdentity: configuration.rootIdentity,
      host: resources.host,
      terminalInputReader: resources.terminalInputReader,
      signalReader: resources.signalReader,
      scheduler: resources.scheduler,
      sceneStateStore: sceneStateStore,
      focusTracker: focusTracker,
      environment: environmentSnapshot,
      environmentValues: environmentValues,
      runtimeConfiguration: resources.runtimeConfiguration,
      exitKeyBindings: configuration.exitKeyBindings,
      liveGraphs: liveGraphs,
      viewBuilder: ScopedMapper { _ in
        WindowHostView(content: content())
      }
    )
    runLoop.sceneKeyCommandBuilders = configuration.keyCommandBuilders
    DebugBundle.prepareIfNeeded(configuration: resources.runtimeConfiguration)
    let host = SceneRunLoopHost(
      runLoop: runLoop,
      ambientFrameSinks: [
        ProfilingRegistry.shared.frameSink,
        EnvFrameTraceSink.fromEnvironment(debug: resources.runtimeConfiguration.debug),
      ].compactMap { $0 }
    )
    host.applyHooks(from: resources)
    return host
  }
}

/// A scene's run loop, kept by an owner (``TerminalSession``) that runs it
/// several times, on a new host each time, without rebuilding its graph.
package protocol SceneRunLoopHandle: AnyObject {
  /// Set by the owner before the first run; see `RunLoop.sessionDismissal`.
  var sessionDismissal: SessionDismissal? { get set }
  /// Whether the last ``run()`` ended because the session was dismissed. If
  /// not, the scene's lifecycle has shut down and the loop cannot run again.
  var lastRunEndedByDismissal: Bool { get }
  /// Replaces the host before the next run (see
  /// `RunLoop.reattachHost(presentationSurface:terminalInputReader:signalReader:)`).
  /// The scheduler, environment snapshot and runtime configuration of the
  /// first run's resources stay.
  func reattach(_ resources: SceneSessionResources)
  /// Sets the session clock and frame interval before the first run (see
  /// ``SessionConfiguration/clock`` and ``SessionConfiguration/frameInterval``).
  func configureTiming(clock: SessionClock, frameInterval: Duration)
  func run() async throws -> RunLoopResult<SceneSessionState>
  /// The loop's live view graph, for diagnostics and lifetime tests.
  var viewGraph: ViewGraph { get }
}

private final class SceneRunLoopHost<Root: View>: SceneRunLoopHandle {
  let runLoop: RunLoop<SceneSessionState, WindowHostView<Root>>
  /// Process-level frame sinks (profiling, `SWIFTTUI_FRAME_TRACE`), created
  /// once per loop and combined with each run's own sink.
  private let ambientFrameSinks: [any FrameDiagnosticSink]

  init(
    runLoop: RunLoop<SceneSessionState, WindowHostView<Root>>,
    ambientFrameSinks: [any FrameDiagnosticSink]
  ) {
    self.runLoop = runLoop
    self.ambientFrameSinks = ambientFrameSinks
  }

  var sessionDismissal: SessionDismissal? {
    get { runLoop.sessionDismissal }
    set { runLoop.sessionDismissal = newValue }
  }

  var lastRunEndedByDismissal: Bool { runLoop.lastRunEndedByDismissal }

  func configureTiming(clock: SessionClock, frameInterval: Duration) {
    runLoop.sessionClock = clock
    runLoop.frameInterval = frameInterval
  }

  func applyHooks(from resources: SceneSessionResources) {
    let frameSinks = [resources.frameSink].compactMap { $0 } + ambientFrameSinks
    runLoop.frameSink = frameSinks.isEmpty ? nil : FrameDiagnosticFanout(sinks: frameSinks)
    runLoop.runtimeIssueSink = resources.runtimeIssueSink
    if let tasks = resources.hostedViewTasks {
      runLoop.lifecycleCoordinator.trackHostedViewTasks(in: tasks)
    }
    runLoop.progressProbe = resources.progressProbe
    if let renderMode = resources.renderMode {
      runLoop.renderMode = renderMode
    }
    if let frameTailPolicy = resources.frameTailPolicy {
      runLoop.renderer.frameTailPolicy = frameTailPolicy
    }
    runLoop.synchronousEventPumpDriver = resources.synchronousEventPumpDriver
  }

  func reattach(_ resources: SceneSessionResources) {
    runLoop.reattachHost(
      presentationSurface: resources.host,
      terminalInputReader: resources.terminalInputReader,
      signalReader: resources.signalReader
    )
    applyHooks(from: resources)
  }

  func run() async throws -> RunLoopResult<SceneSessionState> {
    try await runLoop.run()
  }

  var viewGraph: ViewGraph { runLoop.renderer.viewGraph }
}

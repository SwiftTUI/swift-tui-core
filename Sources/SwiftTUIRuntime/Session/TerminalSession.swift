/// One interactive scene, bound to the isolation that created it, that runs on
/// a ``TerminalTransport``.
///
/// ```swift
/// let session = TerminalSession {
///   WindowGroup { ContentView() }
/// }
/// let exit = try await session.run(on: StandardIOTransport())
/// ```
///
/// A session is not `Sendable`. It belongs to the actor (or task) that created
/// it: the `isolation` parameter of the initializer puts the new session in
/// that actor's region, so the compiler rejects sending it to another actor.
/// A server creates one session per connection inside the connection's actor.
///
/// ## Dismiss and reattach
///
/// A view ends the current run without ending the session by calling
/// `@Environment(\.dismissSession)`; ``run(on:)`` then returns
/// ``SessionExit/dismissed``. The session keeps its live scene: the view
/// graph with every `@State`, the focused control, scroll positions,
/// navigation and presentation state. A later ``run(on:)``, on the same
/// transport or another one of any size, resumes that graph: it lays the
/// scene out for the new terminal and paints it in full.
///
/// Between runs the session is detached. Nothing renders and no frame is
/// scheduled: timers, `TimelineView` ticks and animations produce no frames
/// and write nothing, and animations jump to the current time on reattach.
/// `.task` bodies are child tasks of the run, so a dismissed run cancels and
/// awaits them; the next run starts the tasks of the views it shows again.
///
/// A run that ends any other way (``SessionExit/terminated(_:)``, an error,
/// or cancellation of the calling task) shuts the scene down: its tasks are
/// cancelled and the graph is released. A later run starts a fresh graph
/// that still shares the session's scene-level state and focus tracker.
/// Releasing the session releases its graph and cancels its tasks.
///
/// ``run(on:)`` executes on the caller's isolation (it is
/// `nonisolated(nonsending)`), so create and run each session on the actor
/// that owns it.
public final class TerminalSession {
  /// What the session runs: an authored scene declaration, or a window scene
  /// a runner already selected (the command-line primary scene).
  private enum Source {
    /// An existential, not an `AnyScene`: the run loop needs the concrete
    /// window scenes, which `collectWindowSceneSelections` recovers by
    /// opening it.
    case scene(any Scene)
    case selection(SelectedWindowScene)
  }

  /// Per-session engine state, created by the first run and kept across runs.
  private struct Retained {
    var selection: SelectedWindowScene
    var sceneStateStore: SceneStateStore<SceneSessionState>
    var focusTracker: FocusTracker
  }

  /// The scene's run loop, kept across dismissed runs. `nil` before the
  /// first run and after a run that shut the scene down.
  private var runLoop: (any SceneRunLoopHandle)?
  /// One per session, so a captured `dismissSession` action keeps
  /// addressing the session in later runs.
  private let dismissal = SessionDismissal()

  private let configuration: SessionConfiguration
  private let source: Source
  /// `#isolation` of the creator. ``run(on:)`` compares it with its own
  /// isolation.
  private let creationIsolation: (any Actor)?
  /// Holds the confined values of the session's views (custom styles, stored
  /// actions). The scene closure runs with it bound, before the first run: an
  /// actor can resume on another thread, so a thread's table would lose them.
  private let liveGraphs = LiveViewGraphRegistry()
  private var retained: Retained?
  private var isRunning = false

  /// Adjusts the resources a native transport builds, before the run uses
  /// them. The command-line runner uses it to keep what the transport does
  /// not know about: its diagnostics frame sink, the runtime-issue sink, and
  /// the terminal reader wrapper for `.tui` output (see
  /// ``SceneSessionResources/withFrameSink(_:)`` and `withTerminalReader()`).
  /// Byte-level transports ignore it: their resources are the bridge's own.
  package var adaptNativeResources: ((SceneSessionResources) -> SceneSessionResources)?

  /// Creates a session for a scene.
  ///
  /// - Parameters:
  ///   - configuration: Session settings.
  ///   - isolation: The creator's isolation. Leave the default: it binds the
  ///     session to the calling actor's region (see the type discussion).
  ///   - scene: The scene to run. Build views that have a custom style inside
  ///     this closure: the style belongs to the session that it is built in.
  public init<S: Scene>(
    configuration: SessionConfiguration = .default,
    isolation: isolated (any Actor)? = #isolation,
    @SceneBuilder _ scene: () -> S
  ) {
    self.configuration = configuration
    self.source = .scene(LiveViewGraphRegistry.withBound(liveGraphs) { scene() })
    self.creationIsolation = isolation
  }

  /// Creates a session for an already type-erased scene (used by
  /// `App.run(on:)` so the executor host does not carry a generic `App`
  /// conformance across an actor boundary).
  package init(
    appConfiguration configuration: SessionConfiguration,
    isolation: isolated (any Actor)? = #isolation,
    anyScene scene: () -> any Scene
  ) {
    self.configuration = configuration
    self.source = .scene(LiveViewGraphRegistry.withBound(liveGraphs) { scene() })
    self.creationIsolation = isolation
  }

  /// Creates a session for a window scene a runner already selected.
  package init(
    selection: SelectedWindowScene,
    configuration: SessionConfiguration = .default,
    isolation: isolated (any Actor)? = #isolation
  ) {
    self.configuration = configuration
    self.source = .selection(selection)
    self.creationIsolation = isolation
  }

  /// Runs the session on `transport` until a view dismisses it or it ends.
  ///
  /// A transport conforming to the package-level native protocol (the
  /// standard-I/O transport) runs on its own terminal host resources. Any
  /// other transport goes through the byte-level bridge: its events are
  /// parsed by the session, frames are planned and emitted by the session
  /// and written through ``TerminalTransport/write(_:)`` by one writer child
  /// task, together with the terminal setup and teardown sequences.
  ///
  /// Cancelling the calling task ends the run and restores the terminal.
  /// The transport's event sequence must end when the iterating task is
  /// cancelled (`AsyncStream` does), or the run cannot return.
  ///
  /// A window that asks for ``TerminalPlacement/bottom(rows:)`` or
  /// ``TerminalPlacement/inline(rows:)`` fails to run: only the ordinary
  /// terminal launch can reserve rows of the normal screen.
  ///
  /// - Returns: ``SessionExit/dismissed`` when the session can be run again,
  ///   otherwise ``SessionExit/terminated(_:)``.
  public func run(
    on transport: some TerminalTransport
  ) async throws(TerminalSessionError) -> SessionExit {
    let retained = try beginRun()
    defer { isRunning = false }

    #if !canImport(WASILibc)
      if configuration.runtime.output == .tui {
        do {
          try retained.selection.placement.requireFullScreen(window: retained.selection.identifier)
        } catch {
          throw .runtime(error)
        }
      }
    #endif

    if let native = transport as? any NativeTerminalTransport {
      var resources: SceneSessionResources
      do {
        resources = try native.makeNativeSessionResources(
          runtimeConfiguration: configuration.runtime,
          environment: configuration.environment
        )
      } catch {
        throw .transport(error)
      }
      if let adaptNativeResources {
        resources = adaptNativeResources(resources)
      }
      resources.frameTailPolicy = configuration.frameTail
      do {
        return try await runScene(retained, resources: resources).exit
      } catch {
        throw .runtime(error)
      }
    }

    return try await runBridged(retained, on: transport)
  }

  /// The scene state container that persists across runs, once a run has
  /// started.
  package var sceneStateStore: SceneStateStore<SceneSessionState>? {
    retained?.sceneStateStore
  }

  /// The focus tracker that persists across runs, once a run has started.
  package var focusTracker: FocusTracker? {
    retained?.focusTracker
  }

  /// The scene's run loop while the session keeps one (after a dismissed
  /// run), for diagnostics and lifetime tests.
  package var liveRunLoop: (any SceneRunLoopHandle)? {
    runLoop
  }
}

extension TerminalSession {
  /// Runs the session on resources a runner built (the command-line primary
  /// scene's `TerminalHost`, input and signal readers), with the same
  /// isolation and concurrent-run checks and the same per-session state as
  /// ``run(on:)``. Errors from the run loop propagate unchanged.
  package func run(
    resources: SceneSessionResources,
    sessionName: String? = nil
  ) async throws -> RunLoopResult<SceneSessionState> {
    let retained = try beginRun()
    defer { isRunning = false }
    if resources.frameTailPolicy == nil {
      resources.frameTailPolicy = configuration.frameTail
    }
    return try await runScene(retained, resources: resources, sessionName: sessionName).result
  }

  private func beginRun(
    isolation: isolated (any Actor)? = #isolation
  ) throws(TerminalSessionError) -> Retained {
    guard creationIsolation === isolation else {
      throw .isolationMismatch
    }
    guard !isRunning else {
      throw .alreadyRunning
    }
    let retained = try retainedState()
    isRunning = true
    return retained
  }

  private func retainedState() throws(TerminalSessionError) -> Retained {
    if let retained { return retained }
    let selection: SelectedWindowScene
    switch source {
    case .selection(let preselected):
      selection = preselected
    case .scene(let scene):
      let selections = LiveViewGraphRegistry.withBound(liveGraphs) {
        collectWindowSceneSelections(from: scene)
      }
      guard let first = selections.first else {
        throw .launch(.noScenes)
      }
      do {
        try validateWindowSceneIdentifiers(selections.map(\.descriptor))
      } catch let error as AppLaunchError {
        throw .launch(error)
      } catch {
        throw .runtime(error)
      }
      selection = first
    }
    // Created once per session, exactly as `HostedSceneSession` does, so a
    // later run continues with the same scene state and focus.
    let retained = Retained(
      selection: selection,
      sceneStateStore: SceneStateStore(
        initialState: SceneSessionState(),
        invalidationIdentities: [selection.rootIdentity]
      ),
      focusTracker: FocusTracker(invalidationIdentities: [selection.rootIdentity])
    )
    self.retained = retained
    return retained
  }

  /// Runs the scene's run loop on `resources`: the loop kept from a
  /// dismissed run, reattached to them, or a new one.
  private func runScene(
    _ retained: Retained,
    resources: SceneSessionResources,
    sessionName: String? = nil
  ) async throws -> (result: RunLoopResult<SceneSessionState>, exit: SessionExit) {
    let loop: any SceneRunLoopHandle
    if let runLoop {
      runLoop.reattach(resources)
      loop = runLoop
    } else {
      loop = try retained.selection.makeRunLoop(
        sessionName: sessionName ?? configuration.name
          ?? "TerminalSession.\(retained.selection.identifier.rawValue)",
        resources: resources,
        sceneStateStore: retained.sceneStateStore,
        focusTracker: retained.focusTracker,
        liveGraphs: liveGraphs
      )
      loop.sessionDismissal = dismissal
      loop.configureTiming(
        clock: SessionClock(configuration.clock),
        frameInterval: configuration.usableFrameInterval
      )
      if configuration.usableFrameInterval != configuration.frameInterval {
        resources.runtimeIssueSink.report(
          .invalidArgument(.frameInterval, detail: "\(configuration.frameInterval)")
        )
      }
      runLoop = loop
    }
    let result: RunLoopResult<SceneSessionState>
    do {
      result = try await loop.run()
    } catch {
      runLoop = nil
      throw error
    }
    guard loop.lastRunEndedByDismissal else {
      // The scene's lifecycle shut down with the run.
      runLoop = nil
      return (result, .terminated(result.exitReason))
    }
    return (result, .dismissed)
  }

  /// The byte-level bridge. Structure of one run:
  ///
  /// - a writer child task drains the output queue into `transport.write`
  ///   and outlives the scene so teardown bytes still go out;
  /// - an input child task iterates `transport.events()` into the injected
  ///   readers and is cancelled as soon as the scene returns;
  /// - the scene runs on this isolation in between.
  private func runBridged(
    _ retained: Retained,
    on transport: some TerminalTransport
  ) async throws(TerminalSessionError) -> SessionExit {
    let capabilityProfile = transport.capabilities.applying(configuration.runtime)
    let input = TransportInputBridge(initialSize: transport.initialSize)
    let output = TransportOutputQueue(onFailure: { [input] in input.endInput() })
    let surface = TransportPresentationSurface(
      size: input.size,
      capabilityProfile: capabilityProfile,
      appearance: TerminalAppearance.detect(
        environment: configuration.environment,
        capabilityProfile: capabilityProfile
      ),
      output: output
    )
    let resources = SceneSessionResources(
      host: surface,
      terminalInputReader: input.inputReader,
      signalReader: input.signalReader,
      sceneHostKind: .custom("transport"),
      environmentValues: configuration.environment,
      runtimeConfiguration: configuration.runtime
    )
    resources.frameTailPolicy = configuration.frameTail
    defer { input.finish() }

    let outcome: Result<SessionExit, any Error> = await withDrainedBackgroundWorker(
      { await output.drain(into: transport) },
      onFinish: { output.close() }
    ) {
      await withBackgroundWorkers(
        [{ await input.pump(transport.events()) }]
      ) {
        do {
          return .success(
            try await withTaskCancellationHandler {
              try await runScene(retained, resources: resources).exit
            } onCancel: {
              input.endInput()
            }
          )
        } catch {
          // recovery-ok: the run throws the error after its output has drained.
          return .failure(error)
        }
      }
    }

    if let failure = output.failure {
      throw .transport(failure)
    }
    switch outcome {
    case .success(let exit):
      return exit
    case .failure(let error):
      throw .runtime(error)
    }
  }
}

@available(*, unavailable)
extension TerminalSession: Sendable {}

extension SceneSessionResources {
  /// A copy of these resources that also reports frames to `frameSink`
  /// (after any sink they already had).
  package func withFrameSink(_ frameSink: (any FrameDiagnosticSink)?) -> SceneSessionResources {
    guard let frameSink else { return self }
    let combined: any FrameDiagnosticSink =
      if let existing = self.frameSink {
        FrameDiagnosticFanout(sinks: [existing, frameSink])
      } else {
        frameSink
      }
    let resources = SceneSessionResources(
      host: host,
      terminalInputReader: terminalInputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneHostKind: sceneHostKind,
      environmentValues: environmentValues,
      frameSink: combined,
      progressProbe: progressProbe,
      runtimeConfiguration: runtimeConfiguration,
      renderMode: renderMode
    )
    resources.runtimeIssueSink = runtimeIssueSink
    resources.frameTailPolicy = frameTailPolicy
    return resources
  }
}

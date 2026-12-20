#if !canImport(WASILibc)
  import SwiftTUICore

  /// One typed window and its persistent state. Connections never create these owners.
  @MainActor
  package final class NativeScene {
    package let selection: SelectedWindowScene
    package let configuration: RuntimeConfiguration
    package let isFirst: Bool
    private let state: SceneStateStore<SceneSessionState>
    private let focus: FocusTracker

    package init(
      selection: SelectedWindowScene, configuration: RuntimeConfiguration, isFirst: Bool
    ) {
      self.selection = selection
      self.configuration = isFirst ? configuration : configuration.withoutIssues
      self.isFirst = isFirst
      state = SceneStateStore(
        initialState: SceneSessionState(), invalidationIdentities: [selection.rootIdentity])
      focus = FocusTracker(invalidationIdentities: [selection.rootIdentity])
    }

    package func run(
      sessionName: String, resources: SceneSessionResources
    ) async throws -> RunLoopResult<SceneSessionState> {
      try await selection.run(
        sessionName: sessionName, resources: resources, sceneStateStore: state, focusTracker: focus)
    }
  }

  /// Owns one native invocation. Adapters register cleanup immediately after each
  /// acquisition. No scene starts until preparation of every adapter succeeds.
  @MainActor
  package final class NativeSceneHost {
    package enum Lifetime {
      case primaryTerminal
      case server
    }

    package typealias Cleanup = @MainActor () async -> Void

    private struct Job {
      let scene: NativeScene?
      let run: @MainActor @Sendable () async throws -> Bool
    }

    package let scenes: [NativeScene]
    private let lifetime: Lifetime
    private var jobs: [Job] = []
    private var stops: [Cleanup] = []
    private var closes: [Cleanup] = []

    private init(
      selections: [SelectedWindowScene], configuration: RuntimeConfiguration, lifetime: Lifetime
    ) throws {
      guard !selections.isEmpty else { throw AppLaunchError.noScenes }
      try validateWindowSceneIdentifiers(selections.map(\.descriptor))
      self.lifetime = lifetime
      scenes = selections.enumerated().map { index, selection in
        NativeScene(selection: selection, configuration: configuration, isFirst: index == 0)
      }
    }

    package static func run(
      selections: [SelectedWindowScene], configuration: RuntimeConfiguration, lifetime: Lifetime,
      prepare: @MainActor (NativeSceneHost) async throws -> Void
    ) async throws {
      let launch = try NativeSceneHost(
        selections: selections, configuration: configuration, lifetime: lifetime)
      do {
        try Task.checkCancellation()
        try await prepare(launch)
        try Task.checkCancellation()
        try await launch.supervise()
      } catch {
        await launch.stop()
        await launch.close()
        throw error
      }
      await launch.close()
    }

    package func addScene(
      _ scene: NativeScene, run: @escaping @MainActor @Sendable () async throws -> RunLoopExitReason
    ) {
      let primary = lifetime == .primaryTerminal && scene.isFirst
      jobs.append(
        Job(scene: scene) {
          // Only primary EOF ends the app. An explicit quit still applies to
          // the whole launch, including a request from a browser-owned scene.
          let reason = try await run()
          return primary || reason != .inputEnded
        })
    }

    /// A service represents a listener's lifetime, never an individual client.
    package func addService(_ run: @escaping @MainActor @Sendable () async throws -> Void) {
      jobs.append(
        Job(scene: nil) {
          try await run()
          return true
        })
    }

    /// Withdraw admission and unblock reads before waiting for the children.
    package func onStop(_ stop: @escaping Cleanup) { stops.append(stop) }

    /// Release handles only once the last task using them has returned.
    package func onClose(_ close: @escaping Cleanup) { closes.append(close) }

    private func stop() async {
      while let action = stops.popLast() { await action() }
    }

    private func close() async {
      while let action = closes.popLast() { await action() }
    }

    private func supervise() async throws {
      let scheduled = jobs.compactMap(\.scene)
      guard scheduled.count == scenes.count,
        Set(scheduled.map(ObjectIdentifier.init)) == Set(scenes.map(ObjectIdentifier.init)),
        lifetime == .primaryTerminal || jobs.count > scheduled.count
      else { throw InvalidNativeLaunch() }

      try await withThrowingTaskGroup(of: Bool.self) { group in
        // Cancellation must wake the owner even if every device is waiting for
        // the owner itself to close its input. This child does no polling.
        let (cancellation, wake) = AsyncStream<Void>.makeStream()
        defer { wake.finish() }
        group.addTask {
          for await _ in cancellation {}
          throw CancellationError()
        }
        for job in jobs {
          group.addTask {
            try Task.checkCancellation()
            return try await job.run()
          }
        }
        do {
          while let endsLaunch = try await group.next() {
            try Task.checkCancellation()
            if endsLaunch { break }
          }
        } catch {
          group.cancelAll()
          await stop()
          throw error
        }
        group.cancelAll()
        await stop()
      }
    }
  }

  /// An adapter failed to supply exactly one job per scene or a server lifetime.
  private struct InvalidNativeLaunch: Error {}
#endif

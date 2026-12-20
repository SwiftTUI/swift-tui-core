#if !canImport(WASILibc)
  @_spi(Launch) @testable import SwiftTUIRuntime
  @_spi(Testing) import SwiftTUITestSupport
  import Testing

  @MainActor
  @Suite(.timeLimit(.minutes(1)))
  struct NativeSceneHostTests {
    private enum Failure: Error, Equatable {
      case startup(Int)
      case service
    }

    private func selections(_ ids: [WindowIdentifier]) -> [SelectedWindowScene] {
      ids.flatMap { id in
        collectWindowSceneSelections(from: WindowGroup(id: id) { Text(id.rawValue) })
      }
    }

    @Test("Invalid selections fail before the first acquisition")
    func validation() async {
      for (ids, error) in [
        ([WindowIdentifier](), AppLaunchError.noScenes),
        (["a/b", "a b"], AppLaunchError.duplicateSceneIdentifier("a-b")),
      ] {
        await #expect(throws: error) {
          try await NativeSceneHost.run(
            selections: selections(ids), configuration: .default, lifetime: .primaryTerminal
          ) { _ in Issue.record("An invalid request acquired resources") }
        }
      }
    }

    @Test("Preparation failure unwinds only acquired resources", arguments: 1...4)
    func partialAcquisition(failAfter: Int) async {
      var history: [String] = []
      await #expect(throws: Failure.startup(failAfter)) {
        try await NativeSceneHost.run(
          selections: selections(["first"]), configuration: .default, lifetime: .primaryTerminal
        ) { launch in
          launch.addScene(launch.scenes[0]) {
            Issue.record("Scene started during preparation")
            return .inputEnded
          }
          for index in 1...4 {
            history.append("start \(index)")
            launch.onStop { history.append("stop \(index)") }
            launch.onClose { history.append("close \(index)") }
            if index == failAfter { throw Failure.startup(index) }
          }
        }
      }
      let acquired = Array(1...failAfter)
      let expected =
        acquired.map { "start \($0)" }
        + acquired.reversed().map { "stop \($0)" }
        + acquired.reversed().map { "close \($0)" }
      #expect(history == expected)
    }

    @Test("Cancellation unblocks a read before joining and closing, then permits another launch")
    func cancelAndRelaunch() async throws {
      let selected = selections(["first"])
      let reader = BlockingRead()
      weak var first: NativeScene?
      let task = Task {
        try await NativeSceneHost.run(
          selections: selected, configuration: .default, lifetime: .primaryTerminal
        ) { launch in
          first = launch.scenes[0]
          launch.onStop { reader.unblock() }
          launch.onClose { reader.close() }
          launch.addScene(launch.scenes[0]) {
            await reader.read()
            return .inputEnded
          }
        }
      }
      await reader.started.wait()
      task.cancel()
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
      #expect(reader.history == ["read", "stop", "joined", "close"])
      #expect(first == nil)
      try await NativeSceneHost.run(
        selections: selected, configuration: .default, lifetime: .primaryTerminal
      ) { launch in
        launch.addScene(launch.scenes[0]) { .inputEnded }
      }
    }

    @Test("A fatal service error survives cancellation and cleanup")
    func serviceFailure() async {
      let reader = BlockingRead()
      await #expect(throws: Failure.service) {
        try await NativeSceneHost.run(
          selections: selections(["first"]), configuration: .default, lifetime: .server
        ) { launch in
          launch.onStop { reader.unblock() }
          launch.onClose { reader.close() }
          launch.addScene(launch.scenes[0]) {
            await reader.read()
            return .inputEnded
          }
          launch.addService {
            await reader.started.wait()
            throw Failure.service
          }
        }
      }
      #expect(reader.history == ["read", "stop", "joined", "close"])
    }

    @Test(
      "Secondary EOF leaves the primary running, and web EOF leaves the server running",
      arguments: [false, true])
    func disconnectKeepsOwnerRunning(server: Bool) async throws {
      let detached = AsyncEvent()
      let owner = BlockingRead()
      let task = Task {
        try await NativeSceneHost.run(
          selections: selections(["status", "log"]), configuration: .default,
          lifetime: server ? .server : .primaryTerminal
        ) { launch in
          #expect(launch.scenes.map(\.selection.identifier) == ["status", "log"])
          #expect(launch.scenes.map(\.isFirst) == [true, false])
          launch.addScene(launch.scenes[1]) {
            detached.fire()
            return .inputEnded
          }
          launch.addScene(launch.scenes[0]) {
            if !server { await owner.read() }
            return .inputEnded
          }
          if server { launch.addService { await owner.read() } }
          launch.onStop { owner.unblock() }
          launch.onClose { owner.close() }
        }
      }
      await detached.wait()
      await owner.started.wait()
      owner.complete()
      try await task.value
      #expect(owner.history == ["read", "joined", "stop", "close"])
    }

    @Test("An explicit termination from a web scene stops the listener")
    func explicitQuit() async throws {
      let reader = BlockingRead()
      try await NativeSceneHost.run(
        selections: selections(["first"]), configuration: .default, lifetime: .server
      ) { launch in
        launch.onStop { reader.unblock() }
        launch.onClose { reader.close() }
        launch.addScene(launch.scenes[0]) {
          await reader.started.wait()
          return .programmatic
        }
        launch.addService { await reader.read() }
      }
      #expect(reader.history == ["read", "stop", "joined", "close"])
    }
  }

  /// Models a device which ignores task cancellation until its owner unblocks it.
  @MainActor
  private final class BlockingRead {
    let started = AsyncEvent()
    var history: [String] = []
    private var pending: CheckedContinuation<Void, Never>?

    func read() async {
      history.append("read")
      await withCheckedContinuation { continuation in
        pending = continuation
        started.fire()
      }
      history.append("joined")
    }

    func complete() {
      pending?.resume()
      pending = nil
    }

    func unblock() {
      history.append("stop")
      complete()
    }

    func close() { history.append("close") }
  }
#endif

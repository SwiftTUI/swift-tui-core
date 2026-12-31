@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// STUI-1874. In a native SwiftUI window, switching from Loading to Ready
/// preserves a task outside the conditional. Tasks inside the branches have
/// separate lifetimes even when both specify the same ID.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConditionalTaskLifetimeTests {
  enum Placement {
    case plain, keyed, transparent, stack, changingID, branches
  }

  @Test(
    "A completed outer task runs once across a branch switch",
    arguments: [Placement.plain, .keyed, .transparent])
  func completedTask(_ placement: Placement) async throws {
    let log = try await switchBranch(placement)
    #expect(log.starts == ["Loading"])
  }

  @Test(
    "An in-flight outer task survives a branch switch",
    arguments: [Placement.plain, .keyed, .transparent])
  func runningTask(_ placement: Placement) async throws {
    let log = try await switchBranch(placement, suspendFirst: true)
    #expect(log.starts == ["Loading"])
    #expect(!log.firstCancelled)
  }

  @Test(
    "Removing the conditional cancels the task that survived its branch switch",
    arguments: [Placement.plain, .keyed, .transparent])
  func removal(_ placement: Placement) async throws {
    let log = Log()
    let scene = WindowGroup { RemovalProbe(placement: placement, log: log) }
    let configuration = scene.windowSceneConfiguration()
    let harness = try StressRuntimeHarness(
      rootIdentity: configuration.rootIdentity, size: .init(width: 32, height: 4)
    ) {
      WindowHostView(content: configuration.makeScopedRootView())
    }
    defer { harness.shutdown() }
    try #require(harness.frame.contains("Loading"))
    await log.firstStarted.wait()
    try #require(try harness.render().contains("Ready"))
    try #require(harness.activeTaskCount == 1)
    let frame = try harness.clickText("Hide")
    try #require(frame.contains("Removed"), "Frame after removing the conditional: \(frame)")
    try #require(harness.activeTaskCount == 0)
    await log.firstFinished.wait()
    #expect(log.firstCancelled)
    #expect(log.starts == ["Loading"])
  }

  @Test("The entering branch receives its own appearance callback")
  func enteringBranchAppears() async throws {
    let log = try await switchBranch(.keyed)
    #expect(log.appearances == 1)
  }

  @Test("A stable stack keeps its task while the child appears")
  func stableContainer() async throws {
    let log = try await switchBranch(.stack)
    #expect(log.starts == ["Loading"])
    #expect(log.appearances == 1)
  }

  @Test(
    "Changing the ID or replacing a branch-local task starts new work",
    arguments: [Placement.changingID, .branches])
  func replacement(_ placement: Placement) async throws {
    let log = try await switchBranch(placement, suspendFirst: true)
    #expect(log.firstCancelled)
    #expect(log.starts == ["Loading", "Ready"])
    #expect(log.appearances == 1)
  }

  private func switchBranch(_ placement: Placement, suspendFirst: Bool = false) async throws -> Log
  {
    let log = Log()
    let scene = WindowGroup { Probe(placement: placement, log: log, suspendFirst: suspendFirst) }
    let configuration = scene.windowSceneConfiguration()
    let harness = try StressRuntimeHarness(
      rootIdentity: configuration.rootIdentity, size: .init(width: 32, height: 4)
    ) {
      WindowHostView(content: configuration.makeScopedRootView())
    }
    defer { harness.shutdown() }
    try #require(harness.frame.contains("Loading"))
    await log.firstStarted.wait()
    try #require(log.starts == ["Loading"])
    try #require(harness.activeTaskCount == (suspendFirst ? 1 : 0))

    // Commit the @State write synchronously on the main actor. The runner
    // has installed any replacement, but its body cannot have run yet.
    let frame = try harness.render()
    try #require(frame.contains("Ready"))
    if placement == .transparent {
      #expect(log.outerAppearances == 1)
      #expect(log.appearances == 1)
    }
    let coordinator = harness.runLoop.lifecycleCoordinator
    #expect(coordinator.taskStartSkipCount == 0)
    #expect(coordinator.taskStartSupersededCount == 0)
    try #require(harness.activeTaskCount <= 1)
    if suspendFirst {
      try #require(harness.activeTaskCount == 1)
      log.release.fire()
      await log.firstFinished.wait()
    }
    if harness.activeTaskCount > 0 {
      await log.replacementStarted.wait()
    }
    if suspendFirst {
      #expect(log.starts == (log.firstCancelled ? ["Loading", "Ready"] : ["Loading"]))
    }
    return log
  }

  @MainActor
  private final class Log {
    let firstStarted = AsyncEvent()
    let firstFinished = AsyncEvent()
    let release = AsyncEvent()
    let replacementStarted = AsyncEvent()
    var starts: [String] = []
    var firstCancelled = false
    var appearances = 0
    var outerAppearances = 0
  }

  @MainActor
  private struct RemovalProbe: @MainActor View {
    let placement: Placement
    let log: Log
    @State private var mounted = true

    var body: some View {
      VStack {
        Button("Hide") { mounted = false }
        if mounted {
          Probe(placement: placement, log: log, suspendFirst: true)
        } else {
          Text("Removed")
        }
      }
    }
  }

  @MainActor
  private struct Probe: @MainActor View {
    let placement: Placement
    let log: Log
    let suspendFirst: Bool
    @State private var ready = false

    var body: some View {
      switch placement {
      case .plain:
        content.task { @MainActor in await launch() }
      case .keyed:
        content.task(id: "fixed") { @MainActor in await launch() }
      case .transparent:
        content.onAppear { log.outerAppearances += 1 }
          .task(id: "fixed") { @MainActor in await launch() }
      case .stack:
        ZStack { content }.task(id: "fixed") { @MainActor in await launch() }
      case .changingID:
        content.task(id: ready) { @MainActor in await launch() }
      case .branches:
        if ready {
          editor.task(id: "fixed") { @MainActor in await launch() }
        } else {
          Text("Loading").task(id: "fixed") { @MainActor in await launch() }
        }
      }
    }

    @ViewBuilder private var content: some View {
      if ready {
        editor
      } else {
        Text("Loading")
      }
    }

    private var editor: some View {
      Text("Ready").onAppear { log.appearances += 1 }
    }

    private func launch() async {
      log.starts.append(ready ? "Ready" : "Loading")
      guard !ready else {
        log.replacementStarted.fire()
        return
      }
      ready = true
      log.firstStarted.fire()
      if suspendFirst {
        await log.release.wait()
      }
      log.firstCancelled = Task.isCancelled
      log.firstFinished.fire()
    }
  }
}

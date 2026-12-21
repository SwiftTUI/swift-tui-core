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
    case plain, keyed, stack, changingID, branches
  }

  @Test(
    "A completed outer task runs once across a branch switch", arguments: [Placement.plain, .keyed])
  func completedTask(_ placement: Placement) async throws {
    let log = try await switchBranch(placement)
    let starts = log.starts
    withKnownIssue("STUI-1874 repeats a completed outer task when Ready replaces Loading") {
      #expect(starts == ["Loading"])
    } matching: { _ in
      starts == ["Loading", "Ready"]
    }
  }

  @Test("An in-flight outer task survives a branch switch", arguments: [Placement.plain, .keyed])
  func runningTask(_ placement: Placement) async throws {
    let log = try await switchBranch(placement, suspendFirst: true)
    withKnownIssue("STUI-1874 cancels the outer task when only the branch changes") {
      #expect(!log.firstCancelled)
    }
  }

  @Test("The entering branch receives its own appearance callback")
  func enteringBranchAppears() async throws {
    let log = try await switchBranch(.keyed)
    let appearances = log.appearances
    withKnownIssue("STUI-1874 skips the entering branch's onAppear under the outer task") {
      #expect(appearances == 1)
    } matching: { _ in
      appearances == 0
    }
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
  }

  private struct Probe: View {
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
      case .stack:
        ZStack { content }.task(id: "fixed") { @MainActor in await launch() }
      case .changingID:
        ZStack { content }.task(id: ready) { @MainActor in await launch() }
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

import Foundation
@_spi(Testing) import SwiftTUITestSupport
import Synchronization
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// The GIF editor starts its launch task outside a conditional. Its editor
/// branch starts an independent playback task. Both must dispatch exactly
/// once, regardless of registration publication order (STUI-1874).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConditionalHostTaskStartSkipTests {
  @Test("a builder with one visible child keeps the task owner across loading frames")
  func taskOwnerSurvivesRepeatedLoadingFrames() {
    @ViewBuilder func content(_ ready: Bool) -> some View {
      if ready { Text("Editor") } else { Text("Loading") }
    }
    @ViewBuilder func root(_ ready: Bool) -> some View {
      // A non-rendering sibling makes the builder consume the task host.
      _ = ready
      content(ready).task {}
    }

    let renderer = DefaultRenderer()
    let identity = testIdentity("Launch")
    let trees = [false, false, true, true].map { ready in
      renderer.render(root(ready), context: .init(identity: identity)).resolvedTree
    }
    #expect(trees[0].viewNodeID != nil)
    for tree in trees {
      #expect(tree.viewNodeID == trees[0].viewNodeID)
      #expect(tree.identity == trees[0].identity)
      #expect(tree.lifecycleMetadata.tasks.count == 1)
    }
    #expect(trees[0].children.first?.identity != trees[2].children.first?.identity)
  }

  @Test("task on a branch-flipping conditional never drops a committed start")
  func conditionalHostTaskStartSurvivesBranchFlip() async throws {
    var failures: [String] = []
    for iteration in 0..<40 {
      let outcome = try await runLaunchFlip(spinnerTicks: iteration % 5)
      if let failure = outcome {
        failures.append("iteration \(iteration): \(failure)")
      }
    }
    #expect(failures.isEmpty, "committed task starts were dropped: \(failures)")
  }

  /// Runs one fresh launch-shaped run loop; returns a failure description if
  /// a committed `.taskStart` was dropped at commit.
  private func runLaunchFlip(spinnerTicks: Int) async throws -> String? {
    let terminal = ConditionalTaskRecordingHost(
      surfaceSize: .init(width: 60, height: 8)
    )
    let counts = ConditionalTaskCounts(signal: terminal.frameSignal)
    let issues = ConditionalTaskIssueLog()
    let rootIdentity = testIdentity("ConditionalTaskRoot")
    let inputReader = ConditionalTaskAwaitedInputReader(
      frameSignal: terminal.frameSignal,
      steps: [
        .awaitCondition {
          counts.launch > 1 || issues.entries.contains { $0.contains("taskStartSkipped") }
            || (counts.playback > 0 && terminal.frames.contains { $0.contains("editor ready") })
        },
        .press(KeyPress(.character("c"), modifiers: .ctrl)),
      ])
    let runLoop = RunLoop(
      rootIdentity: rootIdentity,
      host: terminal,
      inputReader: inputReader,
      signalReader: ConditionalTaskEmptySignalReader(),
      sceneStateStore: SceneStateStore(
        initialState: 0,
        invalidationIdentities: [rootIdentity]
      ),
      focusTracker: FocusTracker(invalidationIdentities: [rootIdentity]),
      proposal: .init(width: 60, height: 8),
      viewBuilder: { _, _ in
        ConditionalTaskLaunchProbe(spinnerTicks: spinnerTicks, counts: counts)
      }
    )
    let frameSignal = terminal.frameSignal
    runLoop.runtimeIssueSink = RuntimeIssueSink { issue in
      issues.record(issue.description)
      // The run loop, and so its sink, runs on the main actor here.
      MainActor.assumeIsolated { frameSignal.notify() }
    }

    let result = try await runLoop.run()

    guard result.exitReason == .userExit(KeyPress(.character("c"), modifiers: .ctrl)) else {
      return "unexpected exit reason \(result.exitReason)"
    }
    let skips = runLoop.lifecycleCoordinator.taskStartSkipCount
    if skips > 0 || issues.entries.contains(where: { $0.contains("taskStartSkipped") }) {
      return "skips=\(skips) issues=\(issues.entries)"
    }
    if counts.launch != 1 || counts.playback != 1 {
      return "launch=\(counts.launch) playback=\(counts.playback)"
    }
    return nil
  }
}

@MainActor
private final class ConditionalTaskCounts {
  let signal: MainActorConditionSignal
  var launch = 0 {
    didSet { signal.notify() }
  }
  var playback = 0 {
    // The editor frame can arrive before playback starts. The waiter
    // observes both events, so it must not depend on a subsequent repaint.
    didSet { signal.notify() }
  }

  init(signal: MainActorConditionSignal) {
    self.signal = signal
  }
}

/// Mirrors `GIFEditor.body`: content is an if/else-if/else chain, the task is
/// attached outside it, and the task's own writes drive the branch — first a
/// few loading-progress writes (the app renders several frames while the
/// document loads), then the flip to the editor branch.
@MainActor
private struct ConditionalTaskLaunchProbe: @MainActor View {
  let spinnerTicks: Int
  let counts: ConditionalTaskCounts
  @State private var revision = 0
  @State private var dots = 0
  @State private var lifecycle: Int?

  var body: some View {
    _ = revision
    content
      .task(id: "path") { @MainActor in
        counts.launch += 1
        guard counts.launch == 1 else { return }
        lifecycle = nil
        for _ in 0..<spinnerTicks {
          dots &+= 1
          await Task.yield()
        }
        await Task.yield()
        guard !Task.isCancelled else {
          return
        }
        lifecycle = 1
      }
  }

  @ViewBuilder
  private var content: some View {
    if lifecycle == 2 {
      VStack(alignment: .leading, spacing: 1) {
        Text("recovery prompt")
        HStack(spacing: 2) {
          Button("Recover") {
            revision &+= 1
          }
          Button("Discard") {
            revision &+= 1
          }
        }
      }
      .padding(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else if lifecycle != nil {
      ConditionalTaskEditorPane(revision: $revision, counts: counts)
    } else {
      VStack(alignment: .leading, spacing: 1) {
        Text("gifeditor")
        Text("loading document \(dots)")
      }
      .padding(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

/// The EditorView analog: a composite view minted at the branch identity,
/// with focusable content and its own `.task(id:)` on the root chain.
@MainActor
private struct ConditionalTaskEditorPane: @MainActor View {
  @Binding var revision: Int
  let counts: ConditionalTaskCounts
  @State private var playbackTicks = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text("editor ready \(playbackTicks)")
      HStack(spacing: 2) {
        Button("Play") {
          revision &+= 1
        }
        Button("Stop") {
          revision &+= 1
        }
      }
    }
    .padding(1)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .task(id: false) { @MainActor in
      counts.playback += 1
      playbackTicks &+= 1
    }
  }
}

private final class ConditionalTaskIssueLog: Sendable {
  private let storage = Mutex<[String]>([])

  var entries: [String] { storage.withLock { $0 } }

  func record(_ entry: String) {
    storage.withLock { $0.append(entry) }
  }
}

private final class ConditionalTaskRecordingHost: TerminalHost {
  let surfaceSize: CellSize
  let capabilityProfile: TerminalCapabilityProfile = .previewUnicode
  let appearance: TerminalAppearance = .fallback
  private(set) var frames: [String] = []
  let frameSignal = MainActorConditionSignal()

  init(surfaceSize: CellSize) {
    self.surfaceSize = surfaceSize
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}

  @discardableResult
  func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
    let rendered = TerminalSurfaceRenderer(capabilityProfile: capabilityProfile).render(surface)
    frames.append(rendered.replacingOccurrences(of: "\r\n", with: "\n"))
    notifyFrameObservers()
    return .init(bytesWritten: 0, linesTouched: 0, cellsChanged: 0, strategy: .fullRepaint)
  }

  func writeInvalidatingBaseline(_ output: String) throws {
    frames.append(output.replacingOccurrences(of: "\r\n", with: "\n"))
    notifyFrameObservers()
  }

  private func notifyFrameObservers() {
    let frameSignal = self.frameSignal
    MainActor.assumeIsolated {
      frameSignal.notify()
    }
  }
}

private enum ConditionalTaskInputStep {
  case press(KeyPress)
  case awaitCondition(predicate: @MainActor () -> Bool)
}

private final class ConditionalTaskAwaitedInputReader: InputReading {
  private let steps: [ConditionalTaskInputStep]
  private let frameSignal: MainActorConditionSignal

  init(
    frameSignal: MainActorConditionSignal,
    steps: [ConditionalTaskInputStep]
  ) {
    self.frameSignal = frameSignal
    self.steps = steps
  }

  func events() -> AsyncStream<KeyPress> {
    AsyncStream { continuation in
      let steps = self.steps
      let frameSignal = self.frameSignal
      let task = Task { @MainActor in
        for step in steps {
          switch step {
          case .press(let event):
            continuation.yield(event)
          case .awaitCondition(let predicate):
            await frameSignal.wait(until: predicate)
          }
        }
        continuation.finish()
      }

      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }
}

private final class ConditionalTaskEmptySignalReader: SignalReading {
  func events() -> AsyncStream<String> {
    AsyncStream { continuation in
      continuation.finish()
    }
  }
}

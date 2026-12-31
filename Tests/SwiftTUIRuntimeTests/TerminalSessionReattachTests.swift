@_spi(Testing) import SwiftTUITestSupport
import Synchronization
import Testing

@_spi(Testing) @testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

// Dismiss and reattach: `dismissSession` ends a
// run with `.dismissed`, and the next run resumes the same live graph. The
// transport doubles (`FakeTransport`, `FakeTransportRecorder`,
// `SessionTestCounter`) live in TerminalSessionTests.swift.

private let tab = "\t"
private let shiftTab = "\u{1B}[Z"
private let arrowDown = "\u{1B}[B"

/// Hands a view's environment action to the test.
@MainActor
private final class DismissActionBox {
  var action: DismissSessionAction?
}

/// A counter above a small scroll view, two focus stops. `a` increments the
/// counter when it is focused, arrow keys scroll the scroll view when it is
/// focused, and `d` dismisses the session from either.
private struct ReattachView: View {
  @Environment(\.dismissSession) private var dismissSession
  @State private var count = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("count=\(count)")
        .focusable()
        .onKeyPress(.character("a")) { _ in
          count += 1
          return .handled
        }
        .onKeyPress(.character("d")) { _ in
          dismissSession()
          return .handled
        }
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(0..<8) { index in
            Text("Row \(index)")
          }
        }
      }
      .onKeyPress(.character("d")) { _ in
        dismissSession()
        return .handled
      }
      .frame(width: 10, height: 3, alignment: .topLeading)
    }
  }
}

@MainActor
private struct LabeledCounterView: @MainActor View {
  let label: String
  var box: DismissActionBox?
  @Environment(\.dismissSession) private var dismissSession
  @State private var count = 0

  var body: some View {
    let _ = { box?.action = dismissSession }()
    Text("\(label) count=\(count)")
      .focusable()
      .onKeyPress(.character("a")) { _ in
        count += 1
        return .handled
      }
      .onKeyPress(.character("d")) { _ in
        dismissSession()
        return .handled
      }
  }
}

private struct SizeDismissView: View {
  @Environment(\.dismissSession) private var dismissSession

  var body: some View {
    GeometryReader { proxy in
      Text("size=\(proxy.size.width)x\(proxy.size.height)")
        .focusable()
        .onKeyPress(.character("d")) { _ in
          dismissSession()
          return .handled
        }
    }
  }
}

private struct TimelineProbeView: View {
  let evaluations: SessionTestCounter
  let ticks: SessionTestCounter
  @Environment(\.dismissSession) private var dismissSession

  var body: some View {
    VStack {
      TimelineView(.periodic(by: .milliseconds(10))) { _ in
        let _ = evaluations.increment()
        Text("timeline")
      }
      Text("probe")
        .focusable()
        .onKeyPress(.character("d")) { _ in
          dismissSession()
          return .handled
        }
        .task {
          while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
            ticks.increment()
          }
        }
    }
  }
}

/// Dismisses the session from a `.task` as soon as it appears, then keeps a
/// task running until it is cancelled.
private struct TaskHoldingView: View {
  let cancelled: SessionTestCounter
  @Environment(\.dismissSession) private var dismissSession

  var body: some View {
    Text("holding")
      .task {
        dismissSession()
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(5))
        }
        cancelled.increment()
      }
  }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TerminalSessionReattachTests {
  private func start(
    _ session: TerminalSession,
    on transport: some TerminalTransport
  ) -> Task<SessionExit, any Error> {
    Task { @MainActor in try await session.run(on: transport) }
  }

  @Test("dismissSession ends the run with .dismissed and restores the terminal")
  func dismissReturnsDismissed() async throws {
    let box = DismissActionBox()
    let session = TerminalSession {
      WindowGroup { LabeledCounterView(label: "D", box: box) }
    }
    let first = FakeTransport()
    let firstRun = start(session, on: first)
    await first.recorder.changed.wait { first.recorder.screenContains("D count=0") }
    let action = try #require(box.action)
    #expect(!action.isPlaceholder)
    #expect(action.snapshotLabel != DismissSessionAction.placeholder.snapshotLabel)

    first.send(tab + "d")
    #expect(try await firstRun.value == .dismissed)
    #expect(first.recorder.text.hasSuffix(TerminalEscapeSequences.exitAlternateScreen))
    #expect(session.liveRunLoop != nil)

    // Between runs the action is a no-op: it does not end the next run.
    action()

    // Same size, nothing changed: the new transport still gets a full frame.
    let second = FakeTransport()
    let secondRun = start(session, on: second)
    await second.recorder.changed.wait { second.recorder.screenContains("D count=0") }
    #expect(second.recorder.text.hasPrefix(TerminalEscapeSequences.enterAlternateScreen))
    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))
    #expect(session.liveRunLoop == nil)
  }

  @Test("the placeholder dismissSession action is inert")
  func placeholderIsInert() {
    let action = EnvironmentValues().dismissSession
    #expect(action.isPlaceholder)
    action()
  }

  @Test("@State, focus and scroll offset survive dismiss and reattach")
  func stateSurvivesReattach() async throws {
    let session = TerminalSession { WindowGroup { ReattachView() } }
    let first = FakeTransport(size: CellSize(width: 30, height: 6))
    let firstRun = start(session, on: first)
    await first.recorder.changed.wait { first.recorder.screenContains("count=0") }

    let focusTracker = try #require(session.focusTracker)
    // The first Tab stop is the scroll view, the other one the counter.
    first.send(tab + arrowDown + arrowDown)
    await first.recorder.changed.wait {
      first.recorder.screenContains("Row 2") && !first.recorder.screenContains("Row 1")
    }
    let scrollFocus = try #require(focusTracker.currentFocusIdentity)
    first.send(shiftTab + "aa")
    await first.recorder.changed.wait { first.recorder.screenContains("count=2") }
    let focused = try #require(focusTracker.currentFocusIdentity)
    #expect(focused != scrollFocus)
    let graph = try #require(session.liveRunLoop?.viewGraph)

    first.send("d")
    #expect(try await firstRun.value == .dismissed)

    let second = FakeTransport(size: CellSize(width: 50, height: 10))
    let secondRun = start(session, on: second)
    defer { second.finish() }
    await second.recorder.changed.wait {
      second.recorder.screenContains("count=2") && second.recorder.screenContains("Row 2")
    }
    #expect(!second.recorder.screenContains("Row 1"))
    #expect(session.liveRunLoop?.viewGraph === graph)
    #expect(focusTracker.currentFocusIdentity == focused)

    // The counter still has focus, and the scroll view continues from its
    // offset.
    second.send("a")
    await second.recorder.changed.wait { second.recorder.screenContains("count=3") }
    second.send(tab + arrowDown)
    await second.recorder.changed.wait {
      second.recorder.screenContains("Row 3") && !second.recorder.screenContains("Row 2")
    }

    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))
  }

  @Test("reattaching to a different size lays the scene out again and paints it in full")
  func reattachToDifferentSize() async throws {
    let session = TerminalSession { WindowGroup { SizeDismissView() } }
    let first = FakeTransport(size: CellSize(width: 30, height: 5))
    let firstRun = start(session, on: first)
    await first.recorder.changed.wait { first.recorder.screenContains("size=30x5") }
    first.send(tab + "d")
    #expect(try await firstRun.value == .dismissed)

    let second = FakeTransport(size: CellSize(width: 50, height: 8))
    let secondRun = start(session, on: second)
    await second.recorder.changed.wait { second.recorder.screenContains("size=50x8") }
    #expect(!second.recorder.text.contains("size=30x5"))
    #expect(second.recorder.text.hasPrefix(TerminalEscapeSequences.enterAlternateScreen))

    // The reattached run keeps responding to resizes of its own transport.
    let resized = CellSize(width: 44, height: 7)
    second.recorder.resize(resized)
    second.input.yield(.resize(resized))
    await second.recorder.changed.wait { second.recorder.screenContains("size=44x7") }

    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))
  }

  @Test("a TimelineView renders nothing while the session is detached and resumes after")
  func timelineIdlesWhileDetached() async throws {
    let evaluations = SessionTestCounter()
    let ticks = SessionTestCounter()
    let session = TerminalSession {
      WindowGroup { TimelineProbeView(evaluations: evaluations, ticks: ticks) }
    }
    let first = FakeTransport()
    let firstRun = start(session, on: first)
    await evaluations.changed.wait { evaluations.value >= 3 }
    first.send(tab + "d")
    #expect(try await firstRun.value == .dismissed)

    let detachedEvaluations = evaluations.value
    let detachedWrites = first.recorder.writes
    let detachedTicks = ticks.value
    // `.task` bodies are child tasks of the run, so the dismissed run cancelled
    // and awaited them. Let several timeline periods pass: nothing ticks,
    // evaluates, or writes while detached.
    try await Task.sleep(for: .milliseconds(80))
    #expect(ticks.value == detachedTicks)
    #expect(evaluations.value == detachedEvaluations)
    #expect(first.recorder.writes == detachedWrites)

    let second = FakeTransport()
    let secondRun = start(session, on: second)
    await evaluations.changed.wait { evaluations.value >= detachedEvaluations + 3 }
    #expect(first.recorder.writes == detachedWrites)
    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))
  }

  /// One executable on the main
  /// actor switches one terminal between two sessions, each keeping its
  /// state.
  @Test("switching one transport between two sessions A, B, A, B keeps both states")
  func switchesBetweenSessions() async throws {
    let size = CellSize(width: 30, height: 4)
    let recorder = FakeTransportRecorder(size: size, gated: false)
    let (transport, input) = StreamTransport.makeStream(
      initialSize: size,
      capabilities: .previewASCII,
      write: { bytes in try await recorder.write(bytes) }
    )
    let sessionA = TerminalSession { WindowGroup { LabeledCounterView(label: "A") } }
    let sessionB = TerminalSession { WindowGroup { LabeledCounterView(label: "B") } }

    func send(_ text: String) async { await input.send(.input(Array(text.utf8))) }
    func show(_ needle: String) async throws {
      await recorder.changed.wait { recorder.screenContains(needle) }
    }
    // Each switch draws on a terminal whose screen the test clears, so the
    // assertions only see what the attaching session painted.
    func attach(_ session: TerminalSession) -> Task<SessionExit, any Error> {
      recorder.resize(size)
      return start(session, on: transport)
    }

    var run = attach(sessionA)
    try await show("A count=0")
    await send(tab + "a")
    try await show("A count=1")
    await send("d")
    #expect(try await run.value == .dismissed)

    run = attach(sessionB)
    try await show("B count=0")
    await send(tab + "aa")
    try await show("B count=2")
    await send("d")
    #expect(try await run.value == .dismissed)

    run = attach(sessionA)
    try await show("A count=1")
    await send("a")
    try await show("A count=2")
    await send("d")
    #expect(try await run.value == .dismissed)

    run = attach(sessionB)
    try await show("B count=2")
    await send("a")
    try await show("B count=3")
    input.finish()
    #expect(try await run.value == .terminated(.inputEnded))
  }

  @Test("releasing a dismissed session releases its graph and cancels its tasks")
  func releasingSessionTearsDownGraph() async throws {
    let cancelled = SessionTestCounter()
    var session: TerminalSession? = TerminalSession {
      WindowGroup { TaskHoldingView(cancelled: cancelled) }
    }
    let transport = FakeTransport()
    defer { transport.finish() }
    let exit = try await session?.run(on: transport)
    #expect(exit == .dismissed)

    weak let runLoop = session?.liveRunLoop
    weak let graph = session?.liveRunLoop?.viewGraph
    #expect(runLoop != nil)
    #expect(graph != nil)
    // The dismissed run cancelled and awaited its `.task` child tasks; the
    // session keeps the graph for a later run.
    #expect(cancelled.value == 1)

    session = nil
    try await waitUntil(
      "session released",
      lastObservation: {
        "runLoop=\(runLoop != nil) graph=\(graph != nil) cancelled=\(cancelled.value)"
      }
    ) {
      runLoop == nil && graph == nil && cancelled.value == 1
    }
  }
}

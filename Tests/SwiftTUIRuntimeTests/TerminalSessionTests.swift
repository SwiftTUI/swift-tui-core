@_spi(Testing) import SwiftTUITestSupport
import Synchronization
import Testing

@_spi(Testing) @testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// A private `TerminalTransport` test double: an `AsyncStream` of events fed
/// by the test, and a recorder that keeps every written byte and replays it
/// into a minimal screen model.
struct FakeTransport: TerminalTransport {
  let capabilities: TerminalCapabilityProfile
  let initialSize: CellSize
  let recorder: FakeTransportRecorder
  private let stream: AsyncStream<TerminalEvent>
  let input: AsyncStream<TerminalEvent>.Continuation

  init(
    size: CellSize = CellSize(width: 40, height: 6),
    capabilities: TerminalCapabilityProfile = .previewASCII,
    gated: Bool = false
  ) {
    self.capabilities = capabilities
    initialSize = size
    recorder = FakeTransportRecorder(size: size, gated: gated)
    (stream, input) = AsyncStream<TerminalEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
  }

  func events() -> AsyncStream<TerminalEvent> { stream }

  func write(_ bytes: [UInt8]) async throws {
    try await recorder.write(bytes)
  }

  func send(_ text: String) { input.yield(.input(Array(text.utf8))) }
  func finish() { input.finish() }
}

struct FakeWriteError: Error, Equatable {}

final class FakeTransportRecorder: Sendable {
  private struct State: Sendable {
    var bytes: [UInt8] = []
    var writes = 0
    var screen: FakeScreen
    var isGated: Bool
    var gateWaiters: [CheckedContinuation<Void, Never>] = []
    var failsWrites = false
  }

  private let state: Mutex<State>
  /// Notified after each write, gated write and resize.
  let changed = ConditionSignal()

  init(size: CellSize, gated: Bool) {
    state = Mutex(State(screen: FakeScreen(size: size), isGated: gated))
  }

  func write(_ bytes: [UInt8]) async throws {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let proceed = state.withLock { state -> Bool in
        guard state.isGated else { return true }
        state.gateWaiters.append(continuation)
        return false
      }
      if proceed { continuation.resume() } else { changed.notify() }
    }
    try state.withLock { state in
      if state.failsWrites { throw FakeWriteError() }
      state.writes += 1
      state.bytes.append(contentsOf: bytes)
      state.screen.apply(bytes)
    }
    changed.notify()
  }

  func openGate() {
    let waiters = state.withLock { state in
      state.isGated = false
      defer { state.gateWaiters.removeAll() }
      return state.gateWaiters
    }
    for waiter in waiters { waiter.resume() }
  }

  func failWrites() { state.withLock { $0.failsWrites = true } }
  func resize(_ size: CellSize) {
    state.withLock { $0.screen.resize(size) }
    changed.notify()
  }

  var text: String { String(decoding: state.withLock(\.bytes), as: UTF8.self) }
  var debugDescription: String {
    "screen=\(screenLines) writes=\(writes) bytes=\(text.debugDescription)"
  }
  var writes: Int { state.withLock(\.writes) }
  var pendingGatedWrites: Int { state.withLock(\.gateWaiters.count) }
  var screenLines: [String] { state.withLock { $0.screen.lines } }

  func screenContains(_ needle: String) -> Bool {
    screenLines.contains { $0.contains(needle) }
  }
}

/// Just enough of a VT100 to read back what the presentation planner drew:
/// absolute cursor positioning, cursor forward, erase, and printable ASCII.
struct FakeScreen: Sendable {
  private var cells: [[Character]]
  private var row = 0
  private var column = 0
  private var pending: [UInt8] = []

  init(size: CellSize) {
    cells = Array(
      repeating: Array(repeating: " ", count: size.width),
      count: size.height
    )
  }

  mutating func resize(_ size: CellSize) {
    cells = Array(
      repeating: Array(repeating: " ", count: size.width),
      count: size.height
    )
  }

  var lines: [String] { cells.map { String($0) } }

  mutating func apply(_ bytes: [UInt8]) {
    pending.append(contentsOf: bytes)
    var index = 0
    while index < pending.count {
      let byte = pending[index]
      if byte == 0x1B {
        guard let consumed = consumeEscape(at: index) else { break }
        index = consumed
        continue
      }
      switch byte {
      case 0x0D: column = 0
      case 0x0A: row += 1
      case 0x20..<0x7F: put(Character(UnicodeScalar(byte)))
      default: break
      }
      index += 1
    }
    pending.removeFirst(index)
  }

  /// Returns the index after the escape sequence, or `nil` if incomplete.
  private mutating func consumeEscape(at start: Int) -> Int? {
    guard start + 1 < pending.count else { return nil }
    let kind = pending[start + 1]
    switch kind {
    case UInt8(ascii: "["):
      var index = start + 2
      while index < pending.count, !(0x40...0x7E).contains(pending[index]) { index += 1 }
      guard index < pending.count else { return nil }
      let parameters = String(decoding: pending[(start + 2)..<index], as: UTF8.self)
      csi(parameters, final: pending[index])
      return index + 1
    case UInt8(ascii: "]"), UInt8(ascii: "_"), UInt8(ascii: "P"):
      var index = start + 2
      while index < pending.count {
        if pending[index] == 0x07 { return index + 1 }
        if pending[index] == 0x1B, index + 1 < pending.count, pending[index + 1] == 0x5C {
          return index + 2
        }
        index += 1
      }
      return nil
    default:
      return start + 2
    }
  }

  private mutating func csi(_ parameters: String, final: UInt8) {
    guard !parameters.hasPrefix("?"), !parameters.hasPrefix(">"), !parameters.hasPrefix("<")
    else { return }
    let numbers = parameters.split(separator: ";", omittingEmptySubsequences: false).map {
      Int($0) ?? 0
    }
    switch final {
    case UInt8(ascii: "H"):
      row = max(1, numbers.first ?? 1) - 1
      column = max(1, numbers.count > 1 ? numbers[1] : 1) - 1
    case UInt8(ascii: "C"):
      column += max(1, numbers.first ?? 1)
    case UInt8(ascii: "K"):
      guard cells.indices.contains(row) else { return }
      for x in max(0, column)..<cells[row].count { cells[row][x] = " " }
    case UInt8(ascii: "J"):
      for y in cells.indices {
        for x in cells[y].indices { cells[y][x] = " " }
      }
    default:
      break
    }
  }

  private mutating func put(_ character: Character) {
    if cells.indices.contains(row), cells[row].indices.contains(column) {
      cells[row][column] = character
    }
    column += 1
  }
}

/// A native transport double: it supplies prebuilt resources (an emission
/// simulation surface and an injected reader) instead of bytes.
private struct FakeNativeTransport: NativeTerminalTransport {
  let capabilities: TerminalCapabilityProfile = .previewASCII
  let initialSize = CellSize(width: 40, height: 6)
  let input = InjectedTerminalInputReader()
  let presents = SessionTestCounter()

  func events() -> AsyncStream<TerminalEvent> { AsyncStream { $0.finish() } }
  func write(_: [UInt8]) async throws { Issue.record("native transports are not written to") }

  func makeNativeSessionResources(
    runtimeConfiguration: RuntimeConfiguration,
    environment: [String: String]
  ) throws -> SceneSessionResources {
    let presents = presents
    let surface = PresentCountingHost(surfaceSize: initialSize, presents: presents)
    return SceneSessionResources(
      host: surface,
      terminalInputReader: input,
      environmentValues: environment,
      runtimeConfiguration: runtimeConfiguration
    )
  }
}

private final class PresentCountingHost: TerminalHost {
  let surfaceSize: CellSize
  let capabilityProfile = TerminalCapabilityProfile.previewUnicode
  let appearance = TerminalAppearance.fallback
  private let presents: SessionTestCounter

  init(surfaceSize: CellSize, presents: SessionTestCounter) {
    self.surfaceSize = surfaceSize
    self.presents = presents
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}
  func writeInvalidatingBaseline(_: String) throws {}

  @discardableResult
  func present(_: RasterSurface) throws -> HostOutputMetrics {
    presents.increment()
    return .init(bytesWritten: 0, linesTouched: 0, cellsChanged: 0, strategy: .fullRepaint)
  }
}

final class SessionTestCounter: Sendable {
  private let count = Mutex(0)
  let changed = ConditionSignal()
  func increment() {
    count.withLock { $0 += 1 }
    changed.notify()
  }
  var value: Int { count.withLock { $0 } }
}

private final class ActionLog: Sendable {
  private let entries = Mutex<[String]>([])
  func record(_ entry: String) { entries.withLock { $0.append(entry) } }
  var all: [String] { entries.withLock { $0 } }
}

private struct CounterView: View {
  @State private var count = 0

  var body: some View {
    // Key handlers run on the focus path, so the counter takes focus (Tab).
    Text("count=\(count)")
      .focusable()
      .onKeyPress(.character("a")) { _ in
        count += 1
        return .handled
      }
  }
}

private struct SizeView: View {
  var body: some View {
    GeometryReader { proxy in
      Text("size=\(proxy.size.width)x\(proxy.size.height)")
    }
  }
}

private struct TwoButtons: View {
  let log: ActionLog

  var body: some View {
    VStack {
      Button("First") { log.record("first") }
      Button("Second") { log.record("second") }
    }
  }
}

private struct StoredCounter: View {
  @SceneStorage("count") private var stored = 0
  @State private var state = 0

  var body: some View {
    Text("stored=\(stored) state=\(state)")
      .focusable()
      .onKeyPress(.character("a")) { _ in
        stored += 1
        state += 1
        return .handled
      }
  }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct TerminalSessionTests {
  private static let ctrlC = KeyPress(.character("c"), modifiers: .ctrl)

  private func start(
    _ session: TerminalSession,
    on transport: FakeTransport
  ) -> Task<SessionExit, any Error> {
    Task { @MainActor in try await session.run(on: transport) }
  }

  @Test("renders through the transport and brackets the run with setup and teardown")
  func rendersAndWritesBytes() async throws {
    let session = TerminalSession { WindowGroup { Text("Hello transport") } }
    let transport = FakeTransport()
    let run = start(session, on: transport)

    await transport.recorder.changed.wait { transport.recorder.screenContains("Hello transport") }
    #expect(transport.recorder.text.hasPrefix(TerminalEscapeSequences.enterAlternateScreen))

    transport.finish()
    #expect(try await run.value == .terminated(.inputEnded))
    #expect(transport.recorder.text.hasSuffix(TerminalEscapeSequences.exitAlternateScreen))
  }

  @Test("a custom style follows its session when the actor resumes on another thread")
  func customStyleSurvivesThreadChange() async throws {
    actor Client {
      func serve(_ index: Int) async throws -> Bool {
        let session = TerminalSession {
          WindowGroup { Button("press") {}.buttonStyle(UnsendableStyle(label: "styled \(index)")) }
        }
        try await Task.sleep(for: .milliseconds(5))
        let transport = FakeTransport()
        async let end: Void = {
          defer { transport.finish() }
          await transport.recorder.changed.wait {
            transport.recorder.screenContains("styled \(index)")
          }
        }()
        _ = try await session.run(on: transport)
        await end
        return true
      }
    }
    try await withThrowingTaskGroup(of: Bool.self) { group in
      for index in 0..<16 { group.addTask { try await Client().serve(index) } }
      for try await served in group { #expect(served) }
    }
  }

  @Test("input bytes reach a key handler")
  func inputBytesDriveKeyHandler() async throws {
    let session = TerminalSession { WindowGroup { CounterView() } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    defer { transport.finish() }

    await transport.recorder.changed.wait { transport.recorder.screenContains("count=0") }
    transport.send("\taaa")
    await transport.recorder.changed.wait { transport.recorder.screenContains("count=3") }

    transport.send("\u{03}")
    #expect(try await run.value == .terminated(.userExit(Self.ctrlC)))
  }

  @Test("a resize event re-lays out the scene at the new size")
  func resizeRelaysOut() async throws {
    let session = TerminalSession { WindowGroup { SizeView() } }
    let transport = FakeTransport(size: CellSize(width: 30, height: 5))
    let run = start(session, on: transport)
    defer { transport.finish() }

    await transport.recorder.changed.wait { transport.recorder.screenContains("size=30x5") }
    let resized = CellSize(width: 50, height: 8)
    transport.recorder.resize(resized)
    transport.input.yield(.resize(resized))
    await transport.recorder.changed.wait { transport.recorder.screenContains("size=50x8") }

    transport.finish()
    #expect(try await run.value == .terminated(.inputEnded))
  }

  @Test("the end of the transport's events ends the run with inputEnded")
  func transportFinishEndsRun() async throws {
    let session = TerminalSession { WindowGroup { Text("bye") } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    await transport.recorder.changed.wait { transport.recorder.screenContains("bye") }
    transport.finish()
    #expect(try await run.value == .terminated(.inputEnded))
  }

  @Test("ctrl-C ends the run with userExit")
  func ctrlCEndsRun() async throws {
    let session = TerminalSession { WindowGroup { Text("exit me") } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    defer { transport.finish() }
    await transport.recorder.changed.wait { transport.recorder.screenContains("exit me") }
    transport.send("\u{03}")
    #expect(try await run.value == .terminated(.userExit(Self.ctrlC)))
  }

  @Test("cancelling the calling task ends the run and still writes the teardown")
  func cancellationEndsRun() async throws {
    let session = TerminalSession { WindowGroup { Text("cancel me") } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    defer { transport.finish() }
    await transport.recorder.changed.wait { transport.recorder.screenContains("cancel me") }
    run.cancel()
    #expect(try await run.value == .terminated(.inputEnded))
    #expect(transport.recorder.text.hasSuffix(TerminalEscapeSequences.exitAlternateScreen))
  }

  @Test("a failing transport write ends the run with a transport error")
  func writeFailureEndsRun() async throws {
    let session = TerminalSession { WindowGroup { CounterView() } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    defer { transport.finish() }
    await transport.recorder.changed.wait { transport.recorder.screenContains("count=0") }
    transport.recorder.failWrites()
    transport.send("\ta")
    do {
      _ = try await run.value
      Issue.record("Expected a transport error")
    } catch let error as TerminalSessionError {
      guard case .transport(let underlying) = error else {
        Issue.record("Expected .transport, got \(error)")
        return
      }
      #expect(underlying is FakeWriteError)
    }
  }

  @Test("a slow transport keeps at most one frame queued and catches up with the latest")
  func slowWriterSupersedesFrames() async throws {
    let session = TerminalSession { WindowGroup { CounterView() } }
    let transport = FakeTransport(gated: true)
    let run = start(session, on: transport)
    defer { transport.finish() }

    // The setup bytes and first frame are stuck in the first write.
    await transport.recorder.changed.wait { transport.recorder.pendingGatedWrites == 1 }
    let presses = 20
    transport.send("\t")
    for _ in 0..<presses {
      transport.send("a")
      try await Task.sleep(for: .milliseconds(5))
    }
    transport.recorder.openGate()
    await transport.recorder.changed.wait { transport.recorder.screenContains("count=\(presses)") }
    // Twenty frames went out in far fewer writes: queued frames were
    // replaced, not accumulated, and the recovery frame still drew the
    // latest state.
    #expect(transport.recorder.writes < presses / 2)

    transport.send("\u{03}")
    #expect(try await run.value == .terminated(.userExit(Self.ctrlC)))
  }

  @Test("the output queue holds at most one content frame")
  func outputQueueIsBounded() async throws {
    let queue = TransportOutputQueue()
    queue.enqueueControl("setup")
    queue.submitFrame(sequence: 1, output: "one")
    queue.submitFrame(sequence: 2, output: "two")
    queue.submitFrame(sequence: 3, output: "three")
    #expect(queue.queuedFrameCount == 1)
    #expect(queue.supersededFrameCount == 2)
    #expect(queue.reconcileBeforePlanning() == 0)
    #expect(queue.queuedFrameCount == 0)
    #expect(queue.supersededFrameCount == 3)
    queue.submitFrame(sequence: 4, output: "four")
    queue.close()

    let transport = FakeTransport()
    await queue.drain(into: transport)
    #expect(transport.recorder.text == "setupfour")
    #expect(queue.reconcileBeforePlanning() == 4)
  }

  @Test(
    "a window that asks for bounded rows is rejected before any output",
    arguments: [TerminalPlacement.bottom(rows: 3), .inline(rows: 3)])
  func boundedPlacementIsRejected(placement: TerminalPlacement) async throws {
    let session = TerminalSession {
      WindowGroup(id: "prompt") { Text("bounded") }.terminalPlacement(placement)
    }
    let transport = FakeTransport()
    defer { transport.finish() }
    do {
      _ = try await session.run(on: transport)
      Issue.record("Expected a placement error")
    } catch {
      guard case .runtime(let reason as TerminalPlacementError) = error else {
        Issue.record("Expected a placement error, got \(error)")
        return
      }
      #expect(reason.description.contains("prompt"))
    }
    #expect(transport.recorder.writes == 0)
  }

  @Test("a second concurrent run is rejected")
  func secondConcurrentRunIsRejected() async throws {
    let session = TerminalSession { WindowGroup { Text("only once") } }
    let transport = FakeTransport()
    let run = start(session, on: transport)
    defer { transport.finish() }
    await transport.recorder.changed.wait { transport.recorder.screenContains("only once") }

    let second = FakeTransport()
    do {
      _ = try await session.run(on: second)
      Issue.record("Expected alreadyRunning")
    } catch {
      guard case .alreadyRunning = error else {
        Issue.record("Expected alreadyRunning, got \(error)")
        return
      }
    }
    #expect(second.recorder.writes == 0)

    transport.finish()
    #expect(try await run.value == .terminated(.inputEnded))
  }

  @Test("SceneStorage survives a run that ended, and stays in its own session")
  func sceneStorageSurvivesRestart() async throws {
    let session = TerminalSession { WindowGroup { StoredCounter() } }
    let first = FakeTransport()
    let firstRun = start(session, on: first)
    await first.recorder.changed.wait { first.recorder.screenContains("stored=0 state=0") }
    first.send("\ta")
    await first.recorder.changed.wait { first.recorder.screenContains("stored=1 state=1") }
    first.finish()
    #expect(try await firstRun.value == .terminated(.inputEnded))

    let second = FakeTransport()
    let secondRun = start(session, on: second)
    defer { second.finish() }
    await second.recorder.changed.wait { second.recorder.screenContains("stored=1 state=0") }
    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))

    let other = FakeTransport()
    let otherRun = start(TerminalSession { WindowGroup { StoredCounter() } }, on: other)
    defer { other.finish() }
    await other.recorder.changed.wait { other.recorder.screenContains("stored=0 state=0") }
    other.finish()
    #expect(try await otherRun.value == .terminated(.inputEnded))
  }

  @Test("a frame interval of 0 or less is replaced by the default")
  func unusableFrameInterval() {
    #expect(SessionConfiguration(frameInterval: .zero).usableFrameInterval == .milliseconds(33))
    #expect(
      SessionConfiguration(frameInterval: .seconds(-1)).usableFrameInterval == .milliseconds(33)
    )
    #expect(
      SessionConfiguration(frameInterval: .milliseconds(5)).usableFrameInterval == .milliseconds(5)
    )
  }

  /// The session's scene state container and focus tracker outlive a run
  /// that terminated and serve the next one on a different transport. View
  /// `@State` lives in the run loop's view graph, which a terminated run
  /// shuts down; a dismissed run keeps it (TerminalSessionReattachTests).
  @Test("scene state and focus tracking survive two sequential runs of one session")
  func stateSurvivesSequentialRuns() async throws {
    let log = ActionLog()
    let session = TerminalSession { WindowGroup { TwoButtons(log: log) } }

    let first = FakeTransport()
    let firstRun = start(session, on: first)
    await first.recorder.changed.wait { first.recorder.screenContains("Second") }
    let sceneStateStore = try #require(session.sceneStateStore)
    let focusTracker = try #require(session.focusTracker)
    // Moving the focus redraws the focused button.
    let firstWrites = first.recorder.writes
    first.send("\t")
    await first.recorder.changed.wait { first.recorder.writes > firstWrites }
    #expect(focusTracker.currentFocusIdentity != nil)
    first.finish()
    #expect(try await firstRun.value == .terminated(.inputEnded))

    let second = FakeTransport()
    let secondRun = start(session, on: second)
    defer { second.finish() }
    await second.recorder.changed.wait { second.recorder.screenContains("Second") }
    #expect(session.sceneStateStore === sceneStateStore)
    #expect(session.focusTracker === focusTracker)
    let secondWrites = second.recorder.writes
    second.send("\t")
    await second.recorder.changed.wait { second.recorder.writes > secondWrites }
    #expect(focusTracker.currentFocusIdentity != nil)

    second.finish()
    #expect(try await secondRun.value == .terminated(.inputEnded))
  }

  @Test("a native transport runs on its own resources, adapted by the session's hook")
  func nativeTransportUsesAdaptedResources() async throws {
    let session = TerminalSession { WindowGroup { Text("native") } }
    let adapted = SessionTestCounter()
    session.adaptNativeResources = { resources in
      adapted.increment()
      return resources
    }
    let transport = FakeNativeTransport()
    let run = Task { @MainActor in try await session.run(on: transport) }
    await transport.presents.changed.wait { transport.presents.value > 0 }
    #expect(adapted.value == 1)
    transport.input.finish()
    #expect(try await run.value == .terminated(.inputEnded))
  }

  @Test("a scene without window groups fails to launch")
  func emptySceneFailsToLaunch() async throws {
    let session = TerminalSession { EmptyScene() }
    do {
      _ = try await session.run(on: FakeTransport())
      Issue.record("Expected a launch error")
    } catch {
      guard case .launch(.noScenes) = error else {
        Issue.record("Expected launch(.noScenes), got \(error)")
        return
      }
    }
  }
}

private struct UnsendableStyle: ButtonStyle {
  final class Storage { var label = "" }
  let storage = Storage()

  init(label: String) { storage.label = label }

  func makeBody(configuration: ButtonStyleConfiguration) -> some View { Text(storage.label) }
}

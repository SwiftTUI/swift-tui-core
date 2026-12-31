import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import Testing

/// Two live render sessions in one process must not see each other's state.
///
/// Each session is a `RunLoopTestHarness`: a real `RunLoop` with its own
/// renderer, frame scheduler, focus tracker and registries, presenting to its
/// own recording surface. Both harnesses use the same root identity and the
/// same view type, so any state keyed by identity in process-wide storage
/// would show up in the other session.
///
/// `RunLoopTestHarness` is main-actor bound, so the sessions here interleave on
/// the main actor: frame by frame in one task, and in lockstep from two child
/// tasks of a task group. `TwoSessionIsolationTests` runs sessions on different
/// actors at the same time.
@MainActor
@Suite("Concurrent session isolation", .serialized)
struct ConcurrentSessionIsolationTests {
  private static let size = CellSize(width: 24, height: 3)
  private static let increment = KeyPress(.character("+"))
  private static let animate = KeyPress(.character("g"))

  @Test("key presses interleaved across two sessions change only the session that got them")
  func interleavedInputStaysInItsSession() throws {
    let first = try RunLoopTestHarness(size: Self.size) { SessionProbeScene(name: "first") }
    defer { first.shutdown() }
    let second = try RunLoopTestHarness(size: Self.size) { SessionProbeScene(name: "second") }
    defer { second.shutdown() }

    #expect(first.lines.first == "first 0")
    #expect(second.lines.first == "second 0")

    // Alternate between the sessions, giving the first one three presses
    // and the second one a single press.
    let secondFramesBefore = second.frameCount
    try first.press(Self.increment)
    #expect(second.frameCount == secondFramesBefore)
    try second.press(Self.increment)
    try first.press(Self.increment)
    let secondFramesAfter = second.frameCount
    try first.press(Self.increment)
    #expect(second.frameCount == secondFramesAfter)

    #expect(first.lines.first == "first 3")
    #expect(second.lines.first == "second 1")

    // A frame rendered from outside the run loop re-evaluates the root and
    // must still read each session's own state.
    try first.render()
    try second.render()
    #expect(first.lines.first == "first 3")
    #expect(second.lines.first == "second 1")
  }

  @Test("an animation in one session arms no frame in the other")
  func animationStaysInItsSession() throws {
    let first = try RunLoopTestHarness(size: Self.size) { SessionProbeScene(name: "first") }
    defer { first.shutdown() }
    let second = try RunLoopTestHarness(size: Self.size) { SessionProbeScene(name: "second") }
    defer { second.shutdown() }

    try first.press(Self.animate)
    #expect(first.nextWake != nil)
    #expect(second.nextWake == nil)

    let secondFrames = second.frameCount
    var steps = 0
    while try first.advanceToNextWake() {
      steps += 1
      try #require(steps <= 64, "the animation in the first session must end")
      // The second session is idle while the first one animates.
      #expect(second.nextWake == nil)
    }
    #expect(steps > 0)
    #expect(second.frameCount == secondFrames)
    #expect(first.lines.dropFirst().first == SessionProbeScene.levelText(1), "\(first.lines)")
    #expect(second.lines.dropFirst().first == SessionProbeScene.levelText(0), "\(second.lines)")
  }

  @Test(
    "two sessions driven in lockstep from two child tasks stay independent",
    .timeLimit(.minutes(1))
  )
  func lockstepChildTasksStayIndependent() async throws {
    let turns = LockstepTurns()

    // Two child tasks, each building and driving its own session.
    async let first = Self.runLockstepSession(0, presses: 5, turns: turns)
    async let second = Self.runLockstepSession(1, presses: 3, turns: turns)
    let (firstLines, secondLines) = try await (first, second)

    #expect(firstLines.first == "session0 5")
    #expect(secondLines.first == "session1 3")
    // Both tasks took every turn, so their frames were interleaved.
    #expect(turns.completed == [Self.lockstepTurns, Self.lockstepTurns])
  }

  private static let lockstepTurns = 5

  /// Builds a session and takes `lockstepTurns` turns with it: a press while
  /// presses remain, then idle turns, rendering on every turn. After each
  /// turn it waits until the other session has taken the same turn, so the
  /// two sessions render alternately.
  private static func runLockstepSession(
    _ session: Int,
    presses: Int,
    turns: LockstepTurns
  ) async throws -> [String] {
    let name = "session\(session)"
    let harness = try RunLoopTestHarness(size: size) { SessionProbeScene(name: name) }
    defer { harness.shutdown() }
    for step in 0..<lockstepTurns {
      if step < presses {
        try harness.press(increment)
      }
      try harness.render()
      await turns.finish(step: step, of: session)
    }
    return harness.lines
  }
}

/// Lockstep turns for two tasks on the main actor: a task that has finished
/// step `n` waits until the other task has finished step `n` too.
@MainActor
private final class LockstepTurns {
  private(set) var completed = [0, 0]
  private let signal = MainActorConditionSignal()

  func finish(step: Int, of session: Int) async {
    completed[session] = step + 1
    signal.notify()
    let other = 1 - session
    await signal.wait { [unowned self] in self.completed[other] > step }
  }
}

/// A scene with a counter, a text that names its session, and an animated
/// level, each in `@State`.
@MainActor
private struct SessionProbeScene: @MainActor View {
  let name: String
  @State private var count = 0
  @State private var level = 0.0

  static func levelText(_ level: Double) -> String {
    "level \(Int((level * 100).rounded()))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("\(name) \(count)")
        .focusable()
        .onKeyPress(.character("+")) { _ in
          count += 1
          return .handled
        }
        .onKeyPress(.character("g")) { _ in
          withAnimation(.linear(duration: .milliseconds(200))) {
            level = 1
          }
          return .handled
        }
      SessionProbeLevel(level: level)
    }
    .frame(width: 24, height: 3, alignment: .topLeading)
  }
}

/// The animated level of a `SessionProbeScene`.
@MainActor
private struct SessionProbeLevel: @MainActor View, Animatable {
  var level: Double

  nonisolated var animatableData: Double {
    get { level }
    set { level = newValue }
  }

  var body: some View {
    Text(SessionProbeScene.levelText(level))
  }
}

import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import Testing

/// Exercise only the SPI a consumer imports. The registration acknowledgement
/// is the only suspension needed before a synchronous sequence of advances.
@MainActor
@Suite("Run-loop indicator clock", .timeLimit(.minutes(1)))
struct RunLoopIndicatorClockTests {
  @Test("one idle spinner schedules a bounded number of presentations")
  func idleSpinnerCost() async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 80, height: 24)) { Spinner() }
    defer { harness.shutdown() }
    try await harness.waitForIndicatorTasks()
    let initial = harness.frameCount
    let elapsed = try ContinuousClock().measure { _ = try harness.advance(by: .seconds(8)) }
    print(
      "Single spinner over 8 virtual seconds: \(harness.frameCount - initial) presentations in \(elapsed)"
    )
    #expect(harness.frameCount - initial == 100)
  }

  @Test("the progress band moves once at 120 ms and at every subsequent deadline")
  func progressCadence() async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 12, height: 1)) { ProgressView() }
    defer { harness.shutdown() }
    let first = harness.frame
    try await harness.waitForIndicatorTasks()
    #expect(harness.now == .zero)
    #expect(harness.nextWake?.offset == .milliseconds(120))
    #expect(harness.lines == ["████────────"])
    #expect(try harness.advance(by: .milliseconds(119)) == 0)
    #expect(harness.frame == first)
    for tick in 1...10 {
      #expect(try harness.advance(by: .milliseconds(tick == 1 ? 1 : 120)) == 1)
      let offset = tick <= 8 ? tick : 16 - tick
      let band =
        String(repeating: "─", count: offset) + "████"
        + String(repeating: "─", count: 8 - offset)
      #expect(harness.lines == [band])
      #expect(harness.now.offset == .milliseconds(120 * tick))
    }
  }

  @Test("spinner deadlines interleave with progress and coincident ticks present together")
  func independentClocks() async throws {
    let size = CellSize(width: 12, height: 2)
    let first = try RunLoopTestHarness(size: size) { TimedIndicators() }
    defer { first.shutdown() }
    let second = try RunLoopTestHarness(size: size) { TimedIndicators() }
    defer { second.shutdown() }
    try await first.waitForIndicatorTasks(2)
    try await second.waitForIndicatorTasks(2)
    let untouched = second.frame
    let count = second.frameCount
    #expect(first.lines == ["████────────", "A"])
    #expect(try first.advance(by: .milliseconds(79)) == 0)
    #expect(try first.advanceToNextWake())
    #expect(first.now.offset == .milliseconds(80))
    #expect(first.lines == ["████────────", "B"])
    // Progress at 120, spinner at 160 and both at 240.
    #expect(try first.advance(by: .milliseconds(160)) == 3)
    #expect(first.lines == ["──████──────", "D"])
    #expect(first.nextWake?.offset == .milliseconds(320))

    #expect(second.frame == untouched)
    #expect(second.frameCount == count)
    #expect(second.now == .zero)
    #expect(second.nextWake?.offset == .milliseconds(80))
    #expect(try second.advance(by: .milliseconds(120)) == 2)
    #expect(second.lines == ["─████───────", "B"])
    #expect(first.lines == ["──████──────", "D"])
  }

  @Test("removal cancels both deadlines on the input turn and remount rejoins the clock")
  func removalAndRemount() async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 12, height: 2)) { TimedIndicators() }
    defer { harness.shutdown() }
    try await harness.waitForIndicatorTasks(2)
    try harness.advance(by: .milliseconds(79))
    try harness.press(KeyPress(.character("t")))
    let removed = harness.frame
    #expect(harness.lines.first == "hidden")
    // Advance before either cancelled task has had another actor turn.
    #expect(harness.nextWake == nil)
    #expect(try harness.advance(by: .seconds(1)) == 0)
    #expect(harness.frame == removed)
    try harness.press(KeyPress(.character("t")))
    try await harness.waitForIndicatorTasks(2)
    // At 1,079 ms, the spinner is on frame 13 and the pulse on frame 8.
    #expect(harness.lines == ["────────████", "B"])
    #expect(try harness.advance(by: .milliseconds(1)) == 1)
    #expect(try harness.advance(by: .milliseconds(40)) == 1)
    #expect(harness.lines == ["───────████─", "C"])
    harness.shutdown()
    #expect(harness.nextWake == nil)
  }

  @Test("switching to reduced motion retires both timers and keeps both indicators visible")
  func reducedMotion() async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 12, height: 2)) { TimedIndicators() }
    defer { harness.shutdown() }
    try await harness.waitForIndicatorTasks(2)
    try harness.advance(by: .milliseconds(120))
    #expect(harness.lines == ["─████───────", "B"])

    try harness.press(KeyPress(.character("m")))
    // The band disappears, leaving the static track above the working mark.
    #expect(harness.lines == ["────────────", "●"])
    let frame = harness.frame
    #expect(harness.nextWake == nil)
    #expect(try harness.advance(by: .seconds(1)) == 0)
    #expect(harness.frame == frame)
  }

  @Test("a spinner mounted between deadlines immediately shares its sibling's frame")
  func staggeredAppearances() async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 6, height: 1)) { StaggeredSpinners() }
    defer { harness.shutdown() }
    try await harness.waitForIndicatorTasks()
    try harness.advance(by: .milliseconds(195))
    try harness.press(KeyPress(.character("t")))
    try await harness.waitForIndicatorTasks(2)
    #expect(harness.lines == ["⠹⠹"])
    for _ in 0..<14 {
      #expect(try harness.advanceToNextWake())
      let line = try #require(harness.lines.first)
      #expect(line.count == 2 && line.first == line.last)
    }
  }

  @Test("a pending registration wait ends on cancellation or shutdown", arguments: [false, true])
  func registrationWait(shutdown: Bool) async throws {
    let harness = try RunLoopTestHarness(size: .init(width: 12, height: 1)) { Text("idle") }
    defer { harness.shutdown() }
    let started = AsyncEvent()
    let waiter = Task { @MainActor in
      started.fire()
      try await harness.waitForIndicatorTasks()
    }
    await started.wait()
    if shutdown {
      harness.shutdown()
      await #expect(throws: (any Error).self) { try await waiter.value }
    } else {
      waiter.cancel()
      await #expect(throws: CancellationError.self) { try await waiter.value }
    }
    #expect(harness.now == .zero)
  }

  @Test("the indicator clock leaves an application task on its own wait")
  func applicationTask() async throws {
    let started = AsyncEvent()
    let resume = AsyncEvent()
    let ended = AsyncEvent()
    let witness = ApplicationTaskWitness()
    let harness = try RunLoopTestHarness(size: .init(width: 12, height: 1)) {
      ProgressView().task {
        started.fire()
        await resume.wait()
        witness.finished = true
        ended.fire()
      }
    }
    defer { harness.shutdown() }
    await started.wait()
    try await harness.waitForIndicatorTasks()
    #expect(try harness.advance(by: .milliseconds(360)) == 3)
    #expect(harness.lines == ["───████─────"])
    #expect(!witness.finished)
    resume.fire()
    await ended.wait()
    #expect(witness.finished)
  }
}

@MainActor
private final class ApplicationTaskWitness {
  var finished = false
}

private struct TimedIndicators: View {
  @State private var visible = true
  @State private var reduced = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if visible {
        ProgressView()
        Spinner().spinnerStyle(
          GlyphSpinnerStyle(activeFrames: ["A", "B", "C", "D"], interval: .milliseconds(80)))
      } else {
        Text("hidden")
      }
    }
    .focusable()
    .onKeyPress(.character("t")) { _ in
      visible.toggle()
      return .handled
    }
    .onKeyPress(.character("m")) { _ in
      reduced.toggle()
      return .handled
    }
    .environment(\.accessibilityPreferences.reduceMotion, reduced)
    .frame(width: 12, height: 2, alignment: .topLeading)
  }
}

private struct StaggeredSpinners: View {
  @State private var show = false
  var body: some View {
    HStack(spacing: 0) {
      Spinner()
      if show { Spinner() }
    }
    .focusable()
    .onKeyPress(.character("t")) { _ in
      show.toggle()
      return .handled
    }
  }
}

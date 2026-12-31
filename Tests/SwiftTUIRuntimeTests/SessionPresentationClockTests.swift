#if canImport(Darwin) || canImport(Glibc)
  @_spi(Testing) import SwiftTUITestSupport
  import Synchronization
  import Testing

  @_spi(Testing) @testable import SwiftTUICore
  @_spi(Launch) @testable import SwiftTUIRuntime
  @testable import SwiftTUIViews

  /// Generous: under a broad parallel filter the process can stall for ~12 s
  /// (seen on the base commit too, in the Animation suites), and these waits
  /// gate on progress, not on timing.

  /// The injectable session clock and the event pump's structured loops.
  @MainActor
  @Suite(.serialized, .timeLimit(.minutes(1)))
  struct SessionPresentationClockTests {
    // MARK: Session clock

    @Test("a manual clock steps a linear animation one frame interval at a time")
    func manualClockStepsAnimation() async throws {
      let clock = ManualClock()
      let session = TerminalSession(
        configuration: SessionConfiguration(clock: clock, frameInterval: .milliseconds(30))
      ) {
        WindowGroup { SlidingMarker() }
      }
      let transport = FakeTransport(size: CellSize(width: 20, height: 3))
      let run = Task { @MainActor in try await session.run(on: transport) }
      defer { transport.finish() }

      await transport.recorder.changed.wait { markerColumn(transport) == 0 }
      transport.send("\ta")
      // 300 ms over 10 cells, on a 30 ms frame interval: the animation needs
      // exactly ten clock steps, and no frame happens without one.
      await clock.waitForSleepers(1)
      let idleWrites = transport.recorder.writes
      try await Task.sleep(for: .milliseconds(100))
      #expect(transport.recorder.writes == idleWrites, "a frame ran without a clock step")
      var columns: [Int] = []
      for step in 1...10 {
        clock.advance(by: .milliseconds(30))
        if step < 10 {
          // The step's frame ran and armed the next tick on the manual clock.
          await clock.waitForSleepers(1)
          columns.append(markerColumn(transport) ?? -1)
        } else {
          await transport.recorder.changed.wait { markerColumn(transport) == 10 }
          columns.append(10)
        }
      }
      #expect(columns.dropLast().allSatisfy { (0..<10).contains($0) }, "\(columns)")
      #expect(columns == columns.sorted(), "\(columns)")
      #expect(Set(columns).count >= 5, "the marker stepped: \(columns)")
      // Nothing is pending after the animation's end: no frame without a step.
      let writes = transport.recorder.writes
      clock.advance(by: .milliseconds(300))
      try await Task.sleep(for: .milliseconds(50))
      #expect(transport.recorder.writes == writes)
      #expect(markerColumn(transport) == 10)

      transport.finish()
      _ = try await run.value
    }

    @Test("the session clock maps onto the run loop's instant domain")
    func sessionClockMapsManualClock() async throws {
      let clock = ManualClock()
      let sessionClock = SessionClock(clock)
      let start = sessionClock.now()
      clock.advance(by: .milliseconds(120))
      #expect(start.duration(to: sessionClock.now()) == .milliseconds(120))
      let woke = Mutex(false)
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          try await sessionClock.sleep(until: start.advanced(by: .milliseconds(200)))
          woke.withLock { $0 = true }
        }
        await clock.waitForSleepers(1)
        #expect(!woke.withLock { $0 })
        clock.advance(by: .milliseconds(80))
        try await group.waitForAll()
      }
      #expect(woke.withLock { $0 })
    }

    // MARK: Event pump child tasks

    @Test("the event pump's loops are child tasks: they end with the body and deliver until then")
    func eventPumpLoopsAreStructured() async throws {
      let input = InjectedTerminalInputReader()
      let signals = InProcessSignalReader()
      let runLoop = RunLoop<Int, Text>(
        rootIdentity: Identity(components: [.named("pump")]),
        renderer: DefaultRenderer(),
        host: FrameRecordingTerminalHost(surfaceSize: .init(width: 4, height: 1)),
        terminalInputReader: input,
        signalReader: signals,
        sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: []),
        focusTracker: FocusTracker(invalidationIdentities: []),
        viewBuilder: { _, _ in Text("x") }
      )
      let deadlineFired = try await runLoop.withEventPump { pump in
        input.send(.key(.character("q")))
        signals.send(.terminate)
        var iterator = pump.stream.makeAsyncIterator()
        var events: [RuntimeEvent] = []
        while events.count < 2, await iterator.next() != nil {
          // One wake can stand for several batches.
          while case let batch = pump.drainEvents(), !batch.isEmpty {
            events += batch
          }
        }
        #expect(events.contains { $0.input != nil })
        #expect(events.contains { if case .signal = $0.payload { true } else { false } })
        // Copy-loop arrivals are marked as having crossed an executor.
        #expect(events.allSatisfy { $0.input == nil || $0.arrival?.crossedExecutor == true })
        // The deadline sleeper is running too.
        pump.scheduleDeadlineWake(runLoop.sessionClock.now().advanced(by: .milliseconds(5)))
        return await iterator.next() != nil
      }
      #expect(deadlineFired)
      // Returning means every loop was cancelled and awaited; the readers'
      // streams are no longer iterated, so a late send is dropped silently.
      input.send(.key(.character("z")))
    }
  }

    private func markerColumn(_ transport: FakeTransport) -> Int? {
    for line in transport.recorder.screenLines {
      if let index = line.firstIndex(of: "X") {
        return line.distance(from: line.startIndex, to: index)
      }
    }
    return nil
  }

  @MainActor
  private struct SlidingMarker: @MainActor View {
    @State private var moved = false

    var body: some View {
      Text("X")
        .offset(x: moved ? 10 : 0, y: 0)
        .focusable()
        .onKeyPress(.character("a")) { _ in
          withAnimation(.linear(duration: .milliseconds(300))) { moved = true }
          return .handled
        }
    }
  }

  private func surface(_ line: String) -> RasterSurface {
    RasterSurface(size: .init(width: line.count, height: 1), lines: [line])
  }

  /// Records writes into a one-line screen model; the first write blocks on
  /// `gate` until released when `blocks` is set.
  private final class SlowRecordingController: TerminalControlling {
    let gate: BlockingWriteGate
    let writes = Mutex<[String]>([])
    let screen = Mutex("")

    init(blocks: Bool = true) {
      gate = BlockingWriteGate(arms: blocks)
    }

    func isATTY(_: Int32) -> Bool { true }
    func windowSize(of _: Int32) throws -> CellSize { .init(width: 8, height: 1) }
    func enterRawMode(input _: Int32, output _: Int32) throws -> TerminalModeSnapshot { .init() }
    func restore(_: TerminalModeSnapshot, input _: Int32, output _: Int32) throws {}
    func read(from _: Int32, maxBytes _: Int, timeoutMilliseconds _: Int) throws -> [UInt8] { [] }

    func write(_ output: String, to _: Int32) throws {
      gate.enterBlockingSection()
      writes.withLock { $0.append(output) }
      screen.withLock { Self.apply(output, to: &$0) }
    }

    /// Applies `ESC[2J`, `ESC[1;<col>H` and printable text to one line.
    private static func apply(_ output: String, to line: inout String) {
      var cells = Array(line + String(repeating: " ", count: max(0, 8 - line.count)))
      var column = 0
      var scalars = Array(output.unicodeScalars)[...]
      while let scalar = scalars.popFirst() {
        if scalar == "\u{1B}" {
          var sequence = ""
          while let next = scalars.popFirst() {
            sequence.unicodeScalars.append(next)
            if next.properties.isAlphabetic { break }
          }
          if sequence == "[2J" {
            cells = Array(repeating: " ", count: 8)
          } else if sequence.hasSuffix("H"), let semicolon = sequence.firstIndex(of: ";"),
            let col = Int(sequence[sequence.index(after: semicolon)...].dropLast())
          {
            column = col - 1
          }
          continue
        }
        if column < cells.count { cells[column] = Character(scalar) }
        column += 1
      }
      line = String(cells).trimmingTrailingSpaces()
    }
  }

  extension String {
    fileprivate func trimmingTrailingSpaces() -> String {
      var copy = self
      while copy.last == " " { copy.removeLast() }
      return copy
    }
  }
#endif

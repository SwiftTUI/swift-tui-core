@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

// Two concurrent sessions.
//
// Two `TerminalSession`s, each created and run on its own actor or dedicated
// executor over a `StreamTransport`, render frames and process input
// independently. Run under ThreadSanitizer with:
//
//   swiftly run swift test --sanitize=thread --filter TwoSessionIsolationTests
//
// The transport double (`FakeTransportRecorder`) lives in
// TerminalSessionTests.swift.

private struct IsolatedCounterView: View {
  let label: String
  @State private var count = 0

  var body: some View {
    Text("\(label) count=\(count)")
      .focusable()
      .onKeyPress(.character("a")) { _ in
        count += 1
        return .handled
      }
  }
}

/// Runs off the caller's actor, so that the caller resumes after a hop.
@concurrent private func leaveTheActor() async {}

private struct CooperativeTaskProbeView: View {
  @State private var status = "waiting"

  var body: some View {
    Text(status)
      .task {
        await leaveTheActor()
        status = "cooperative-task-ok"
      }
  }
}

#if !canImport(WASILibc) && !canImport(ucrt)
  private struct DedicatedThreadProbeApp: App, SendableMetatype {
    static let executor = DedicatedThreadExecutor(name: "isolated-app-test")
    var body: some Scene {
      WindowGroup {
        Text(DedicatedThreadProbeApp.executor.isCurrentThread ? "on-dedicated" : "wrong-thread")
      }
    }
  }

  private struct DedicatedThreadTaskProbeApp: App, SendableMetatype {
    static let executor = DedicatedThreadExecutor(name: "isolated-app-task-test")
    var body: some Scene {
      WindowGroup {
        DedicatedThreadTaskProbeView()
      }
    }
  }

  private struct DedicatedThreadTaskProbeView: View {
    @State private var status = "waiting"

    var body: some View {
      Text(status)
        .task {
          status =
            DedicatedThreadTaskProbeApp.executor.isCurrentThread
            ? "task-on-dedicated" : "task-wrong-thread"
        }
    }
  }
#endif

private func sendKeys(_ text: String, to input: StreamTransport.Input) async {
  await input.send(.input(Array(text.utf8)))
}

@Suite(.serialized, .timeLimit(.minutes(3)))
struct TwoSessionIsolationTests {
  actor SessionHost {
    /// Creates and runs one session on this actor; returns the final screen.
    func runSession(label: String, presses: Int) async throws -> [String] {
      let size = CellSize(width: 30, height: 4)
      let recorder = FakeTransportRecorder(size: size, gated: false)
      let (transport, input) = StreamTransport.makeStream(
        initialSize: size,
        capabilities: .previewASCII,
        write: { bytes in try await recorder.write(bytes) }
      )
      let session = TerminalSession { WindowGroup { IsolatedCounterView(label: label) } }

      async let driven: Void = {
        await recorder.changed.wait { recorder.screenContains("\(label) count=0") }
        await sendKeys("\t" + String(repeating: "a", count: presses), to: input)
        await recorder.changed.wait { recorder.screenContains("\(label) count=\(presses)") }
        input.finish()
      }()
      let exit = try await session.run(on: transport)
      await driven
      #expect(exit == .terminated(.inputEnded))
      return recorder.screenLines
    }
  }

  @Test("two sessions on two actors render and handle input independently")
  func twoActorsRunIndependently() async throws {
    let hostA = SessionHost()
    let hostB = SessionHost()
    async let screenA = hostA.runSession(label: "A", presses: 2)
    async let screenB = hostB.runSession(label: "B", presses: 3)
    let (a, b) = try await (screenA, screenB)
    #expect(a.contains { $0.contains("A count=2") })
    #expect(b.contains { $0.contains("B count=3") })
    #expect(!a.contains { $0.contains("B count") })
    #expect(!b.contains { $0.contains("A count") })
  }

  #if !canImport(WASILibc) && !canImport(ucrt)
    @Test("two sessions on two dedicated executors run concurrently off the main actor")
    func twoDedicatedExecutorsRunConcurrently() async throws {
      let executorA = DedicatedThreadExecutor(name: "session-A")
      let executorB = DedicatedThreadExecutor(name: "session-B")

      actor DedicatedHost {
        private let executor: DedicatedThreadExecutor
        init(_ executor: DedicatedThreadExecutor) { self.executor = executor }
        nonisolated var unownedExecutor: UnownedSerialExecutor {
          unsafe executor.asUnownedSerialExecutor()
        }

        func runSession(label: String, presses: Int) async throws -> (
          lines: [String], onThread: Bool
        ) {
          let onThread = executor.isCurrentThread
          let size = CellSize(width: 30, height: 4)
          let recorder = FakeTransportRecorder(size: size, gated: false)
          let (transport, input) = StreamTransport.makeStream(
            initialSize: size,
            capabilities: .previewASCII,
            write: { bytes in try await recorder.write(bytes) }
          )
          let session = TerminalSession { WindowGroup { IsolatedCounterView(label: label) } }

          async let driven: Void = {
            await recorder.changed.wait { recorder.screenContains("\(label) count=0") }
            await sendKeys("\t" + String(repeating: "a", count: presses), to: input)
            await recorder.changed.wait { recorder.screenContains("\(label) count=\(presses)") }
            input.finish()
          }()
          let exit = try await session.run(on: transport)
          await driven
          #expect(exit == .terminated(.inputEnded))
          return (recorder.screenLines, onThread)
        }
      }

      let hostA = DedicatedHost(executorA)
      let hostB = DedicatedHost(executorB)
      async let resultA = withTaskExecutorPreference(executorA) {
        try await hostA.runSession(label: "DA", presses: 2)
      }
      async let resultB = withTaskExecutorPreference(executorB) {
        try await hostB.runSession(label: "DB", presses: 3)
      }
      let (a, b) = try await (resultA, resultB)
      #expect(a.onThread)
      #expect(b.onThread)
      #expect(a.lines.contains { $0.contains("DA count=2") })
      #expect(b.lines.contains { $0.contains("DB count=3") })
      #expect(!a.lines.contains { $0.contains("DB count") })
      #expect(!b.lines.contains { $0.contains("DA count") })
    }

    @Test("App.run(on:) runs its scene tree on the declared executor")
    func appRunOnDeclaredExecutor() async throws {
      let size = CellSize(width: 30, height: 4)
      let recorder = FakeTransportRecorder(size: size, gated: false)
      let (transport, input) = StreamTransport.makeStream(
        initialSize: size,
        capabilities: .previewASCII,
        write: { bytes in try await recorder.write(bytes) }
      )
      async let driven: Void = {
        await recorder.changed.wait { recorder.screenContains("on-dedicated") }
        input.finish()
      }()
      let exit = try await DedicatedThreadProbeApp.run(
        on: DedicatedThreadProbeApp.executor,
        transport: transport
      )
      await driven
      #expect(exit == .terminated(.inputEnded))
      #expect(recorder.screenContains("on-dedicated"))
    }

    @Test("App.run(on:) runs .task bodies on the declared executor")
    func appRunTaskOnDeclaredExecutor() async throws {
      let size = CellSize(width: 30, height: 4)
      let recorder = FakeTransportRecorder(size: size, gated: false)
      let (transport, input) = StreamTransport.makeStream(
        initialSize: size,
        capabilities: .previewASCII,
        write: { bytes in try await recorder.write(bytes) }
      )
      async let driven: Void = {
        await recorder.changed.wait { recorder.screenContains("task-on-dedicated") }
        input.finish()
      }()
      let exit = try await DedicatedThreadTaskProbeApp.run(
        on: DedicatedThreadTaskProbeApp.executor,
        transport: transport
      )
      await driven
      #expect(exit == .terminated(.inputEnded))
      #expect(recorder.screenContains("task-on-dedicated"))
    }
  #endif

  @Test("unpinned cooperative-pool actor runs .task bodies via session @TaskLocal")
  func cooperativePoolActorRunsTaskWithoutDedicatedExecutor() async throws {
    actor CooperativeHost {
      func run() async throws -> [String] {
        let size = CellSize(width: 30, height: 4)
        let recorder = FakeTransportRecorder(size: size, gated: false)
        let (transport, input) = StreamTransport.makeStream(
          initialSize: size,
          capabilities: .previewASCII,
          write: { bytes in try await recorder.write(bytes) }
        )
        let session = TerminalSession {
          WindowGroup { CooperativeTaskProbeView() }
        }
        async let driven: Void = {
          await recorder.changed.wait { recorder.screenContains("cooperative-task-ok") }
          input.finish()
        }()
        let exit = try await session.run(on: transport)
        await driven
        #expect(exit == .terminated(.inputEnded))
        return recorder.screenLines
      }
    }

    let lines = try await CooperativeHost().run()
    #expect(lines.contains { $0.contains("cooperative-task-ok") })
  }
}

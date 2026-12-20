// Excluded from Windows builds (Windows plan, Stage 6 item 3): exercises a
// POSIX-only subsystem whose modules build empty (or not at all) on Windows.
#if !os(Windows)

  @_spi(Launch) import SwiftTUIRuntime
  @_spi(Launch) import SwiftTUIRuntime
  import SwiftTUIPlatformIO
  import Synchronization
  import Testing

  @_spi(Launch) @testable import SwiftTUITerminalHost

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #endif

  #if canImport(SwiftTUIVendorUnixSignals)
    import SwiftTUIVendorUnixSignals
  #endif

  @Suite
  @MainActor
  struct SignalReaderArmingTests {
    @Test("STUI-453: framework signals preserve legacy typed-array compatibility")
    func frameworkOwnedSignalCompatibility() {
      let legacySignals: [UnixSignal] = [.sigint, .sigterm, .sigwinch]
      let ownedSignals: [TerminalSignal] = legacySignals
      #expect(ownedSignals.map(\.rawValue) == [SIGINT, SIGTERM, SIGWINCH])
      #expect(ownedSignals.map(\.description) == ["SIGINT", "SIGTERM", "SIGWINCH"])
      #expect(String(reflecting: UnixSignal.self) == "SwiftTUIPlatformIO.TerminalSignal")
      _ = SignalReader(signals: legacySignals)
      _ = SignalReader(signals: ownedSignals)
    }

    #if canImport(SwiftTUIVendorUnixSignals) && canImport(Darwin)
      /// A signal delivered after arming but before the run loop starts
      /// consuming events must be buffered, not dropped: arming registers the
      /// kqueue sources with the kernel before returning. SIGCONT is used
      /// because no other suite traps it and its default disposition is
      /// harmless if a raise ever leaks.
      @Test(.timeLimit(.minutes(1)))
      func armedReaderBuffersSignalRaisedBeforeConsumption() async {
        let reader = SignalReader(signals: [.sigcont])
        await reader.armSignalSources()
        kill(getpid(), UnixSignal.sigcont.rawValue)  // ignore-unacceptable-language

        var caught: String?
        for await name in reader.events() {
          caught = name
          break
        }
        #expect(caught == "SIGCONT")
      }
    #endif

    @Test(
      "Closing a terminal joins its typed signal forwarders even with the consumer alive",
      .timeLimit(.minutes(1)))
    func joinSignalForwarders() async throws {
      let reader = PendingSignalReader()
      defer { reader.pending.continuation.finish() }
      let endpoint = SharedSceneEndpoint(
        descriptor: .init(id: "terminal", title: nil, isDefault: true),
        resources: SceneSessionResources(
          host: MetricsOnlyHost(), terminalInputReader: EmptyTerminalInputReader(),
          signalReader: reader),
        isPrimary: true)
      let signals = try #require(endpoint.resources.signalReader?.runtimeSignals())
      var started = reader.started.stream.makeAsyncIterator()
      _ = await started.next()
      endpoint.stop()
      await endpoint.join()
      #expect(reader.cancelled.withLock { $0 })
      var consumer = signals.makeAsyncIterator()
      #expect(await consumer.next() == nil)
    }

    @Test("Primary scene arms signal sources before the session runs")
    func primarySceneArmsSignalSourcesBeforeSessionRuns() async throws {
      let selection = collectWindowSceneSelections(
        from: WindowGroup("Primary", id: WindowIdentifier("primary")) {
          Text("Primary")
        }
      )[0]

      let reader = ArmRecordingSignalReader()
      let armedWhenSessionRan = Mutex<Bool?>(nil)
      let supervisor = try TerminalSceneSupervisor(
        selection: selection,
        isPrimary: true,
        resources: SceneSessionResources(
          host: MetricsOnlyHost(),
          terminalInputReader: EmptyTerminalInputReader(),
          signalReader: reader
        ),
        sessionRunner: { _, _ in
          armedWhenSessionRan.withLock { $0 = reader.isArmed }
          return RunLoopResult(
            finalState: SceneSessionState(),
            acquiredFrames: 0,
            exitReason: .inputEnded
          )
        }
      )

      _ = try await supervisor.run(sessionName: "signal-arming")
      #expect(armedWhenSessionRan.withLock { $0 } == true)
    }

    /// The launch path must tolerate a `nil` signal reader (Stage 2.2 of the
    /// Windows plan): on Windows there is no SIGINT/SIGTERM/SIGWINCH source at
    /// all, so `defaultSignalReader()` returns `nil` and a primary scene has to
    /// launch and complete without one.
    @Test("Primary scene launches and completes with a nil signal reader")
    func primarySceneToleratesNilSignalReader() async throws {
      let selection = collectWindowSceneSelections(
        from: WindowGroup("Primary", id: WindowIdentifier("primary")) {
          Text("Primary")
        }
      )[0]

      let sessionRan = Mutex<Bool>(false)
      let supervisor = try TerminalSceneSupervisor(
        selection: selection,
        isPrimary: true,
        resources: SceneSessionResources(
          host: MetricsOnlyHost(),
          terminalInputReader: EmptyTerminalInputReader(),
          signalReader: nil
        ),
        sessionRunner: { _, _ in
          sessionRan.withLock { $0 = true }
          return RunLoopResult(
            finalState: SceneSessionState(),
            acquiredFrames: 0,
            exitReason: .inputEnded
          )
        }
      )

      let result = try await supervisor.run(sessionName: "nil-signal-reader")
      #expect(sessionRan.withLock { $0 } == true)
      #expect(result.exitReason == .inputEnded)
    }
  }

  private final class PendingSignalReader: SignalReading, Sendable {
    let started = AsyncStream<Void>.makeStream()
    let pending = AsyncStream<RuntimeSignal>.makeStream()
    let cancelled = Mutex(false)

    func events() -> AsyncStream<String> {
      Issue.record("The endpoint should use the typed signal stream")
      started.continuation.finish()
      return AsyncStream { $0.finish() }
    }

    func runtimeSignals() -> AsyncStream<RuntimeSignal> {
      AsyncStream(unfolding: { [self] in
        var iterator = pending.stream.makeAsyncIterator()
        started.continuation.yield()
        let next = await iterator.next()
        // Cancellation can only finish this read once the main actor yields.
        await MainActor.run { cancelled.withLock { $0 = Task.isCancelled } }
        return next
      })
    }
  }

  private final class ArmRecordingSignalReader: SignalReading, SignalSourceArming, Sendable {
    private let armed = Mutex<Bool>(false)

    var isArmed: Bool {
      armed.withLock { $0 }
    }

    func armSignalSources() async {
      armed.withLock { $0 = true }
    }

    func events() -> AsyncStream<String> {
      AsyncStream { continuation in
        continuation.finish()
      }
    }
  }

  private final class MetricsOnlyHost: HostMetricsProvider {
    let surfaceSize = CellSize(width: 40, height: 12)
    let theme: Theme? = nil
    let pointerInputCapabilities = PointerInputCapabilities()
  }

  private final class EmptyTerminalInputReader: TerminalInputReading {
    func inputEvents() -> AsyncStream<InputEvent> {
      AsyncStream { continuation in
        continuation.finish()
      }
    }
  }

#endif

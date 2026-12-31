#if canImport(Darwin) || canImport(Glibc) || canImport(Android)
  @_spi(Testing) import SwiftTUITestSupport
  import Synchronization
  import Testing

  @testable import SwiftTUICore
  @_spi(Launch) @testable import SwiftTUIRuntime

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Android)
    import Android
  #endif

  @Suite
  struct StandardIOTransportTests {
    /// A controller with a settable window size that records writes and raw
    /// mode transitions. Reads go to the real descriptor (the transport reads
    /// POSIX descriptors directly).
    private final class FakeController: TerminalControlling {
      struct State {
        var size: CellSize?
        var writes: [[UInt8]] = []
        var rawModeEntries = 0
        var restores = 0
      }
      let state: Mutex<State>

      init(size: CellSize?) {
        state = Mutex(State(size: size))
      }

      func setSize(_ size: CellSize?) {
        state.withLock { $0.size = size }
      }

      func isATTY(_: Int32) -> Bool { false }

      func windowSize(of _: Int32) throws -> CellSize {
        guard let size = state.withLock({ $0.size }) else {
          throw TerminalHostError.failedToReadWindowSize(errno: ENOTTY)
        }
        return size
      }

      func enterRawMode(input _: Int32, output _: Int32) throws -> TerminalModeSnapshot {
        state.withLock { $0.rawModeEntries += 1 }
        return TerminalModeSnapshot()
      }

      func restore(_: TerminalModeSnapshot, input _: Int32, output _: Int32) throws {
        state.withLock { $0.restores += 1 }
      }

      func write(_ output: String, to _: Int32) throws {
        state.withLock { $0.writes.append(Array(output.utf8)) }
      }

      func write(bytes: [UInt8], to _: Int32) throws {
        state.withLock { $0.writes.append(bytes) }
      }

      func read(from _: Int32, maxBytes _: Int, timeoutMilliseconds _: Int) throws -> [UInt8] {
        []
      }
    }

    /// An open pipe; `close()` is idempotent.
    private final class Pipe: Sendable {
      let readEnd: Int32
      let writeEnd: Int32
      private let closed = Mutex<(read: Bool, write: Bool)>((false, false))

      init() throws {
        var descriptors: [Int32] = [-1, -1]
        guard openTestPipe(&descriptors) == 0 else {
          throw TerminalHostError.failedToReadAttributes(errno: errno)
        }
        readEnd = descriptors[0]
        writeEnd = descriptors[1]
      }

      func send(_ bytes: [UInt8]) {
        let written = bytes.withUnsafeBytes { raw in
          unsafe Self.platformWrite(writeEnd, raw.baseAddress, raw.count)
        }
        #expect(written == bytes.count)
      }

      func readAvailable(_ count: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let read = buffer.withUnsafeMutableBytes { raw in
          unsafe Self.platformRead(readEnd, raw.baseAddress, count)
        }
        return read > 0 ? Array(buffer.prefix(read)) : []
      }

      func closeWriteEnd() {
        let shouldClose = closed.withLock { state -> Bool in
          defer { state.write = true }
          return !state.write
        }
        if shouldClose { closeTestDescriptor(writeEnd) }
      }

      func close() {
        closeWriteEnd()
        let shouldClose = closed.withLock { state -> Bool in
          defer { state.read = true }
          return !state.read
        }
        if shouldClose { closeTestDescriptor(readEnd) }
      }

      private static func platformWrite(
        _ descriptor: Int32,
        _ buffer: UnsafeRawPointer?,
        _ count: Int
      ) -> Int {
        #if canImport(Darwin)
          unsafe Darwin.write(descriptor, buffer, count)
        #elseif canImport(Glibc)
          unsafe Glibc.write(descriptor, buffer, count)
        #else
          unsafe Android.write(descriptor, buffer, count)
        #endif
      }

      private static func platformRead(
        _ descriptor: Int32,
        _ buffer: UnsafeMutableRawPointer?,
        _ count: Int
      ) -> Int {
        #if canImport(Darwin)
          unsafe Darwin.read(descriptor, buffer, count)
        #elseif canImport(Glibc)
          unsafe Glibc.read(descriptor, buffer, count)
        #else
          unsafe Android.read(descriptor, buffer, count)
        #endif
      }
    }

    private static func makeTransport(
      input: Pipe,
      outputFileDescriptor: Int32 = 1,
      controller: FakeController,
      signalReaderFactory: StandardIOTransport.SignalReaderFactory? = nil
    ) -> StandardIOTransport {
      StandardIOTransport(
        capabilities: .ansi256,
        inputFileDescriptor: input.readEnd,
        outputFileDescriptor: outputFileDescriptor,
        fallbackSize: CellSize(width: 70, height: 20),
        controller: controller,
        signalReaderFactory: signalReaderFactory
      )
    }

    @Test("initial size comes from the output terminal, with a fallback for non-terminals")
    func initialSize() throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let controller = FakeController(size: CellSize(width: 132, height: 43))
      let transport = Self.makeTransport(input: pipe, controller: controller)
      #expect(transport.initialSize == CellSize(width: 132, height: 43))
      #expect(transport.capabilities == .ansi256)
      controller.setSize(nil)
      #expect(transport.initialSize == CellSize(width: 70, height: 20))
    }

    @Test("the public initializer targets standard input and output")
    func publicInitializerUsesStandardDescriptors() {
      let transport = StandardIOTransport(capabilities: .trueColor)
      #expect(transport.capabilities == .trueColor)
      #expect(transport.inputFileDescriptor == 0)
      #expect(transport.outputFileDescriptor == 1)
      #expect(transport.signalReaderFactory == nil)
      #expect(transport.initialSize.width > 0)
    }

    @Test("events() yields input bytes and ends at end of input")
    func eventsReadInputUntilEndOfInput() async throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let controller = FakeController(size: nil)
      let transport = Self.makeTransport(input: pipe, controller: controller)

      pipe.send([0x68, 0x69, 0x1B, 0x5B, 0x49])
      pipe.closeWriteEnd()

      var received: [UInt8] = []
      for await event in transport.events() {
        guard case .input(let bytes) = event else {
          Issue.record("unexpected event \(event)")
          continue
        }
        received += bytes
      }
      // Focus reports (CSI I) stay raw input bytes for the session's parser.
      #expect(received == [0x68, 0x69, 0x1B, 0x5B, 0x49])
    }

    @Test("events() reports a window-size change as resize before further input")
    func eventsReportResize() async throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let controller = FakeController(size: CellSize(width: 80, height: 24))
      let transport = Self.makeTransport(input: pipe, controller: controller)

      var iterator = transport.events().makeAsyncIterator()
      controller.setSize(CellSize(width: 100, height: 50))
      pipe.send([0x71])
      #expect(
        await iterator.next(isolation: #isolation) == .resize(CellSize(width: 100, height: 50))
      )
      #expect(await iterator.next(isolation: #isolation) == .input([0x71]))

      // An unchanged size is not reported again; a later change is.
      controller.setSize(CellSize(width: 90, height: 30))
      #expect(
        await iterator.next(isolation: #isolation) == .resize(CellSize(width: 90, height: 30))
      )
      pipe.closeWriteEnd()
      #expect(await iterator.next(isolation: #isolation) == nil)
      #expect(await iterator.next(isolation: #isolation) == nil)
    }

    @Test("cancelling the iterating task ends an idle event sequence")
    func cancellationEndsEvents() async throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let transport = Self.makeTransport(input: pipe, controller: FakeController(size: nil))
      let polls = Atomic<Int>(0)
      await withTaskGroup(of: TerminalEvent?.self) { group in
        group.addTask {
          var iterator = transport.events().makeAsyncIterator()
          polls.add(1, ordering: .sequentiallyConsistent)
          return await iterator.next(isolation: #isolation)
        }
        let started = await waitForTransportCondition {
          polls.load(ordering: .sequentiallyConsistent) == 1
        }
        #expect(started)
        group.cancelAll()
        #expect(await group.next() == .some(nil))
      }
    }

    @Test("write sends raw bytes to the output descriptor in order")
    func writeIsOrderedAndRaw() async throws {
      let output = try Pipe()
      defer { output.close() }
      let input = try Pipe()
      defer { input.close() }
      let transport = StandardIOTransport(
        capabilities: .ansi16,
        inputFileDescriptor: input.readEnd,
        outputFileDescriptor: output.writeEnd,
        controller: PlatformTerminalController.make()
      )
      try await transport.write([0x1B, 0x5B, 0x48])
      try await transport.write([0xFF, 0xFE])
      try await transport.write(Array("é".utf8))
      #expect(output.readAvailable(64) == [0x1B, 0x5B, 0x48, 0xFF, 0xFE] + Array("é".utf8))
    }

    @Test("withRawMode restores the terminal mode after success and failure")
    func withRawModeRestores() async throws {
      struct Failure: Error {}
      let pipe = try Pipe()
      defer { pipe.close() }
      let controller = FakeController(size: nil)
      let transport = Self.makeTransport(input: pipe, controller: controller)
      let value = try await transport.withRawMode { 42 }
      #expect(value == 42)
      await #expect(throws: Failure.self) {
        try await transport.withRawMode { throw Failure() }
      }
      let state = controller.state.withLock { $0 }
      #expect(state.rawModeEntries == 2)
      #expect(state.restores == 2)
    }

    @Test("native resources use the injected signal reader factory once per run")
    func nativeResourcesUseInjectedSignalReader() throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let calls = Atomic<Int>(0)
      let transport = Self.makeTransport(
        input: pipe,
        controller: FakeController(size: CellSize(width: 80, height: 24)),
        signalReaderFactory: {
          calls.add(1, ordering: .sequentiallyConsistent)
          return InProcessSignalReader()
        }
      )
      let resources = try transport.makeNativeSessionResources(
        runtimeConfiguration: .default,
        environment: ["TERM": "xterm-256color"]
      )
      #expect(resources.signalReader is InProcessSignalReader)
      #expect(resources.host is POSIXTerminalHost)
      #expect(resources.terminalInputReader is InputReader)
      _ = try transport.makeNativeSessionResources(
        runtimeConfiguration: .default,
        environment: [:]
      )
      let callCount = calls.load(ordering: .sequentiallyConsistent)
      #expect(callCount == 2)
    }

    @Test("without a factory, native resources poll the window size for resize")
    func nativeResourcesDefaultToPollingResize() throws {
      let pipe = try Pipe()
      defer { pipe.close() }
      let transport = Self.makeTransport(
        input: pipe,
        controller: FakeController(size: CellSize(width: 80, height: 24))
      )
      let resources = try transport.makeNativeSessionResources(
        runtimeConfiguration: .default,
        environment: [:]
      )
      #expect(resources.signalReader is WindowSizePollingSignalReader)
    }

    @Test("the polling signal reader reports a window-size change as SIGWINCH")
    func pollingSignalReaderReportsResize() async {
      let controller = FakeController(size: CellSize(width: 80, height: 24))
      let reader = WindowSizePollingSignalReader(
        controller: controller,
        outputFileDescriptor: 1,
        pollInterval: .milliseconds(1)
      )
      var signals = reader.runtimeSignals().makeAsyncIterator()
      var names = reader.events().makeAsyncIterator()
      controller.setSize(CellSize(width: 81, height: 24))
      #expect(await signals.next() == .windowChange)
      #expect(await names.next() == "SIGWINCH")
    }
  }
#endif

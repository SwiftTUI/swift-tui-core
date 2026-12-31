// Excluded from Windows builds: exercises the reader through pipe file
// descriptors and fcntl nonblocking flags.
#if !os(Windows)

  import SwiftTUICore
  import SwiftTUIRuntime
  @_spi(Testing) import SwiftTUITestSupport
  import Synchronization
  import Testing

  @testable import SwiftTUIWASIHostWireBridge

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  /// The WASI reader's pull delivery (plan 2026-09-24-001 §4D, STUI-618):
  /// one synchronous pull drains everything the ring holds, in order, without
  /// the stream adapter's 512-byte read cap or its task hops.
  @MainActor
  @Suite(.serialized)
  struct HostWireInputPullTests {
    @Test("versioned keys stay scoped through pull delivery between legacy records")
    func editingPullLease() throws {
      let pipe = try NonblockingPipe()
      let lease = InputConnectionLease()
      let reader = HostWireInputReader(
        fileDescriptor: pipe.readEnd,
        wireCapabilities: .init(editingInputV2: true, editingConvention: .desktop), lease: lease)
      let sequence = SequenceLedger()
      reader.installPullDelivery(
        .init(
          deliver: { _ in Issue.record("Unexpected unscoped event") },
          deliverScoped: { event in
            #expect(event.lease === lease)
            #expect(event.origin == .browser)
            switch event.payload {
            case .editing(let input):
              guard case .key(let key) = input.operation else {
                Issue.record("Wrong edit kind")
                return
              }
              #expect(key == KeyPress(.return, modifiers: .command))
              #expect(key.metadata.convention == .desktop)
              sequence.append("submit")
            case .input(.key(let key)):
              if case .character(let c) = key.key { sequence.append(String(c)) }
            default: Issue.record("Unexpected input")
            }
          },
          inputEnded: {}, recordSourceRead: { _, _ in }))
      defer { reader.uninstallPullDelivery() }
      let record =
        #"key2:{"sequence":"1","target":"editor","generation":"1","key":"return","modifiers":8,"phase":"press"}"#
      try pipe.writeAll(Array("a\u{1e}\(record)\nb".utf8))
      #expect(reader.pullPendingInput() == 3)
      #expect(sequence.entries == ["a", "submit", "b"])
    }

    @Test("one pull delivers every queued record in order, past the old 512-byte cap")
    func onePullDrainsTheWholeSource() throws {
      let pipe = try NonblockingPipe()
      let reader = HostWireInputReader(fileDescriptor: pipe.readEnd)
      let recorder = PullRecorder()
      reader.installPullDelivery(recorder.sink)
      defer { reader.uninstallPullDelivery() }

      // 2,000 key presses alternate so order is observable, well past the
      // stream adapter's 512-byte read.
      let bytes = (0..<2_000).map { UInt8($0.isMultiple(of: 2) ? 0x78 : 0x79) }
      try pipe.writeAll(bytes)

      let delivered = reader.pullPendingInput()
      #expect(delivered == 2_000)
      #expect(recorder.keys.count == 2_000)
      #expect(recorder.keys == bytes.map { String(UnicodeScalar($0)) })
      #expect(recorder.sourceBytes == 2_000)
      #expect(recorder.sourceReads >= 1)
      #expect(recorder.inputEndedReports == 0)
      // Nothing more is pending: the next pull is empty and cheap.
      #expect(reader.pullPendingInput() == 0)
    }

    @Test("control records are handled at their position between input events")
    func controlRecordsKeepTheirPositionInTheSequence() throws {
      let pipe = try NonblockingPipe()
      let sequence = SequenceLedger()
      let reader = HostWireInputReader(fileDescriptor: pipe.readEnd) { message in
        if case .resize = message {
          sequence.append("resize")
        }
      }
      let recorder = PullRecorder(onKey: { sequence.append($0) })
      reader.installPullDelivery(recorder.sink)
      defer { reader.uninstallPullDelivery() }

      try pipe.writeAll(Array("a\u{1E}resize:80:24\nb".utf8))
      #expect(reader.pullPendingInput() == 2)
      #expect(sequence.entries == ["a", "resize", "b"])
    }

    @Test("end of input is reported exactly once, after the last delivered event")
    func endOfInputIsReportedOnce() throws {
      let pipe = try NonblockingPipe()
      let reader = HostWireInputReader(fileDescriptor: pipe.readEnd)
      let recorder = PullRecorder()
      reader.installPullDelivery(recorder.sink)
      defer { reader.uninstallPullDelivery() }

      try pipe.writeAll(Array("q".utf8))
      pipe.closeWriteEnd()

      // The same pull that drains the last byte sees EOF and reports it,
      // after delivering the byte.
      #expect(reader.pullPendingInput() == 1)
      #expect(recorder.keys == ["q"])
      #expect(recorder.inputEndedReports == 1)
      #expect(recorder.endedAfterKeyCount == 1)
      #expect(reader.pullPendingInput() == 0)
      #expect(reader.pullPendingInput() == 0)
      #expect(recorder.inputEndedReports == 1)
    }

    @Test("the idle poll delivers input to a loop that never pulls")
    func idlePollDeliversWithoutABoundaryPull() async throws {
      let pipe = try NonblockingPipe()
      let reader = HostWireInputReader(fileDescriptor: pipe.readEnd)
      #expect(reader.pollsDeadlines)
      let recorder = PullRecorder()
      reader.installPullDelivery(recorder.sink)
      defer { reader.uninstallPullDelivery() }

      try pipe.writeAll(Array("zz".utf8))
      // Signal-driven: the recorder notifies on each delivery; the deadline
      // event is only the failure bound.
      let deadline = AsyncEvent.firing(after: AsyncTestTimeouts.scaled(.seconds(5)))
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await recorder.delivered.wait(until: { recorder.keys.count >= 2 }) }
        group.addTask { await deadline.wait() }
        await group.next()
        group.cancelAll()
      }
      #expect(recorder.keys == ["z", "z"])
    }
  }

  // MARK: - Fixtures

  private final class PullRecorder: Sendable {
    private struct State: Sendable {
      var keys: [String] = []
      var sourceBytes = 0
      var sourceReads = 0
      var inputEndedReports = 0
      var endedAfterKeyCount: Int?
    }

    let delivered = ConditionSignal()
    private let state = Mutex(State())
    private let onKey: (@Sendable (String) -> Void)?

    var keys: [String] { state.withLock(\.keys) }
    var sourceBytes: Int { state.withLock(\.sourceBytes) }
    var sourceReads: Int { state.withLock(\.sourceReads) }
    var inputEndedReports: Int { state.withLock(\.inputEndedReports) }
    var endedAfterKeyCount: Int? { state.withLock(\.endedAfterKeyCount) }

    init(onKey: (@Sendable (String) -> Void)? = nil) {
      self.onKey = onKey
    }

    var sink: InputPullDeliverySink {
      InputPullDeliverySink(
        deliver: { [self] event in
          guard case .key(let press) = event, case .character(let character) = press.key else {
            return
          }
          let text = String(character)
          state.withLock { $0.keys.append(text) }
          onKey?(text)
          delivered.notify()
        },
        inputEnded: { [self] in
          state.withLock {
            $0.inputEndedReports += 1
            $0.endedAfterKeyCount = $0.keys.count
          }
        },
        recordSourceRead: { [self] bytes, _ in
          state.withLock {
            $0.sourceBytes += bytes
            $0.sourceReads += 1
          }
        }
      )
    }
  }

  @MainActor
  private final class SequenceLedger {
    private(set) var entries: [String] = []

    nonisolated init() {}

    nonisolated func append(_ entry: String) {
      MainActor.assumeIsolated {
        entries.append(entry)
      }
    }
  }

  private struct NonblockingPipe {
    let readEnd: Int32
    private let writeEnd: Int32
    private let closedWriteEnd: Box

    private final class Box {
      var closed = false
    }

    init() throws {
      var descriptors: [Int32] = [-1, -1]
      try #require(unsafe pipe(&descriptors) == 0)
      readEnd = descriptors[0]
      writeEnd = descriptors[1]
      let flags = fcntl(readEnd, F_GETFL)
      try #require(fcntl(readEnd, F_SETFL, flags | O_NONBLOCK) == 0)
      closedWriteEnd = Box()
    }

    /// Writes every byte through the platform libc (`Darwin`, `Glibc`, or
    /// `Musl`); named to keep the unqualified libc call unambiguous.
    func writeAll(_ bytes: [UInt8]) throws {
      var offset = 0
      while offset < bytes.count {
        let written = bytes.withUnsafeBytes { buffer -> Int in
          guard let baseAddress = buffer.baseAddress else {
            return 0
          }
          let next = unsafe baseAddress.advanced(by: offset)
          return unsafe write(writeEnd, next, bytes.count - offset)
        }
        try #require(written > 0)
        offset += written
      }
    }

    func closeWriteEnd() {
      guard !closedWriteEnd.closed else { return }
      closedWriteEnd.closed = true
      _ = close(writeEnd)
    }
  }

#endif

import Synchronization
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime

/// Waits, without a clock, until `condition` holds: yields the task between
/// checks and gives up after a bounded number of yields.
func waitForTransportCondition(
  maxYields: Int = 5_000_000,
  _ condition: () -> Bool
) async -> Bool {
  for _ in 0..<maxYields {
    if condition() { return true }
    await Task.yield()
  }
  return condition()
}

@Suite
struct StreamTransportTests {
  private static let size = CellSize(width: 80, height: 24)

  private static func makeStream(
    capacity: Int = StreamTransport.inputBufferCapacity,
    write: @escaping @Sendable ([UInt8]) async throws -> Void = { _ in }
  ) -> (transport: StreamTransport, input: StreamTransport.Input) {
    StreamTransport.makeStream(
      initialSize: size,
      capabilities: .trueColor,
      bufferCapacity: capacity,
      write: write
    )
  }

  private static func collect(_ transport: StreamTransport) async -> [TerminalEvent] {
    var events: [TerminalEvent] = []
    for await event in transport.events() {
      events.append(event)
    }
    return events
  }

  @Test("exposes the initial size and capabilities it was made with")
  func exposesConfiguration() {
    let (transport, _) = StreamTransport.makeStream(
      initialSize: CellSize(width: 100, height: 30),
      capabilities: .trueColor,
      write: { _ in }
    )
    #expect(transport.initialSize == CellSize(width: 100, height: 30))
    #expect(transport.capabilities == .trueColor)
  }

  @Test("delivers input, resize and focus events in send order, then ends at finish")
  func deliversEventsInOrderAndFinishEnds() async {
    let (transport, input) = Self.makeStream()
    let sent: [TerminalEvent] = [
      .input([0x61, 0x62]),
      .resize(CellSize(width: 120, height: 40)),
      .focus(false),
      .focus(true),
      .input([0x1B, 0x5B, 0x41]),
    ]
    for event in sent {
      await input.send(event)
    }
    input.finish()
    #expect(await Self.collect(transport) == sent)
  }

  @Test("finish wakes a consumer waiting on an empty queue")
  func finishWakesWaitingConsumer() async {
    let (transport, input) = Self.makeStream()
    await withTaskGroup(of: [TerminalEvent].self) { group in
      group.addTask { await Self.collect(transport) }
      #expect(await waitForTransportCondition { input.buffer.hasWaitingReceiver })
      input.finish()
      #expect(await group.next() == [])
    }
  }

  @Test("send suspends while the queue is full and resumes when the consumer takes an event")
  func boundedBackpressure() async {
    let (transport, input) = Self.makeStream(capacity: 2)
    await input.send(.input([1]))
    await input.send(.input([2]))
    #expect(input.buffer.queuedCount == 2)

    await withTaskGroup(of: Void.self) { group in
      group.addTask { await input.send(.input([3])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 1 })
      // Still bounded: the blocked event is not in the queue.
      #expect(input.buffer.queuedCount == 2)

      var iterator = transport.events().makeAsyncIterator()
      #expect(await iterator.next(isolation: #isolation) == .input([1]))
      // Taking one event admits the waiting sender, preserving order.
      await group.waitForAll()
      #expect(input.buffer.suspendedSenderCount == 0)
      #expect(input.buffer.queuedCount == 2)
      #expect(await iterator.next(isolation: #isolation) == .input([2]))
      #expect(await iterator.next(isolation: #isolation) == .input([3]))
    }
  }

  @Test("blocked senders are admitted in the order they suspended")
  func blockedSendersKeepOrder() async {
    let (transport, input) = Self.makeStream(capacity: 1)
    await input.send(.input([0]))
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await input.send(.input([1])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 1 })
      group.addTask { await input.send(.input([2])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 2 })
      input.buffer.finish()
      await group.waitForAll()
    }
    // finish drops the events of senders still suspended; the queued one stays.
    #expect(await Self.collect(transport) == [.input([0])])
  }

  @Test("blocked senders drain in order through the consumer")
  func blockedSendersDrainInOrder() async {
    let (transport, input) = Self.makeStream(capacity: 1)
    await input.send(.input([0]))
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await input.send(.input([1])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 1 })
      group.addTask { await input.send(.input([2])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 2 })
      var iterator = transport.events().makeAsyncIterator()
      var received: [TerminalEvent] = []
      for _ in 0..<3 {
        if let event = await iterator.next(isolation: #isolation) { received.append(event) }
      }
      #expect(received == [.input([0]), .input([1]), .input([2])])
      await group.waitForAll()
    }
  }

  @Test("events sent after finish are dropped")
  func sendAfterFinishIsDropped() async {
    let (transport, input) = Self.makeStream()
    await input.send(.focus(true))
    input.finish()
    input.finish()
    await input.send(.focus(false))
    #expect(await Self.collect(transport) == [.focus(true)])
  }

  @Test("finish releases a sender suspended on a full queue")
  func finishReleasesSuspendedSender() async {
    let (_, input) = Self.makeStream(capacity: 1)
    await input.send(.input([1]))
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await input.send(.input([2])) }
      #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 1 })
      input.finish()
      await group.waitForAll()
    }
    #expect(input.buffer.suspendedSenderCount == 0)
    #expect(input.buffer.queuedCount == 1)
  }

  @Test("a cancelled suspended send returns and drops its event")
  func cancelledSendDropsEvent() async {
    let (transport, input) = Self.makeStream(capacity: 1)
    await input.send(.input([1]))
    let sender = Task { await input.send(.input([2])) }
    #expect(await waitForTransportCondition { input.buffer.suspendedSenderCount == 1 })
    sender.cancel()
    await sender.value
    #expect(input.buffer.suspendedSenderCount == 0)
    input.finish()
    #expect(await Self.collect(transport) == [.input([1])])
  }

  @Test("cancelling the consumer ends its iteration but keeps the queue for the next run")
  func cancelledConsumerLeavesQueueOpen() async {
    let (transport, input) = Self.makeStream()
    let firstRun = Task { await Self.collect(transport) }
    #expect(await waitForTransportCondition { input.buffer.hasWaitingReceiver })
    firstRun.cancel()
    #expect(await firstRun.value == [])
    #expect(!input.buffer.isFinished)
    #expect(!input.buffer.hasWaitingReceiver)

    await input.send(.input([7]))
    input.finish()
    #expect(await Self.collect(transport) == [.input([7])])
  }

  @Test("an already cancelled consumer does not take queued events")
  func cancelledConsumerDoesNotConsume() async {
    let (transport, input) = Self.makeStream()
    await input.send(.input([1]))
    // A queued event is still handed out; cancellation only stops waiting.
    #expect(await Self.nextInCancelledTask(transport) == .input([1]))
    #expect(await Self.nextInCancelledTask(transport) == nil)
    #expect(!input.buffer.isFinished)
  }

  private static func nextInCancelledTask(_ transport: StreamTransport) async -> TerminalEvent? {
    await withTaskGroup(of: TerminalEvent?.self) { group in
      group.cancelAll()
      group.addTask {
        var iterator = transport.events().makeAsyncIterator()
        return await iterator.next(isolation: #isolation)
      }
      return await group.next() ?? nil
    }
  }

  @Test("a second concurrent consumer ends at once instead of stealing events")
  func secondConsumerEndsImmediately() async {
    let (transport, input) = Self.makeStream()
    await withTaskGroup(of: [TerminalEvent].self) { group in
      group.addTask { await Self.collect(transport) }
      #expect(await waitForTransportCondition { input.buffer.hasWaitingReceiver })
      var second = transport.events().makeAsyncIterator()
      #expect(await second.next(isolation: #isolation) == nil)
      await input.send(.input([9]))
      input.finish()
      #expect(await group.next() == [.input([9])])
    }
  }

  @Test("writes reach the write function in order, each awaited before the next")
  func writesAreOrderedAndAwaited() async throws {
    let log = Mutex<[[UInt8]]>([])
    let inFlight = Atomic<Int>(0)
    let overlapped = Atomic<Bool>(false)
    let (transport, _) = Self.makeStream(write: { bytes in
      if inFlight.add(1, ordering: .sequentiallyConsistent).newValue > 1 {
        overlapped.store(true, ordering: .sequentiallyConsistent)
      }
      await Task.yield()
      log.withLock { $0.append(bytes) }
      inFlight.subtract(1, ordering: .sequentiallyConsistent)
    })
    for index in 0..<50 {
      try await transport.write([UInt8(index), 0xFF])
    }
    #expect(log.withLock { $0 } == (0..<50).map { [UInt8($0), 0xFF] })
    let didOverlap = overlapped.load(ordering: .sequentiallyConsistent)
    #expect(!didOverlap)
  }

  @Test("write suspends until the write function returns")
  func writeAppliesBackpressure() async throws {
    let gate = TransportEventBuffer(capacity: 1)
    let accepted = Mutex<[[UInt8]]>([])
    let (transport, _) = Self.makeStream(write: { bytes in
      // Blocks until the test releases it.
      _ = await gate.next()
      accepted.withLock { $0.append(bytes) }
    })
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { try await transport.write([1, 2, 3]) }
      #expect(await waitForTransportCondition { gate.hasWaitingReceiver })
      #expect(accepted.withLock { $0.isEmpty })
      await gate.send(.focus(true))
      try await group.waitForAll()
    }
    #expect(accepted.withLock { $0 } == [[1, 2, 3]])
  }

  @Test("write rethrows the write function's error")
  func writeRethrows() async {
    struct Closed: Error, Equatable {}
    let (transport, _) = Self.makeStream(write: { _ in throw Closed() })
    await #expect(throws: Closed.self) {
      try await transport.write([0])
    }
  }
}

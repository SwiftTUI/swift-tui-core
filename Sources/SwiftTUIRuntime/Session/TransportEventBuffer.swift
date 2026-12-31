import Synchronization

/// The bounded, single-consumer event queue behind ``StreamTransport``.
///
/// Producers call ``send(_:)``, which appends while fewer than `capacity`
/// events are queued and otherwise suspends until the consumer takes one.
/// The consumer pulls with ``next()``. Nothing is ever buffered beyond
/// `capacity` plus the events of the producers suspended in `send`, one each.
///
/// - ``finish()`` ends the queue: the consumer still drains the events
///   already queued, then sees `nil`. Events sent after it, and events of
///   producers still suspended when it is called, are dropped.
/// - A cancelled ``send(_:)`` that is waiting for room drops its event and
///   returns.
/// - A cancelled ``next()`` returns `nil` without finishing the queue, so a
///   later consumer (the next run of a session) continues where it stopped.
/// - One consumer at a time: a ``next()`` that starts while another is
///   suspended returns `nil` at once.
package final class TransportEventBuffer: Sendable {
  /// The default queue depth: enough for a burst of input chunks and resize
  /// events, small enough that a stalled session pushes back on its source
  /// quickly.
  package static let defaultCapacity = 64

  private struct PendingSender {
    let id: UInt64
    let event: TerminalEvent
    let continuation: CheckedContinuation<Void, Never>
  }

  private struct Receiver {
    let id: UInt64
    let continuation: CheckedContinuation<TerminalEvent?, Never>
  }

  private struct State {
    var queue: [TerminalEvent] = []
    var head = 0
    var senders: [PendingSender] = []
    var receiver: Receiver?
    var isFinished = false
    var nextID: UInt64 = 0

    var queuedCount: Int { queue.count - head }

    mutating func makeID() -> UInt64 {
      defer { nextID &+= 1 }
      return nextID
    }

    mutating func popFirst() -> TerminalEvent? {
      guard head < queue.count else { return nil }
      let event = queue[head]
      head += 1
      if head == queue.count {
        queue.removeAll(keepingCapacity: true)
        head = 0
      }
      return event
    }
  }

  package let capacity: Int
  private let state = Mutex(State())

  /// Creates a queue holding at most `capacity` events (at least one).
  package init(capacity: Int = TransportEventBuffer.defaultCapacity) {
    self.capacity = max(1, capacity)
  }

  /// The number of queued events (for tests and diagnostics).
  package var queuedCount: Int {
    state.withLock { $0.queuedCount }
  }

  /// The number of producers suspended in ``send(_:)``.
  package var suspendedSenderCount: Int {
    state.withLock { $0.senders.count }
  }

  /// Whether a consumer is suspended in ``next()``.
  package var hasWaitingReceiver: Bool {
    state.withLock { $0.receiver != nil }
  }

  /// Whether ``finish()`` was called.
  package var isFinished: Bool {
    state.withLock { $0.isFinished }
  }

  /// Enqueues `event`, suspending while the queue is full.
  package func send(_ event: TerminalEvent) async {
    enum Fast {
      case done
      case handOff(CheckedContinuation<TerminalEvent?, Never>)
      case wait(UInt64)
    }
    let fast = state.withLock { state -> Fast in
      if state.isFinished { return .done }
      if let receiver = state.receiver {
        // A waiting receiver implies an empty queue: hand over directly.
        state.receiver = nil
        return .handOff(receiver.continuation)
      }
      if state.queuedCount < capacity {
        state.queue.append(event)
        return .done
      }
      return .wait(state.makeID())
    }
    let id: UInt64
    switch fast {
    case .done:
      return
    case .handOff(let continuation):
      continuation.resume(returning: event)
      return
    case .wait(let waitID):
      id = waitID
    }

    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        enum Slow {
          case enqueued
          case resumeNow
          case handOff(CheckedContinuation<TerminalEvent?, Never>)
        }
        // State may have changed since the fast path released the lock.
        let outcome = state.withLock { state -> Slow in
          if state.isFinished || Task.isCancelled { return .resumeNow }
          if let receiver = state.receiver {
            state.receiver = nil
            return .handOff(receiver.continuation)
          }
          if state.queuedCount < capacity {
            state.queue.append(event)
            return .resumeNow
          }
          state.senders.append(PendingSender(id: id, event: event, continuation: continuation))
          return .enqueued
        }
        switch outcome {
        case .enqueued:
          break
        case .resumeNow:
          continuation.resume()
        case .handOff(let receiver):
          receiver.resume(returning: event)
          continuation.resume()
        }
      }
    } onCancel: {
      let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
        guard let index = state.senders.firstIndex(where: { $0.id == id }) else { return nil }
        return state.senders.remove(at: index).continuation
      }
      continuation?.resume()
    }
  }

  /// Ends the queue. Idempotent.
  package func finish() {
    let (receiver, senders) = state.withLock {
      state -> (CheckedContinuation<TerminalEvent?, Never>?, [PendingSender]) in
      guard !state.isFinished else { return (nil, []) }
      state.isFinished = true
      let senders = state.senders
      state.senders.removeAll()
      // A waiting receiver implies an empty queue, so it sees the end now.
      let receiver = state.receiver?.continuation
      state.receiver = nil
      return (receiver, senders)
    }
    receiver?.resume(returning: nil)
    for sender in senders {
      sender.continuation.resume()
    }
  }

  /// Takes the next event, suspending while the queue is empty. Returns
  /// `nil` once the queue is finished and drained, when the calling task is
  /// cancelled, or when another consumer is already waiting.
  package func next() async -> TerminalEvent? {
    enum Fast {
      case event(TerminalEvent, CheckedContinuation<Void, Never>?)
      case end
      case wait(UInt64)
    }
    let fast = state.withLock { state -> Fast in
      if let event = state.popFirst() {
        return .event(event, Self.admitFirstSender(&state))
      }
      if state.isFinished || state.receiver != nil || Task.isCancelled { return .end }
      return .wait(state.makeID())
    }
    let id: UInt64
    switch fast {
    case .event(let event, let admitted):
      admitted?.resume()
      return event
    case .end:
      return nil
    case .wait(let waitID):
      id = waitID
    }

    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<TerminalEvent?, Never>) in
        enum Slow {
          case waiting
          case resume(TerminalEvent?, CheckedContinuation<Void, Never>?)
        }
        let outcome = state.withLock { state -> Slow in
          if let event = state.popFirst() {
            return .resume(event, Self.admitFirstSender(&state))
          }
          if state.isFinished || state.receiver != nil || Task.isCancelled {
            return .resume(nil, nil)
          }
          state.receiver = Receiver(id: id, continuation: continuation)
          return .waiting
        }
        if case .resume(let event, let admitted) = outcome {
          admitted?.resume()
          continuation.resume(returning: event)
        }
      }
    } onCancel: {
      let continuation = state.withLock { state -> CheckedContinuation<TerminalEvent?, Never>? in
        guard let receiver = state.receiver, receiver.id == id else { return nil }
        state.receiver = nil
        return receiver.continuation
      }
      continuation?.resume(returning: nil)
    }
  }

  /// Moves the longest-waiting producer's event into the queue after the
  /// consumer freed a slot, preserving send order. Returns its continuation
  /// for the caller to resume outside the lock.
  private static func admitFirstSender(_ state: inout State) -> CheckedContinuation<Void, Never>? {
    guard !state.senders.isEmpty else { return nil }
    let sender = state.senders.removeFirst()
    state.queue.append(sender.event)
    return sender.continuation
  }
}

/// The ``StreamTransport`` event sequence: pulls from a
/// ``TransportEventBuffer``.
package struct TransportEventSequence: AsyncSequence {
  package typealias Element = TerminalEvent
  package typealias Failure = Never

  let buffer: TransportEventBuffer

  package struct AsyncIterator: AsyncIteratorProtocol {
    package typealias Element = TerminalEvent
    package typealias Failure = Never

    let buffer: TransportEventBuffer

    package mutating func next() async -> TerminalEvent? {
      await buffer.next()
    }

    package mutating func next(
      isolation actor: isolated (any Actor)?
    ) async throws(Never) -> TerminalEvent? {
      await buffer.next()
    }
  }

  package func makeAsyncIterator() -> AsyncIterator {
    AsyncIterator(buffer: buffer)
  }
}

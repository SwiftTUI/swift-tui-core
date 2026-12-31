import SwiftTUICore
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Android)
  import Android
#elseif canImport(Musl)
  import Musl
#elseif canImport(ucrt)
  import CRT
#endif

// The byte-level side of ``StandardIOTransport``: an input-descriptor reader
// for `events()` and a resize source for runs without an OS signal reader.
// Both are pull-based (no stream buffer, no task): work happens only inside
// the consumer's `next()`, so cancelling the consumer stops them.
#if !canImport(WASILibc)
  /// The outcome of one non-blocking read of the input descriptor.
  enum StandardIOReadResult: Equatable {
    case bytes([UInt8])
    case wouldBlock
    case endOfInput
  }

  /// Reads what is available on `fileDescriptor` without blocking.
  ///
  /// POSIX polls with a zero timeout and reads once, so it tells end of input
  /// (a zero-length read after readiness, or a read error other than
  /// `EAGAIN`/`EINTR`) from "nothing yet". Windows goes through the
  /// controller's console record pump, which has no end-of-input signal.
  func standardIOReadAvailable(
    from fileDescriptor: Int32,
    maxBytes: Int,
    controller: any TerminalControlling
  ) -> StandardIOReadResult {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Android)
      var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
      let ready = unsafe terminalPlatformPoll(&descriptor, 1, 0)
      if ready < 0 {
        return errno == EINTR ? .wouldBlock : .endOfInput
      }
      guard ready > 0 else { return .wouldBlock }
      if descriptor.revents & Int16(POLLNVAL) != 0 { return .endOfInput }
      var buffer = [UInt8](repeating: 0, count: maxBytes)
      let count = buffer.withUnsafeMutableBytes { raw in
        unsafe terminalPlatformRead(fileDescriptor, raw.baseAddress, maxBytes)
      }
      if count > 0 { return .bytes(Array(buffer.prefix(count))) }
      if count == 0 { return .endOfInput }
      switch errno {
      case EAGAIN, EWOULDBLOCK, EINTR: return .wouldBlock
      default: return .endOfInput
      }
    #else
      guard
        // recovery-ok: an input that cannot be read has ended.
        let bytes = try? controller.read(
          from: fileDescriptor,
          maxBytes: maxBytes,
          timeoutMilliseconds: 0
        )
      else { return .endOfInput }
      return bytes.isEmpty ? .wouldBlock : .bytes(bytes)
    #endif
  }

  /// The ``StandardIOTransport`` event sequence.
  ///
  /// Each `next()` polls the input descriptor and the output descriptor's
  /// window size, sleeping between empty polls with ``InputPollBackoff``
  /// (1 ms after input, growing to 8 ms while idle). A size change is
  /// reported as `.resize` before any input read in the same poll. The
  /// sequence ends at end of input or when the consuming task is cancelled.
  /// Focus changes arrive as the terminal's own `CSI I`/`CSI O` input bytes
  /// (when focus reporting is on), not as `.focus` events.
  package struct StandardIOEventSequence: AsyncSequence {
    package typealias Element = TerminalEvent
    package typealias Failure = Never

    static let readChunkSize = 4096

    let inputFileDescriptor: Int32
    let outputFileDescriptor: Int32
    let controller: any TerminalControlling
    let baselineSize: CellSize?

    package struct AsyncIterator: AsyncIteratorProtocol {
      package typealias Element = TerminalEvent
      package typealias Failure = Never

      let inputFileDescriptor: Int32
      let outputFileDescriptor: Int32
      let controller: any TerminalControlling
      var lastSize: CellSize?
      var backoff = InputPollBackoff()
      var isFinished = false

      package mutating func next() async -> TerminalEvent? {
        while !isFinished {
          if Task.isCancelled { return nil }
          if let size = currentWindowSize(controller, outputFileDescriptor), size != lastSize {
            lastSize = size
            return .resize(size)
          }
          switch standardIOReadAvailable(
            from: inputFileDescriptor,
            maxBytes: StandardIOEventSequence.readChunkSize,
            controller: controller
          ) {
          case .bytes(let bytes):
            backoff.recordInput()
            return .input(bytes)
          case .endOfInput:
            isFinished = true
          case .wouldBlock:
            let delay = backoff.delayNanoseconds
            backoff.recordIdlePoll()
            do {
              try await Task.sleep(nanoseconds: delay)
            } catch {
              // recovery-ok: a cancelled reader has no more events.
              return nil
            }
          }
        }
        return nil
      }

      package mutating func next(
        isolation actor: isolated (any Actor)?
      ) async throws(Never) -> TerminalEvent? {
        await next()
      }
    }

    package func makeAsyncIterator() -> AsyncIterator {
      AsyncIterator(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        controller: controller,
        lastSize: baselineSize
      )
    }
  }

  /// The window size of `fileDescriptor`, or `nil` when it is not a
  /// terminal or reports an empty grid.
  func currentWindowSize(_ controller: any TerminalControlling, _ fileDescriptor: Int32)
    -> CellSize?
  {
    // recovery-ok: the caller handles a descriptor that has no window size.
    guard let size = try? controller.windowSize(of: fileDescriptor),
      size.width > 0, size.height > 0
    else { return nil }
    return size
  }

  /// A signal reader that reports `SIGWINCH` by polling the output
  /// descriptor's window size, for ``StandardIOTransport`` runs that have no
  /// OS signal source (the transport's public initializer outside the CLI).
  ///
  /// Each stream polls every ``pollInterval`` while it is being iterated and
  /// yields `.windowChange` when the size differs from the size it last saw
  /// (initially the size when the stream was created). The streams are
  /// pull-based: nothing is buffered, and nothing runs while no one awaits
  /// the next element. Only resize is covered; `SIGINT`, `SIGTERM` and
  /// `SIGHUP` keep their default dispositions.
  package final class WindowSizePollingSignalReader: SignalReading, Sendable {
    /// The gap between size polls.
    package static let defaultPollInterval: Duration = .milliseconds(100)

    private let controller: any TerminalControlling
    private let outputFileDescriptor: Int32
    package let pollInterval: Duration

    package init(
      controller: any TerminalControlling,
      outputFileDescriptor: Int32,
      pollInterval: Duration = WindowSizePollingSignalReader.defaultPollInterval
    ) {
      self.controller = controller
      self.outputFileDescriptor = outputFileDescriptor
      self.pollInterval = pollInterval
    }

    package func events() -> AsyncStream<String> {
      stream { $0.name }
    }

    package func runtimeSignals() -> AsyncStream<RuntimeSignal> {
      stream { $0 }
    }

    private func stream<Element: Sendable>(
      _ transform: @escaping @Sendable (RuntimeSignal) -> Element
    ) -> AsyncStream<Element> {
      let controller = controller
      let fileDescriptor = outputFileDescriptor
      let interval = pollInterval
      let lastSize = Mutex(currentWindowSize(controller, fileDescriptor))
      return AsyncStream(unfolding: {
        while true {
          do {
            try await Task.sleep(for: interval)
          } catch {
            // recovery-ok: cancellation ends the size poll.
            return nil
          }
          let size = currentWindowSize(controller, fileDescriptor)
          let changed = lastSize.withLock { last -> Bool in
            guard let size, size != last else { return false }
            last = size
            return true
          }
          if changed { return transform(.windowChange) }
        }
      })
    }
  }
#endif

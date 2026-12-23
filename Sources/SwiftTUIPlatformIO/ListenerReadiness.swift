#if !canImport(WASILibc) && !os(Windows)
  import Synchronization
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  /// Wait for a nonblocking listener or a permanent stop request. The waiting
  /// worker retains both pipe ends and the owner keeps the listener open until
  /// that worker exits. Neither descriptor can be recycled underneath poll.
  package final class ListenerReadiness: Sendable {
    package enum Outcome: Sendable {
      case ready, stopped, invalidDescriptor
      case failed(Int32)
    }

    private let reader: Int32
    private let writer: Int32
    private let stopped = Atomic(false)

    package init?() {
      var ends: [Int32] = [-1, -1]
      guard unsafe pipe(&ends) == 0 else { return nil }
      reader = ends[0]
      writer = ends[1]
      guard fcntl(reader, F_SETFD, FD_CLOEXEC) == 0,
        fcntl(writer, F_SETFD, FD_CLOEXEC) == 0
      else { return nil }
    }

    deinit {
      sceneClose(reader)
      sceneClose(writer)
    }

    package func stop() {
      // A single byte fits even if the worker has not entered poll yet.
      guard !stopped.exchange(true, ordering: .relaxed) else { return }
      var byte: UInt8 = 1
      while unsafe write(writer, &byte, 1) < 0 && errno == EINTR {}
    }

    /// Call only on a blocking worker, never on a cooperative executor.
    package func wait(for descriptor: Int32) -> Outcome {
      var watched = [
        pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
        pollfd(fd: reader, events: Int16(POLLIN), revents: 0),
      ]
      while true {
        let count = unsafe poll(&watched, 2, -1)
        if count < 0 {
          if errno == EINTR { continue }
          return .failed(errno)
        }
        if watched[1].revents != 0 { return .stopped }
        if watched[0].revents & Int16(POLLNVAL) != 0 { return .invalidDescriptor }
        return .ready
      }
    }
  }
#endif

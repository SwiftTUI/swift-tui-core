// A serial and task executor that owns one OS thread. POSIX only: WASI is
// single-threaded (sessions there use the `.inline` frame tail), and Windows
// has no pthreads.
#if !canImport(WASILibc) && !canImport(ucrt)
  import Synchronization

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Android)
    import Android
  #elseif canImport(Musl)
    import Musl
  #endif

  /// An executor that runs every job on one dedicated OS thread, in FIFO order.
  ///
  /// It is both a `SerialExecutor` (an actor can use it as its executor) and a
  /// `TaskExecutor`: under `withTaskExecutorPreference(_:operation:)`,
  /// nonisolated async work and default actors run on its thread instead of
  /// the global concurrent pool. A session that should not share threads with
  /// the rest of the process runs under one.
  ///
  /// ```swift
  /// let executor = DedicatedThreadExecutor(name: "session")
  /// await withTaskExecutorPreference(executor) {
  ///   let session = TerminalSession { WindowGroup { RootView() } }
  ///   _ = try? await session.run(on: transport)
  /// }
  /// ```
  ///
  /// The thread starts in the initializer and lives for the rest of the
  /// process, so create one per long-lived use (a `static let`), not per
  /// request.
  public final class DedicatedThreadExecutor: SerialExecutor, TaskExecutor {
    private struct State {
      var jobs: [UnownedJob] = []
      var sleeping = false
    }

    // `Sendable` without escape hatches: the queue is a `Mutex`, the thread
    // identity an `Atomic`, and the worker parks on a pipe (two descriptors)
    // instead of a condition variable, so no pointer-typed storage is shared.
    private let state = Mutex(State())
    private let threadIDStorage = Atomic<UInt>(0)
    private let readFD: Int32
    private let writeFD: Int32
    /// The thread's name, for debuggers and diagnostics.
    public let name: String

    /// Starts the executor's thread.
    public init(name: String = "SwiftTUI.DedicatedThreadExecutor") {
      self.name = name
      var fds: [Int32] = [0, 0]
      let result = fds.withUnsafeMutableBufferPointer { unsafe pipe($0.baseAddress!) }
      precondition(result == 0, "DedicatedThreadExecutor: pipe() failed")
      readFD = fds[0]
      writeFD = fds[1]
      startThread()
      while threadIDStorage.load(ordering: .acquiring) == 0 {
        sched_yield()
      }
    }

    /// Whether the caller runs on this executor's thread.
    public var isCurrentThread: Bool {
      Self.currentThreadID() == threadIDStorage.load(ordering: .acquiring)
    }

    public func enqueue(_ job: consuming ExecutorJob) {
      let unowned = UnownedJob(job)
      let wake = state.withLock { state -> Bool in
        state.jobs.append(unowned)
        defer { state.sleeping = false }
        return state.sleeping
      }
      if wake {
        var byte: UInt8 = 1
        _ = unsafe write(writeFD, &byte, 1)
      }
    }

    public func asUnownedSerialExecutor() -> UnownedSerialExecutor {
      unsafe UnownedSerialExecutor(ordinary: self)
    }

    public func isIsolatingCurrentContext() -> Bool? {
      isCurrentThread
    }

    public func checkIsolated() {
      precondition(isCurrentThread, "Expected to run on \(name)")
    }

    private static func currentThreadID() -> UInt {
      #if canImport(Darwin)
        UInt(bitPattern: unsafe pthread_self())
      #else
        UInt(pthread_self())
      #endif
    }

    private func startThread() {
      let context = unsafe Unmanaged.passRetained(self).toOpaque()
      #if canImport(Darwin)
        var thread: pthread_t? = nil
      #else
        var thread = pthread_t()
      #endif
      let status = unsafe pthread_create(
        &thread,
        nil,
        { raw in
          let executor = unsafe Unmanaged<DedicatedThreadExecutor>
            .fromOpaque(raw!)
            .takeRetainedValue()
          executor.workerLoop()
        },
        context
      )
      precondition(status == 0, "DedicatedThreadExecutor: pthread_create failed")
      #if canImport(Darwin)
        _ = unsafe pthread_detach(thread!)
      #else
        _ = pthread_detach(thread)
      #endif
    }

    private func workerLoop() -> Never {
      // Glibc does not export `pthread_setname_np` to Swift; name the thread
      // where the platform API is available.
      #if canImport(Darwin)
        _ = name.withCString { unsafe pthread_setname_np($0) }
      #endif
      threadIDStorage.store(Self.currentThreadID(), ordering: .releasing)
      while true {
        let batch = state.withLock { state -> [UnownedJob] in
          if state.jobs.isEmpty {
            state.sleeping = true
            return []
          }
          defer { state.jobs.removeAll(keepingCapacity: true) }
          return state.jobs
        }
        if batch.isEmpty {
          var byte: UInt8 = 0
          _ = unsafe read(readFD, &byte, 1)
          continue
        }
        for job in batch {
          unsafe job.runSynchronously(
            isolatedTo: asUnownedSerialExecutor(),
            taskExecutor: asUnownedTaskExecutor()
          )
        }
      }
    }
  }
#endif

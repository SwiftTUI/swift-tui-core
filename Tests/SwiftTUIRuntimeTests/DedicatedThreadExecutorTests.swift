#if !canImport(WASILibc) && !os(Windows)
  import Testing

  @testable import SwiftTUIRuntime

  private actor PinnedCounter {
    let executor: DedicatedThreadExecutor
    private(set) var count = 0

    init(executor: DedicatedThreadExecutor) {
      self.executor = executor
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor {
      unsafe executor.asUnownedSerialExecutor()
    }

    func increment() -> Bool {
      count += 1
      return executor.isCurrentThread
    }
  }

  @concurrent
  private func onExecutorThread(_ executor: DedicatedThreadExecutor) async -> Bool {
    await Task.yield()
    return executor.isCurrentThread
  }

  @Suite("DedicatedThreadExecutor")
  struct DedicatedThreadExecutorTests {
    private static let executor = DedicatedThreadExecutor(name: "dte-tests")

    @Test("task-executor preference keeps nonisolated async work on the thread")
    func taskExecutorPreference() async {
      let executor = Self.executor
      #expect(!executor.isCurrentThread)
      let results = await withTaskExecutorPreference(executor) {
        var results: [Bool] = []
        for _ in 0..<20 {
          results.append(await onExecutorThread(executor))
        }
        return results
      }
      #expect(results.allSatisfy { $0 })
    }

    @Test("an actor on the executor runs its jobs on the thread, in order")
    func actorExecutor() async {
      let counter = PinnedCounter(executor: Self.executor)
      var allOnThread = true
      for _ in 0..<50 {
        allOnThread = await counter.increment() && allOnThread
      }
      #expect(allOnThread)
      #expect(await counter.count == 50)
    }
  }
#endif

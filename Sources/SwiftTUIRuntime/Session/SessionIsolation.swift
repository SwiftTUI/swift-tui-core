/// Runs `workers` concurrently as structured child tasks while executing
/// `body` on the caller's isolation domain.
///
/// Under Swift 6.4.3 with `NonisolatedNonsendingByDefault`, `withTaskGroup`,
/// `withThrowingTaskGroup`, and `withThrowingDiscardingTaskGroup` type their
/// body closure as `@concurrent`, dropping dynamic `#isolation` when called
/// from a `nonisolated(nonsending)` function (even when `isolation:` is
/// passed explicitly). `async let` preserves the caller's actor isolation
/// (including `MainActor` for `@main` apps and custom actors/executors for
/// concurrent sessions) while keeping the workers as structured children of
/// the calling task.
///
/// When `body` returns or throws, `onFinish` runs on the caller's isolation,
/// every worker is cancelled, and this function awaits their exit before
/// returning or rethrowing.
package func withBackgroundWorkers<Result>(
  _ workers: [@Sendable () async -> Void],
  onFinish: () -> Void = {},
  _ body: () async throws -> Result
) async rethrows -> Result {
  guard !workers.isEmpty else {
    defer { onFinish() }
    return try await body()
  }
  let (stop, stopSignal) = AsyncStream<Void>.makeStream()
  async let background: Void = runBackgroundWorkers(workers, stop: stop)
  do {
    let result = try await body()
    onFinish()
    stopSignal.finish()
    await background
    return result
  } catch {
    onFinish()
    stopSignal.finish()
    await background
    throw error
  }
}

/// Runs a single `@Sendable` worker concurrently while executing `body` on the
/// caller's isolation, without cancelling the worker when `body` finishes;
/// instead `onFinish` signals the worker to drain and this function waits for
/// it to return.
package func withDrainedBackgroundWorker<Result>(
  _ worker: @escaping @Sendable () async -> Void,
  onFinish: () -> Void,
  _ body: () async throws -> Result
) async rethrows -> Result {
  async let background: Void = runConcurrentWorker(worker)
  do {
    let result = try await body()
    onFinish()
    await background
    return result
  } catch {
    onFinish()
    await background
    throw error
  }
}

@concurrent
private func runConcurrentWorker(_ worker: @Sendable () async -> Void) async {
  await LiveViewGraphRegistry.withoutSession {
    await worker()
  }
}

@concurrent
private func runBackgroundWorkers(
  _ workers: [@Sendable () async -> Void],
  stop: AsyncStream<Void>
) async {
  await withTaskGroup(of: Bool.self) { group in
    group.addTask {
      for await _ in stop {}
      return true
    }
    var remaining = workers.count
    for worker in workers {
      group.addTask {
        await worker()
        return false
      }
    }
    while let isStop = await group.next() {
      if isStop {
        group.cancelAll()
      } else {
        remaining -= 1
        if remaining == 0 {
          group.cancelAll()
        }
      }
    }
  }
}

import Synchronization

/// Runs one renderer's frame-tail stages where its ``FrameTailPolicy`` puts
/// them.
///
/// It owns no thread or queue. Layout jobs and raster jobs each pass through a
/// ``FrameTailLane`` (serial admission, cancellable while queued), then run
/// either inline on the caller or as `@concurrent` work on the placement's task
/// executor, awaited by the caller. The retained-state accessors need no
/// admission: the state they touch is `Mutex`-guarded.
final class FrameTailExecutor: Sendable {
  private let policyStorage: Mutex<FrameTailPolicy>
  private let layoutLane = FrameTailLane()
  private let rasterLane = FrameTailLane()

  init(policy: FrameTailPolicy = .default) {
    policyStorage = Mutex(policy)
  }

  var policy: FrameTailPolicy {
    get { policyStorage.withLock { $0 } }
    set { policyStorage.withLock { $0 = newValue } }
  }

  func placement(for input: FrameTailInput) -> FrameTailPlacement {
    policy.placement(resolvedNodeCount: input.sampledResolved.subtreeNodeCount)
  }

  /// Number of layout jobs waiting for admission; for tests.
  var queuedLayoutJobCount: Int {
    layoutLane.waitingCount
  }

  /// Runs `operation` on the caller and times it.
  func timedInline<Value>(
    clock: ContinuousClock?,
    _ operation: () -> Value
  ) -> FrameTailWorkerResult<Value> {
    guard let clock else {
      return .init(value: operation(), enqueueToStart: .zero, compute: .zero, completedAt: nil)
    }
    let startedAt = clock.now
    let value = operation()
    let completedAt = clock.now
    return .init(
      value: value,
      enqueueToStart: .zero,
      compute: startedAt.duration(to: completedAt),
      completedAt: completedAt
    )
  }

  /// Runs a raster job at `placement` once the raster lane admits it.
  func timedRaster<Value>(
    placement: FrameTailPlacement,
    clock: ContinuousClock?,
    _ operation: @escaping @Sendable () -> sending Value
  ) async -> FrameTailWorkerResult<Value> {
    let result = await run(
      on: rasterLane,
      placement: placement,
      clock: clock,
      cancellationToken: nil,
      operation
    )
    guard let value = result.value else {
      preconditionFailure("an uncancellable frame-tail job did not run")
    }
    return .init(
      value: value,
      enqueueToStart: result.enqueueToStart,
      compute: result.compute,
      completedAt: result.completedAt
    )
  }

  /// Runs a layout job at `placement` once the layout lane admits it, or
  /// returns a `nil` value when `cancellationToken` is cancelled before the
  /// job starts.
  func timedLayout<Value>(
    placement: FrameTailPlacement,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken?,
    _ operation: @escaping @Sendable () -> sending Value
  ) async -> FrameTailWorkerResult<Value?> {
    await run(
      on: layoutLane,
      placement: placement,
      clock: clock,
      cancellationToken: cancellationToken,
      operation
    )
  }

  /// Occupies the layout lane for `operation` on the shared pool, so tests can
  /// hold later layout jobs queued.
  func runLayoutLaneJob(
    _ operation: @escaping @Sendable () -> Void
  ) async {
    _ = await run(
      on: layoutLane,
      placement: .pool(FrameTailPolicy.sharedPool),
      clock: nil,
      cancellationToken: nil,
      { operation() }
    )
  }

  private func run<Value>(
    on lane: FrameTailLane,
    placement: FrameTailPlacement,
    clock: ContinuousClock?,
    cancellationToken: FrameTailJobCancellationToken?,
    _ operation: @escaping @Sendable () -> sending Value
  ) async -> FrameTailWorkerResult<Value?> {
    let enqueuedAt = clock?.now
    guard await lane.acquire(abandoningWhenCancelled: cancellationToken) else {
      return .init(value: nil, enqueueToStart: .zero, compute: .zero, completedAt: enqueuedAt)
    }
    // The job starts (and the lane admits the next one) on the executor that
    // runs it, exactly where a serial worker queue would have started it.
    let job = FrameTailLaneJob(
      lane: lane,
      clock: clock,
      enqueuedAt: enqueuedAt,
      cancellationToken: cancellationToken,
      operation: operation
    )
    switch placement {
    case .inline:
      return job.run()
    case .pool(let executor):
      return await withTaskExecutorPreference(executor) {
        await job.runConcurrently()
      }
    }
  }
}

/// One admitted frame-tail job: marks its token started, runs, times itself,
/// and releases its lane.
private struct FrameTailLaneJob<Value>: Sendable {
  var lane: FrameTailLane
  var clock: ContinuousClock?
  var enqueuedAt: ContinuousClock.Instant?
  var cancellationToken: FrameTailJobCancellationToken?
  var operation: @Sendable () -> sending Value

  @concurrent
  func runConcurrently() async -> sending FrameTailWorkerResult<Value?> {
    LiveViewGraphRegistry.withoutSession {
      run()
    }
  }

  func run() -> sending FrameTailWorkerResult<Value?> {
    defer { lane.release() }
    let startedAt = clock?.now
    let enqueueToStart =
      if let enqueuedAt, let startedAt { enqueuedAt.duration(to: startedAt) } else { Duration.zero }
    guard cancellationToken?.markStarted() ?? true else {
      return .init(
        value: nil, enqueueToStart: enqueueToStart, compute: .zero, completedAt: startedAt)
    }
    let value = operation()
    guard let clock, let startedAt else {
      return .init(value: value, enqueueToStart: .zero, compute: .zero, completedAt: nil)
    }
    let completedAt = clock.now
    return .init(
      value: value,
      enqueueToStart: enqueueToStart,
      compute: startedAt.duration(to: completedAt),
      completedAt: completedAt
    )
  }
}

import SwiftTUICore
import Synchronization

/// One hosted run's unfinished tasks. A removal or ID change retires a task
/// from the runner immediately, but its cancellation cleanup can outlive both
/// that registration and the run loop itself.
final class HostedViewTasks {
  private var tasks: [Int: Task<Void, Never>] = [:]

  func track(_ task: Task<Void, Never>, generation: Int) {
    tasks[generation] = task
  }

  func finished(generation: Int) {
    tasks.removeValue(forKey: generation)
  }

  /// Called only after the run loop has stopped accepting new starts.
  func waitForCompletion() async {
    for task in tasks.values {
      await task.value
    }
  }
}

final class TaskRunner {
  private struct ActiveTaskKey: Hashable {
    var identity: Identity?
    var viewNodeID: ViewNodeID
    var descriptorID: TaskDescriptor.ID
  }

  private struct LogicalTaskKey: Hashable {
    var identity: Identity
    var descriptorID: TaskDescriptor.ID
  }

  private struct ActiveTask {
    var identity: Identity
    var descriptor: TaskDescriptor
    var generation: Int
    var handle: TaskHandle
    var ownership: TaskOwnership
  }

  /// How a started `.task` is cancelled: an unstructured task (no run in
  /// progress) or a child of the run's task scope, cancelled by signal.
  private enum TaskHandle {
    case unstructured(Task<Void, Never>)
    case child(AsyncStream<Void>.Continuation)

    func cancel() {
      switch self {
      case .unstructured(let task): task.cancel()
      case .child(let signal):
        signal.yield()
        signal.finish()
      }
    }
  }

  /// One `.task` body handed to the run's task scope.
  private struct ChildJob: Sendable {
    var priority: _Concurrency.TaskPriority
    var registration: TaskRegistration
    var isolation: (any Actor)?
    var cancellation: AsyncStream<Void>
    var finish: @Sendable () async -> Void
  }

  /// Completion follows the current owner while the generation guards replacements.
  private final class TaskOwnership {
    var key: ActiveTaskKey

    init(key: ActiveTaskKey) {
      self.key = key
    }
  }

  private var activeTasks: [ActiveTaskKey: ActiveTask] = [:]
  private var keyByGeneration: [Int: ActiveTaskKey] = [:]
  private var keysByNode: [ViewNodeID: Set<ActiveTaskKey>] = [:]
  private var keyByLogicalTask: [LogicalTaskKey: ActiveTaskKey] = [:]
  private var nextGeneration = 0
  var hostedViewTasks: HostedViewTasks?
  private final class CompletedGenerations: Sendable {
    private let storage = Mutex<[Int]>([])

    func append(_ generation: Int) {
      storage.withLock { $0.append(generation) }
    }

    func drain() -> [Int] {
      storage.withLock { pending in
        guard !pending.isEmpty else { return [] }
        defer { pending.removeAll(keepingCapacity: true) }
        return pending
      }
    }
  }

  private let completedGenerations = CompletedGenerations()
  /// Feeds the run's task scope while a run is in progress; `nil` otherwise.
  private var childSpawner: AsyncStream<ChildJob>.Continuation?
  /// The caller's actor isolation captured by `withTaskScope`.
  private var scopeIsolation: (any Actor)?

  private(set) var isShuttingDown = false
  package private(set) var refusedStartsAfterShutdownCount = 0

  /// Cancels every active task and latches the runner: it refuses later starts.
  func cancelTasksForShutdown() {
    guard !isShuttingDown else { return }
    isShuttingDown = true
    cancelAll()
  }

  /// Refuse before lifecycle registration lookup: shutdown is not a lost task.
  func refuseStartIfShuttingDown() -> Bool {
    guard isShuttingDown else { return false }
    refusedStartsAfterShutdownCount += 1
    return true
  }

  deinit {
    // Owner release is also shutdown: dropping unstructured task handles
    // alone does not cancel the work that they represent.
    for activeTask in activeTasks.values {
      activeTask.handle.cancel()
    }
  }

  func setScopeIsolation(_ isolation: (any Actor)?) -> (any Actor)? {
    let previous = scopeIsolation
    scopeIsolation = isolation
    return previous
  }

  /// Runs `body` with a task scope: every `.task` started while `body` runs is
  /// a child task of the caller's task, so the scope cancels and awaits them
  /// when `body` returns or throws. A task cancelled individually (disappear,
  /// identity churn, shutdown) is cancelled through its own signal. Starts made
  /// outside any scope (manually driven sessions) and those of a hosted
  /// session, whose host awaits them separately, are unstructured
  /// tasks that `cancelTasksForShutdown`/`deinit` cancel.
  func withTaskScope<Result>(
    _ body: () async throws -> Result
  ) async rethrows -> Result {
    let isolation = #isolation
    // A hosted session reports that it stopped before its view tasks have
    // cleaned up, and its host awaits them through `hostedViewTasks`. As
    // children they would hold the run open until then.
    guard hostedViewTasks == nil else {
      scopeIsolation = isolation
      defer {
        scopeIsolation = nil
        cancelAll()
      }
      return try await body()
    }
    let (jobs, spawner) = AsyncStream<ChildJob>.makeStream()
    childSpawner = spawner
    scopeIsolation = isolation
    return try await withBackgroundWorkers(
      [
        {
          await withTaskGroup(of: Void.self) { children in
            for await job in jobs {
              children.addTask(priority: job.priority) {
                await Self.runChild(job)
              }
            }
          }
        }
      ],
      onFinish: {
        childSpawner = nil
        scopeIsolation = nil
        spawner.finish()
        self.cancelAll()
      },
      body
    )
  }

  private static func runChild(_ job: ChildJob) async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        // Removal or shutdown can cancel this task before its first actor
        // turn. A retired operation must not enter user code.
        guard !Task.isCancelled else { return }
        await Self.runRegistration(job.registration, on: job.isolation)
      }
      group.addTask {
        for await _ in job.cancellation { return }
      }
      await group.next()
      group.cancelAll()
      await group.waitForAll()
    }
    await job.finish()
  }

  private static func runRegistration(
    _ registration: TaskRegistration,
    on isolation: isolated (any Actor)?
  ) async {
    await registration.run(on: isolation)
  }

  @discardableResult
  func start(
    viewNodeID: ViewNodeID,
    identity: Identity,
    registration: TaskRegistration,
    isolation: (any Actor)? = nil,
    liveGraphs: LiveViewGraphRegistry? = nil
  ) -> Task<Void, Never>? {
    drainCompletedTasks()
    guard !refuseStartIfShuttingDown() else { return nil }
    let descriptor = registration.descriptor
    let key = ActiveTaskKey(
      identity: descriptor.owner, viewNodeID: viewNodeID, descriptorID: descriptor.id)
    cancel(key: key)

    // A node's viewNodeID can churn — a fresh id for the *same* identity on
    // re-evaluation (e.g. a `TimelineView` re-attaching its `.task` each tick).
    // Without this lookup, the old id's task is left running, and the lifecycle
    // diff can miss the transient disappearance. Keep the lookup per descriptor
    // so sibling task modifiers on the same identity do not cancel each other.
    let logicalKey = LogicalTaskKey(identity: identity, descriptorID: descriptor.id)
    if let staleKey = keyByLogicalTask[logicalKey] {
      cancel(key: staleKey)
    }

    nextGeneration += 1
    let generation = nextGeneration
    let ownership = TaskOwnership(key: key)
    let priority = taskPriority(for: descriptor.priority)
    let handle: TaskHandle
    var unstructured: Task<Void, Never>?
    let finished = completedGenerations
    if let childSpawner {
      let (cancellation, signal) = AsyncStream<Void>.makeStream()
      childSpawner.yield(
        ChildJob(
          priority: priority,
          registration: registration,
          isolation: scopeIsolation,
          cancellation: cancellation,
          finish: {
            finished.append(generation)
          }
        )
      )
      handle = .child(signal)
    } else {
      let targetIsolation = isolation ?? scopeIsolation
      let sessionRegistry = targetIsolation.flatMap { owner in
        liveGraphs.map { ExecutorConfined($0, owner: owner) }
      }
      let task = Task(priority: priority) {
        defer { finished.append(generation) }
        // Removal or shutdown can cancel this task before its first actor turn.
        // A retired operation must not enter user code and read released state.
        guard !Task.isCancelled else { return }
        if let sessionRegistry {
          await LiveViewGraphRegistry.withSession(sessionRegistry) {
            await Self.runRegistration(registration, on: targetIsolation)
          }
        } else {
          await Self.runRegistration(registration, on: targetIsolation)
        }
      }
      unstructured = task
      handle = .unstructured(task)
    }

    if let unstructured {
      hostedViewTasks?.track(unstructured, generation: generation)
    }
    activeTasks[key] = ActiveTask(
      identity: identity,
      descriptor: descriptor,
      generation: generation,
      handle: handle,
      ownership: ownership
    )
    keyByGeneration[generation] = key
    keysByNode[viewNodeID, default: []].insert(key)
    keyByLogicalTask[logicalKey] = key
    return unstructured
  }

  func transfer(
    from source: ViewNodeID,
    to destination: ViewNodeID,
    identity: Identity,
    matching descriptor: TaskDescriptor
  ) {
    guard !isShuttingDown, source != destination else { return }
    let sourceKey = ActiveTaskKey(
      identity: descriptor.owner, viewNodeID: source, descriptorID: descriptor.id)
    let destinationKey = ActiveTaskKey(
      identity: descriptor.owner, viewNodeID: destination, descriptorID: descriptor.id)
    guard let activeTask = activeTasks[sourceKey],
      activeTask.identity == identity, activeTask.descriptor == descriptor
    else { return }
    // A newer destination operation wins. Retire the displaced source rather
    // than overwriting a live handle or leaving work under an obsolete owner.
    guard activeTasks[destinationKey] == nil else {
      cancel(key: sourceKey)
      return
    }
    _ = remove(key: sourceKey)
    activeTask.ownership.key = destinationKey
    activeTasks[destinationKey] = activeTask
    keyByGeneration[activeTask.generation] = destinationKey
    keysByNode[destination, default: []].insert(destinationKey)
    keyByLogicalTask[LogicalTaskKey(identity: identity, descriptorID: descriptor.id)] =
      destinationKey
  }

  func cancel(
    viewNodeID: ViewNodeID,
    matching descriptor: TaskDescriptor? = nil
  ) {
    guard !isShuttingDown else { return }
    if let descriptor {
      let key = ActiveTaskKey(
        identity: descriptor.owner, viewNodeID: viewNodeID, descriptorID: descriptor.id)
      if activeTasks[key]?.descriptor == descriptor {
        cancel(key: key)
      } else if let identity = descriptor.owner,
        let previousKey = keyByLogicalTask[
          LogicalTaskKey(identity: identity, descriptorID: descriptor.id)],
        activeTasks[previousKey]?.descriptor == descriptor
      {
        // Identity claimants may migrate after the task starts. The complete
        // descriptor still identifies the old operation, never a replacement.
        cancel(key: previousKey)
      }
      return
    }
    for key in keysByNode[viewNodeID] ?? [] {
      cancel(key: key)
    }
  }

  private func cancel(key: ActiveTaskKey) {
    guard let activeTask = remove(key: key) else {
      return
    }
    activeTask.handle.cancel()
  }

  private func remove(key: ActiveTaskKey) -> ActiveTask? {
    guard let activeTask = activeTasks.removeValue(forKey: key) else { return nil }
    keyByGeneration.removeValue(forKey: activeTask.generation)
    keysByNode[key.viewNodeID]?.remove(key)
    if keysByNode[key.viewNodeID]?.isEmpty == true {
      keysByNode.removeValue(forKey: key.viewNodeID)
    }
    keyByLogicalTask.removeValue(
      forKey: LogicalTaskKey(identity: activeTask.identity, descriptorID: key.descriptorID))
    return activeTask
  }

  func cancelAll() {
    drainCompletedTasks()
    let tasks = activeTasks.values.map(\.handle)
    activeTasks.removeAll(keepingCapacity: true)
    keyByGeneration.removeAll(keepingCapacity: true)
    keysByNode.removeAll(keepingCapacity: true)
    keyByLogicalTask.removeAll(keepingCapacity: true)
    for task in tasks {
      task.cancel()
    }
  }

  package var activeTaskDescriptors: [Identity: [TaskDescriptor]] {
    drainCompletedTasks()
    return activeTasks.values.reduce(into: [Identity: [TaskDescriptor]]()) { partial, task in
      partial[task.identity, default: []].append(task.descriptor)
    }
  }

  /// Raw count of live task handles (keyed by `viewNodeID` plus task
  /// descriptor). Used by tests to detect tasks that should have been cancelled.
  package var activeTaskCount: Int {
    drainCompletedTasks()
    return activeTasks.count
  }

  private func drainCompletedTasks() {
    for generation in completedGenerations.drain() {
      hostedViewTasks?.finished(generation: generation)
      guard let key = keyByGeneration[generation] else { continue }
      finish(key: key, generation: generation)
    }
  }

  private func finish(
    key: ActiveTaskKey,
    generation: Int
  ) {
    guard activeTasks[key]?.generation == generation else {
      return
    }
    _ = remove(key: key)
  }

  private func taskPriority(
    for priority: ViewTaskPriority
  ) -> TaskPriority {
    switch priority {
    case .userInitiated:
      return .userInitiated
    case .high:
      return .high
    case .medium:
      return .medium
    case .low:
      return .low
    case .background:
      return .background
    }
  }
}

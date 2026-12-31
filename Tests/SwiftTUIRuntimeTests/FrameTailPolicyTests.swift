import Foundation
@_spi(Testing) import SwiftTUITestSupport
import Synchronization
import Testing

@testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// A task executor that counts the jobs it runs and hands them to the global
/// concurrent executor's threads; it owns no thread.
private final class CountingTaskExecutor: TaskExecutor {
  private let jobCount = Atomic<Int>(0)

  var count: Int {
    jobCount.load(ordering: .relaxed)
  }

  func enqueue(_ job: consuming ExecutorJob) {
    jobCount.add(1, ordering: .relaxed)
    globalConcurrentExecutor.enqueue(job)
  }
}

private struct FrameTailPolicyFixture: View {
  var selected: Int

  var body: some View {
    VStack(alignment: .leading) {
      Text("selected \(selected)")
      HStack {
        ForEach(0..<6, id: \.self) { column in
          Text(column == selected % 6 ? "[\(column)]" : " \(column) ")
        }
      }
      ForEach(0..<12, id: \.self) { row in
        Text("row \(row)" + String(repeating: "*", count: (row + selected) % 5))
      }
    }
  }
}

/// Lazy rows past the worker-snapshot budget keep a live source, so the tail
/// lays out inline under every policy.
private struct FrameTailPolicyLazyFixture: View {
  var selected: Int

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading) {
        ForEach(0..<200, id: \.self) { row in
          Text(row == selected ? "> row \(row)" : "  row \(row)")
        }
      }
    }
  }
}

@MainActor
@Suite(.serialized)
struct FrameTailPolicyTests {
  private static let proposal = ProposedSize(width: .finite(40), height: .finite(10))

  @Test("the policy places a frame inline or on its pool")
  func placement() {
    let executor = CountingTaskExecutor()
    #expect(!FrameTailPolicy.inline.placement(resolvedNodeCount: 10_000).offloads)
    #expect(!FrameTailPolicy.adaptive(inlineBelow: 100).placement(resolvedNodeCount: 99).offloads)
    #expect(FrameTailPolicy.adaptive(inlineBelow: 100).placement(resolvedNodeCount: 100).offloads)
    guard case .pool(let pooled) = FrameTailPolicy.pool(executor).placement(resolvedNodeCount: 0)
    else {
      Issue.record("a pool policy placed a frame inline")
      return
    }
    #expect(pooled === executor)
    #expect(FrameTailPolicy.pool(executor) == .pool(executor))
    #expect(FrameTailPolicy.pool(executor) != .pool(CountingTaskExecutor()))
    #expect(FrameTailPolicy.adaptive(inlineBelow: 3) == .adaptive(inlineBelow: 3))
    #if os(WASI)
      #expect(FrameTailPolicy.default == .inline)
    #else
      #expect(FrameTailPolicy.default == .pool(FrameTailPolicy.sharedPool))
    #endif
    #expect(SessionConfiguration.default.frameTail == .default)
  }

  @Test(
    "every policy renders the same text as the synchronous tail",
    arguments: [
      FrameTailPolicy.inline, .adaptive(inlineBelow: 30), .adaptive(inlineBelow: 1_000_000),
      .pool(FrameTailPolicy.sharedPool), .pool(CountingTaskExecutor()),
    ]
  )
  func policiesRenderIdenticalText(policy: FrameTailPolicy) async {
    let reference = DefaultRenderer()
    let candidate = DefaultRenderer()
    candidate.frameTailPolicy = policy
    for selected in [0, 3, 3, 7, 1] {
      let expected = reference.render(
        FrameTailPolicyFixture(selected: selected),
        proposal: Self.proposal
      )
      let actual = await candidate.renderAsync(
        FrameTailPolicyFixture(selected: selected),
        proposal: Self.proposal
      )
      #expect(actual.rasterSurface.lines == expected.rasterSurface.lines)
    }
    for selected in [0, 4, 150, 2] {
      let expected = reference.render(
        FrameTailPolicyLazyFixture(selected: selected),
        proposal: Self.proposal
      )
      let actual = await candidate.renderAsync(
        FrameTailPolicyLazyFixture(selected: selected),
        proposal: Self.proposal
      )
      #expect(actual.rasterSurface.lines == expected.rasterSurface.lines)
    }
  }

  @Test("an inline policy runs no tail job on an executor; a pool policy runs them on its pool")
  func inlinePolicyRunsNothingOnThePool() async {
    let executor = CountingTaskExecutor()
    let inline = DefaultRenderer()
    inline.frameTailPolicy = .adaptive(inlineBelow: .max)
    _ = await inline.renderAsync(FrameTailPolicyFixture(selected: 1), proposal: Self.proposal)
    // An adaptive policy's pool is the shared one, never this executor.
    #expect(executor.count == 0)

    let pooled = DefaultRenderer()
    pooled.frameTailPolicy = .pool(executor)
    _ = await pooled.renderAsync(FrameTailPolicyFixture(selected: 1), proposal: Self.proposal)
    // Layout and raster each start on the pool.
    #expect(executor.count >= 2)
  }

  @Test("renderers share one pool and own no thread of their own")
  func renderersShareOnePool() async {
    let executor = CountingTaskExecutor()
    let renderers = (0..<24).map { _ in DefaultRenderer() }
    for renderer in renderers {
      renderer.frameTailPolicy = .pool(executor)
    }
    for (index, renderer) in renderers.enumerated() {
      let snapshot = await renderer.renderAsync(
        FrameTailPolicyFixture(selected: index),
        proposal: Self.proposal
      )
      #expect(snapshot.rasterSurface.lines.first?.contains("selected \(index)") == true)
    }
    // Every renderer's layout and raster jobs ran on the one shared executor.
    #expect(executor.count >= renderers.count * 2)
  }

  @Test("a queued layout job cancelled before start leaves a busy lane at once")
  func cancelledQueuedJobLeavesBusyLane() async {
    for placement in [FrameTailPlacement.inline, .pool(FrameTailPolicy.sharedPool)] {
      let executor = FrameTailExecutor()
      let gate = AsyncFrameTailBlockingGate()
      let ran = Atomic<Bool>(false)
      async let blocker: Void = executor.runLayoutLaneJob { gate.beforeRaster() }
      await gate.waitUntilBlocked()

      let token = FrameTailJobCancellationToken()
      async let queued = executor.timedLayout(
        placement: placement,
        clock: nil,
        cancellationToken: token
      ) {
        ran.store(true, ordering: .relaxed)
        return 1
      }
      while executor.queuedLayoutJobCount == 0 {
        await Task.yield()
      }
      #expect(token.cancelBeforeStart())
      // Returns while the lane is still held by the blocked job.
      #expect(await queued.value == nil)
      #expect(executor.queuedLayoutJobCount == 0)
      gate.release()
      await blocker
      let didRun = ran.load(ordering: .relaxed)
      #expect(!didRun)
    }
  }

  @Test("layout jobs run one at a time in arrival order")
  func layoutLaneIsSerialAndOrdered() async {
    let executor = FrameTailExecutor()
    let gate = AsyncFrameTailBlockingGate()
    let order = Mutex<[Int]>([])
    async let blocker: Void = executor.runLayoutLaneJob { gate.beforeRaster() }
    await gate.waitUntilBlocked()

    let first = FrameTailJobCancellationToken()
    let second = FrameTailJobCancellationToken()
    async let firstResult = executor.timedLayout(
      placement: .pool(FrameTailPolicy.sharedPool),
      clock: nil,
      cancellationToken: first
    ) {
      order.withLock { $0.append(1) }
      return 1
    }
    while executor.queuedLayoutJobCount < 1 {
      await Task.yield()
    }
    async let secondResult = executor.timedLayout(
      placement: .pool(FrameTailPolicy.sharedPool),
      clock: nil,
      cancellationToken: second
    ) {
      order.withLock { $0.append(2) }
      return 2
    }
    while executor.queuedLayoutJobCount < 2 {
      await Task.yield()
    }
    #expect(first.currentState == .queued)
    #expect(second.currentState == .queued)
    gate.release()
    await blocker
    #expect(await firstResult.value == 1)
    #expect(await secondResult.value == 2)
    #expect(order.withLock { $0 } == [1, 2])
  }

  @Test("frame-tail sources use no Dispatch and spawn no unstructured task")
  func frameTailSourcesAreStructured() throws {
    let root = try repositoryRoot()
    for name in [
      "FrameTailExecutor.swift", "FrameTailLane.swift", "FrameTailPolicy.swift",
      "FrameTailRenderer.swift", "DefaultRendererFrameTailCoordinator.swift",
    ] {
      let source = try String(
        contentsOf: root.appendingPathComponent("Sources/SwiftTUIRuntime/Rendering/\(name)"),
        encoding: .utf8
      )
      #expect(!source.contains("import Dispatch"), "\(name) imports Dispatch")
      #expect(!source.contains("DispatchQueue"), "\(name) uses a DispatchQueue")
      #expect(!source.contains("Task {"), "\(name) spawns an unstructured task")
      #expect(!source.contains("Task.detached"), "\(name) spawns a detached task")
    }
  }
}

private func repositoryRoot() throws -> URL {
  var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  while directory.path != "/" {
    if FileManager.default.fileExists(
      atPath: directory.appendingPathComponent("Package.swift").path
    ) {
      return directory
    }
    directory.deleteLastPathComponent()
  }
  throw FrameTailPolicySourceError.missingPackageRoot
}

private enum FrameTailPolicySourceError: Error {
  case missingPackageRoot
}

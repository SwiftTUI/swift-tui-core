@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime

@MainActor
private final class ScopeEvents {
  var events: [String] = []
}

@MainActor
@Suite("Task runner structured scope", .timeLimit(.minutes(1)))
struct TaskRunnerStructuredScopeTests {
  private static func parked(
    _ descriptor: TaskDescriptor,
    started: AsyncStream<Void>.Continuation,
    log: ScopeEvents,
    label: String
  ) -> TaskRegistration {
    TaskRegistration(descriptor: descriptor) {
      started.yield()
      await suspendUntilCancelled()
      log.events.append("\(label) cancelled")
    }
  }

  @Test("the run's end cancels and awaits a `.task` started inside the scope")
  func scopeEndCancelsTasks() async {
    let runner = TaskRunner()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let log = ScopeEvents()
    let descriptor = TaskDescriptor(id: "work", priority: .medium)
    let registration = Self.parked(descriptor, started: signal, log: log, label: "work")

    await runner.withTaskScope {
      let handle = runner.start(
        viewNodeID: .init(rawValue: 1),
        identity: Identity(components: ["scoped"]),
        registration: registration
      )
      #expect(handle == nil)
      var iterator = started.makeAsyncIterator()
      await iterator.next()
      #expect(runner.activeTaskCount == 1)
    }

    #expect(log.events == ["work cancelled"])
    #expect(runner.activeTaskCount == 0)
  }

  @Test("cancelling one scoped task leaves its sibling running until the scope ends")
  func individualCancelInsideScope() async {
    let runner = TaskRunner()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let log = ScopeEvents()
    let first = TaskDescriptor(id: "first", priority: .medium)
    let second = TaskDescriptor(id: "second", priority: .medium)
    let firstRegistration = Self.parked(first, started: signal, log: log, label: "first")
    let secondRegistration = Self.parked(second, started: signal, log: log, label: "second")

    await runner.withTaskScope {
      runner.start(
        viewNodeID: .init(rawValue: 1),
        identity: Identity(components: ["a"]),
        registration: firstRegistration
      )
      runner.start(
        viewNodeID: .init(rawValue: 2),
        identity: Identity(components: ["b"]),
        registration: secondRegistration
      )
      var iterator = started.makeAsyncIterator()
      await iterator.next()
      await iterator.next()
      runner.cancel(viewNodeID: .init(rawValue: 1), matching: first)
      while !log.events.contains("first cancelled") { await Task.yield() }
      #expect(log.events == ["first cancelled"])
      #expect(runner.activeTaskCount == 1)
    }

    #expect(log.events == ["first cancelled", "second cancelled"])
    #expect(runner.activeTaskCount == 0)
  }

  @Test("a scoped task that finishes on its own leaves the registry")
  func completedScopedTaskIsRetired() async {
    let runner = TaskRunner()
    let log = ScopeEvents()
    let descriptor = TaskDescriptor(id: "quick", priority: .medium)
    await runner.withTaskScope {
      runner.start(
        viewNodeID: .init(rawValue: 1),
        identity: Identity(components: ["quick"]),
        registration: TaskRegistration(descriptor: descriptor) { log.events.append("ran") }
      )
      while runner.activeTaskCount > 0 { await Task.yield() }
    }
    #expect(log.events == ["ran"])
  }
}

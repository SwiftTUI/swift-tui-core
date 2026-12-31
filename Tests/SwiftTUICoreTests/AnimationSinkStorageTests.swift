import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph

@MainActor
@Suite("Animation sink storage")
struct AnimationSinkStorageTests {
  @Test("the registration override is scoped: bound inside withSink, unbound outside")
  func registrationOverrideIsScoped() throws {
    // F116: the `static weak var` fallback (assigned only from tests — the
    // last-bound-global anti-pattern) is deleted; outside a binding there is
    // deliberately NO override.
    let sink = RecordingAnimationSink()

    let observedInside = AnimationRegistrationStorage.withSink(sink) {
      sinkID(AnimationRegistrationStorage.boundSink)
    }

    #expect(observedInside == ObjectIdentifier(sink))
    #expect(!AnimationRegistrationStorage.isBound)
    #expect(AnimationRegistrationStorage.boundSink == nil)
  }

  @Test("a nil override hides an enclosing one")
  func nilOverrideHidesEnclosingOne() throws {
    let sink = RecordingAnimationSink()

    let hidden = AnimationRegistrationStorage.withSink(sink) {
      AnimationRegistrationStorage.withSink(nil) {
        (AnimationRegistrationStorage.isBound, sinkID(AnimationRegistrationStorage.boundSink))
      }
    }

    #expect(hidden.0)
    #expect(hidden.1 == nil)
  }

  @Test("session sinks are isolated across concurrent tasks")
  func sessionSinksAreIsolatedAcrossConcurrentTasks() async throws {
    let first = RecordingAnimationSink()
    let second = RecordingAnimationSink()
    let firstGraph = ViewGraph()
    let secondGraph = ViewGraph()
    firstGraph.sessionSinks.bindAnimationSinks(first)
    secondGraph.sessionSinks.bindAnimationSinks(second)

    let firstScope = firstGraph.stateGraphScopeID
    let secondScope = secondGraph.stateGraphScopeID
    async let firstObserved = SessionGraphScope.$current.withValue(firstScope) {
      await Task.yield()
      return await MainActor.run { sessionRegistrationSinkID() }
    }
    async let secondObserved = SessionGraphScope.$current.withValue(secondScope) {
      await Task.yield()
      return await MainActor.run { sessionRegistrationSinkID() }
    }

    let (firstID, secondID) = await (firstObserved, secondObserved)

    #expect(firstID == ObjectIdentifier(first))
    #expect(secondID == ObjectIdentifier(second))
    #expect(sessionRegistrationSinkID() == nil)
    withExtendedLifetime((firstGraph, secondGraph)) {}
  }

  @Test("completion and transition overrides are scoped")
  func completionAndTransitionOverridesAreScoped() throws {
    let sink = RecordingAnimationSink()

    let observedCompletion = AnimationCompletionStorage.withSink(sink) {
      sinkID(AnimationCompletionStorage.boundSink)
    }
    let observedTransition = TransitionRegistrationStorage.withSink(sink) {
      sinkID(TransitionRegistrationStorage.boundSink)
    }

    #expect(observedCompletion == ObjectIdentifier(sink))
    #expect(observedTransition == ObjectIdentifier(sink))
    #expect(!AnimationCompletionStorage.isBound)
    #expect(!TransitionRegistrationStorage.isBound)
  }
}

@MainActor
private func sessionRegistrationSinkID() -> ObjectIdentifier? {
  sinkID(
    SessionGraphScope.current
      .flatMap { LiveViewGraphRegistry.mainActor.graph(for: $0) }?
      .sessionSinks.animationRegistration
  )
}

private final class RecordingAnimationSink:
  AnimationRegistrationSink, AnimationCompletionSink, TransitionRegistrationSink
{
  func registerAnimationBox(_: AnimationBox, payload _: any Sendable) {}

  func registerCompletion(
    batchID _: AnimationBatchID,
    barrier _: AnimationCompletionBarrier = .logicallyComplete,
    closure _: @escaping () -> Void
  ) {}

  func registerTransition(
    for _: Identity,
    transition _: any Sendable
  ) {}
}

private func sinkID(
  _ sink: (any AnimationRegistrationSink)?
) -> ObjectIdentifier? {
  guard let sink else { return nil }
  return ObjectIdentifier(sink)
}

private func sinkID(
  _ sink: (any AnimationCompletionSink)?
) -> ObjectIdentifier? {
  guard let sink else { return nil }
  return ObjectIdentifier(sink)
}

private func sinkID(
  _ sink: (any TransitionRegistrationSink)?
) -> ObjectIdentifier? {
  guard let sink else { return nil }
  return ObjectIdentifier(sink)
}

@testable import SwiftTUIGraph
@testable import SwiftTUIRuntime

/// Runs `body` as a task of `renderer`'s own session, without a run loop: the
/// graph's sinks, its session scope and its registry are bound to the task, so
/// they follow it across suspensions and cannot leak between tests.
@MainActor
func withAnimationSinks<R>(
  _ renderer: DefaultRenderer,
  _ body: () async throws -> R
) async rethrows -> R {
  let graph = renderer.viewGraph
  graph.sessionSinks.bindAnimationSinks(renderer.internalAnimationController)
  return try await LiveViewGraphRegistry.withSession(graph.liveGraphs, owner: MainActor.shared) {
    try await SessionGraphScope.$current.withValue(graph.stateGraphScopeID) {
      try await body()
    }
  }
}

/// Synchronous variant for tests whose driving is entirely synchronous: binds
/// the sinks on this thread for `body`.
@MainActor
func withAnimationSinks<R>(
  _ controller: AnimationController,
  _ body: () throws -> R
) rethrows -> R {
  try AnimationRegistrationStorage.withSink(controller) {
    try TransitionRegistrationStorage.withSink(controller) {
      try AnimationCompletionStorage.withSink(controller) {
        try body()
      }
    }
  }
}

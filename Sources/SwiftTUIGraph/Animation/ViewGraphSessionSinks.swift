/// The animation and announcement sinks of the session a graph belongs to.
///
/// The runtime binds them when it binds a graph to its session (a run
/// starting, a frame rendering), and the authoring layer reads them through
/// the graph rather than through task locals: a sink is a confined,
/// non-`Sendable` object of the session, so it cannot ride a task local.
///
/// Every reference is weak. The session owns its controller and its run
/// loop, and the graph must not keep either alive.
package final class ViewGraphSessionSinks {
  package weak var animationRegistration: (any AnimationRegistrationSink)?
  package weak var transitionRegistration: (any TransitionRegistrationSink)?
  package weak var animationCompletion: (any AnimationCompletionSink)?
  /// Bound only while an asynchronous frame renders, to that frame's
  /// controller draft.
  package weak var animatableValue: (any AnimatableValueSink)?
  /// The accessibility-announcement sink. Its protocol belongs to the
  /// authoring layer, which casts it back.
  package weak var accessibilityAnnouncement: AnyObject?

  package init() {}

  /// Binds the registration, transition and completion sinks to `sink`.
  package func bindAnimationSinks<Sink>(_ sink: Sink)
  where Sink: AnimationRegistrationSink & TransitionRegistrationSink & AnimationCompletionSink {
    animationRegistration = sink
    transitionRegistration = sink
    animationCompletion = sink
  }
}

@available(*, unavailable)
extension ViewGraphSessionSinks: Sendable {}

/// The graph of the session whose work the current task does.
///
/// A run binds it for its task, so event dispatch, frames, and the `.task`
/// bodies those frames start (an unstructured `Task` copies the creating
/// task's locals) all reach their session's sinks
/// (``ViewGraph/sessionSinks``). The scope is a `Sendable` token, never the
/// graph or a sink: the graph is recovered in the reader's own isolation
/// domain through its ``LiveViewGraphRegistry``.
package enum SessionGraphScope {
  @TaskLocal package static var current: StateGraphScopeID?
}

/// The session graph whose input this thread is dispatching synchronously.
///
/// A run loop binds its own graph around each event it dispatches, so a
/// handler's `withAnimation` completion or announcement whose writes name no
/// graph (an `@Observable` model) still reaches its session's sinks, with no
/// registry lookup. The binding is thread-scoped: it covers the synchronous
/// dispatch only, and a `Task` the handler starts does not inherit it.
package enum SessionDispatchScope {
  private static let slot = ThreadScopedReference<ViewGraph>()

  package static var current: ViewGraph? {
    slot.current
  }

  package static func withGraph<Result>(
    _ graph: ViewGraph,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(graph, body)
  }
}

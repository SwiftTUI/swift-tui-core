import SwiftTUICore

/// The animation and announcement sinks the authoring layer registers with.
///
/// A sink comes from the innermost synchronous override on this thread (a
/// frame head binds its controller draft, a transition body evaluated outside
/// the graph binds none), else from the session the current task works for:
/// ``ViewGraphSessionSinks`` on the graph ``SessionGraphScope`` names. A
/// bound `nil` override hides the session's sink.
package enum SessionSinkLookup {
  /// The graph of the session the current task works for, if it is live.
  /// The scope resolves in the registry serving lookups here, else in the
  /// registry of the graph the node context names; never a process-wide one.
  package static var sessionGraph: ViewGraph? {
    guard let scope = SessionGraphScope.current else {
      return nil
    }
    let registry = LiveViewGraphRegistry.current ?? nodeContextGraph?.liveGraphs
    return registry?.graph(for: scope)
  }

  /// The graph the node context names, with no registry lookup: the node
  /// resolving now, or the view whose action or handler is running (its
  /// authoring scope holds the node weakly), else the session dispatching
  /// input on this thread.
  package static var nodeContextGraph: ViewGraph? {
    ViewNodeContext.current?.ownerGraph ?? currentStateOwnerScope()?.viewNode?.ownerGraph
      ?? SessionDispatchScope.current
  }

  /// The completion sink a scope whose writes named no graph-side sink falls
  /// back to: the bound override, else the node context's session, else the
  /// session the current task works for.
  package static var fallbackAnimationCompletion: (any AnimationCompletionSink)? {
    if AnimationCompletionStorage.isBound {
      return AnimationCompletionStorage.boundSink
    }
    return nodeContextGraph?.sessionSinks.animationCompletion
      ?? sessionGraph?.sessionSinks.animationCompletion
  }

  package static var animationRegistration: (any AnimationRegistrationSink)? {
    if AnimationRegistrationStorage.isBound {
      return AnimationRegistrationStorage.boundSink
    }
    return sessionGraph?.sessionSinks.animationRegistration
  }

  package static var transitionRegistration: (any TransitionRegistrationSink)? {
    if TransitionRegistrationStorage.isBound {
      return TransitionRegistrationStorage.boundSink
    }
    return sessionGraph?.sessionSinks.transitionRegistration
  }

  package static var animationCompletion: (any AnimationCompletionSink)? {
    if AnimationCompletionStorage.isBound {
      return AnimationCompletionStorage.boundSink
    }
    return sessionGraph?.sessionSinks.animationCompletion
  }

  package static var animatableValue: (any AnimatableValueSink)? {
    if AnimatableValueStorage.isBound {
      return AnimatableValueStorage.boundSink
    }
    return sessionGraph?.sessionSinks.animatableValue
  }

  package static var accessibilityAnnouncement: (any AccessibilityAnnouncementSink)? {
    if AccessibilityAnnouncementStorage.isBound,
      let sink = AccessibilityAnnouncementStorage.boundSink
    {
      return sink
    }
    return sessionGraph?.sessionSinks.accessibilityAnnouncement
      as? any AccessibilityAnnouncementSink
  }
}

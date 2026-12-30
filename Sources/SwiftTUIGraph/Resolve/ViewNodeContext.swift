/// The view node whose evaluation is running on the current thread.
///
/// Bound only by synchronous scopes (``withValue(_:_:)``,
/// ``withCurrentValue(_:_:)``), so it lives in a thread-confined slot rather
/// than a process-wide static or a task local: each session's resolve sees
/// only its own node, and a child task created during an evaluation does not
/// inherit it. See ``ThreadScopedReference``.
package enum ViewNodeContext {
  private static let slot = ThreadScopedReference<ViewNode>()

  package static var current: ViewNode? {
    slot.current
  }

  /// Runs `body` with the node under evaluation on this thread, or returns
  /// `nil` outside any evaluation.
  @discardableResult
  package static func withEvaluatingNode<Result>(
    _ body: (ViewNode) -> Result
  ) -> Result? {
    current.map(body)
  }

  package static func withValue<Result>(
    _ node: ViewNode?,
    _ apply: () -> Result
  ) -> Result {
    node?.beginRegistrationCapture()
    defer {
      node?.endRegistrationCapture()
    }
    return withCurrentValue(node, apply)
  }

  package static func withCurrentValue<Result>(
    _ node: ViewNode?,
    _ apply: () -> Result
  ) -> Result {
    node?.openStateSlotClaimWindowIfIdle()
    return slot.withValue(node, apply)
  }
}

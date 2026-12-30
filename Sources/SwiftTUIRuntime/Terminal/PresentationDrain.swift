/// The write loop of a presentation surface whose frames go through a
/// newest-frame-wins mailbox: the loop performs the blocking writes off the
/// run loop's executor, one batch at a time, until its task is cancelled.
///
/// The owner runs ``run`` in exactly one child task (``RunLoop`` runs it in
/// its run's task group) and cancels that task to end it. Cancellation bounds
/// the write in progress and flushes what is still pending before the loop
/// returns. While no loop runs, the surface writes inline.
package struct PresentationDrain: Sendable {
  package let run: @Sendable () async -> Void

  package init(run: @escaping @Sendable () async -> Void) {
    self.run = run
  }
}

/// A presentation surface that can hand its writes to a ``PresentationDrain``
/// task. Wrapping surfaces forward to the surface they wrap.
package protocol AsynchronousPresentationWriting: AnyObject {
  /// Routes later frames to a drain loop and returns it, or `nil` when the
  /// surface writes synchronously. The caller must run the returned loop:
  /// frames submitted after this call wait for it.
  func attachPresentationDrain() -> PresentationDrain?
}

extension HostMetricsProvider {
  /// The drain loop of this surface, if it writes asynchronously.
  package func attachPresentationDrainIfSupported() -> PresentationDrain? {
    (self as? any AsynchronousPresentationWriting)?.attachPresentationDrain()
  }
}

/// Runs `body` with `surface`'s drain loop in a child task, then cancels the
/// loop and waits for it to flush. For callers that present outside
/// ``RunLoop/run()`` (tests of a host on its own) and want the run's
/// asynchronous writes.
package func withPresentationDrain<Result>(
  of surface: any AsynchronousPresentationWriting,
  _ body: () async throws -> Result
) async throws -> Result {
  guard let drain = surface.attachPresentationDrain() else {
    return try await body()
  }
  return try await withBackgroundWorkers(
    [{ await drain.run() }],
    body
  )
}

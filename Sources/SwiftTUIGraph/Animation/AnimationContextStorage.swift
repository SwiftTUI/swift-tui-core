/// The transaction a synchronous `withAnimation` / `withTransaction` scope
/// binds for its body: the animation intent and metadata each state write
/// inside the body threads onto its invalidation.
package struct AnimationTransactionContext: Sendable {
  package var request: AnimationRequest = .inherit
  /// Explicit transaction scopes also exist when every field is default.
  /// Binding-stored intent must yield to those scopes without inspecting
  /// metadata values as a proxy for whether a scope was opened.
  package var isExplicitTransactionScope = false
  /// The batch ID of the innermost enclosing completion-bearing scope, or
  /// `nil` at the root. State writes thread it alongside the animation
  /// request so every animation in the batch resolves to its completions.
  package var batchID: AnimationBatchID?
  /// Continuity metadata, threaded onto invalidation segments so
  /// resolve-time transforms below the written subtree can observe it.
  package var isContinuous = false
  /// Custom `TransactionKey` values, threaded like `isContinuous`.
  package var customValues: [ObjectIdentifier: AnyHashableSendable] = [:]
  /// `Transaction.tracksVelocity`. Unlike continuity it is
  /// animation-explicit: a write under it must reach the animation controller
  /// so the value can be sampled into the velocity channel.
  package var tracksVelocity = false

  package init() {}
}

/// The transaction of the innermost synchronous `withAnimation` /
/// `withTransaction` scope on this thread (SwiftUI's model).
///
/// The scope is synchronous and caller-isolated, so a thread-scoped binding
/// covers exactly its body: no registry lookup, and a `Task` the body starts
/// does not inherit the transaction. Each state write reads the transaction
/// here and forwards it to its own graph (its carried route), and hands the
/// scope's pending completions to that graph's sink
/// (``PendingAnimationCompletionBatch``).
package enum AnimationContextStorage {
  private static let slot = ThreadScopedValue<AnimationTransactionContext>()
  private static let completionSlot = ThreadScopedReference<PendingAnimationCompletionBatch>()

  package static var current: AnimationTransactionContext {
    slot.current ?? AnimationTransactionContext()
  }

  package static var currentRequest: AnimationRequest { current.request }
  package static var isExplicitTransactionScope: Bool { current.isExplicitTransactionScope }
  package static var currentBatchID: AnimationBatchID? { current.batchID }
  package static var currentIsContinuous: Bool { current.isContinuous }
  package static var currentCustomValues: [ObjectIdentifier: AnyHashableSendable] {
    current.customValues
  }
  package static var currentTracksVelocity: Bool { current.tracksVelocity }

  /// The completion batch of the innermost completion-bearing scope on this
  /// thread, or `nil`.
  package static var currentCompletionBatch: PendingAnimationCompletionBatch? {
    completionSlot.current
  }

  /// Runs `body` with the current transaction changed by `update`.
  package static func withContext<Result>(
    _ update: (inout AnimationTransactionContext) -> Void,
    _ body: () throws -> Result
  ) rethrows -> Result {
    var context = current
    update(&context)
    return try slot.withValue(context, body)
  }

  /// Runs `body` with `batch` as the innermost completion batch and its ID
  /// threaded onto every write.
  package static func withCompletionBatch<Result>(
    _ batch: PendingAnimationCompletionBatch,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try completionSlot.withValue(batch) {
      try withContext({ $0.batchID = batch.batchID }, body)
    }
  }

  /// Hands the innermost completion batch to the sink of the graph a write
  /// was just submitted to. `sink` is the frame-scoped override when one is
  /// bound, else that graph's session sink; `nil` when the write has no
  /// graph-side sink in reach (an observation fire, a runtime container).
  package static func noteSubmittedWrite(to sink: (any AnimationCompletionSink)?) {
    completionSlot.current?.noteSubmittedWrite(to: sink)
  }

  /// The completion sink for a write to `graph`: the frame-scoped override
  /// when one is bound on this thread, else the graph's session sink, else
  /// the sink of the session the current task works for, found in the
  /// written graph's own registry (a host that drives a graph without binding
  /// its sinks).
  package static func completionSink(for graph: ViewGraph?) -> (any AnimationCompletionSink)? {
    if AnimationCompletionStorage.isBound {
      return AnimationCompletionStorage.boundSink
    }
    guard let graph else {
      return nil
    }
    if let sink = graph.sessionSinks.animationCompletion {
      return sink
    }
    return SessionGraphScope.current
      .flatMap { graph.liveGraphs.graph(for: $0) }?
      .sessionSinks.animationCompletion
  }
}

/// One completion-bearing scope's completions, waiting for the first write
/// that names a graph.
///
/// The closures are caller-isolated and non-`Sendable`: they stay in the
/// scope's isolation domain, and reach the sink of the graph the scope's
/// first write targets (the writer's own graph, through its carried route),
/// which fires them in that same domain. A scope whose writes reach no sink
/// hands them to `fallback` at ``finish(fallback:)``, or runs them right
/// after the body when there is none.
package final class PendingAnimationCompletionBatch {
  package struct Entry {
    package var barrier: AnimationCompletionBarrier
    package var closure: () -> Void

    package init(barrier: AnimationCompletionBarrier, closure: @escaping () -> Void) {
      self.barrier = barrier
      self.closure = closure
    }
  }

  package let batchID: AnimationBatchID
  private var entries: [Entry]
  private var deliveredSink: (any AnimationCompletionSink)?
  /// Whether a write inside the scope submitted an animation-aware
  /// invalidation carrying this batch.
  package private(set) var didSubmitInvalidation = false

  package init(batchID: AnimationBatchID, entries: [Entry]) {
    self.batchID = batchID
    self.entries = entries
  }

  package func noteSubmittedWrite(to sink: (any AnimationCompletionSink)?) {
    didSubmitInvalidation = true
    guard deliveredSink == nil, let sink else {
      return
    }
    deliver(to: sink)
  }

  private func deliver(to sink: any AnimationCompletionSink) {
    deliveredSink = sink
    let entries = self.entries
    self.entries = []
    for entry in entries {
      sink.registerCompletion(batchID: batchID, barrier: entry.barrier, closure: entry.closure)
    }
  }

  /// Ends the scope. Completions no write delivered go to `fallback` (the
  /// frame-scoped or session sink in reach), which finishes the batch at
  /// once when nothing was submitted. With no sink, a scope that submitted
  /// nothing runs them now, after the body; one whose writes reached only a
  /// sink-less invalidator (no running session) drops them, as nothing can
  /// tell when its animations end.
  package func finish(fallback: @autoclosure () -> (any AnimationCompletionSink)?) {
    if deliveredSink != nil {
      return
    }
    if let sink = fallback() {
      deliver(to: sink)
      if !didSubmitInvalidation {
        sink.finishEmptyCompletionScope(batchID: batchID)
      }
      return
    }
    guard !didSubmitInvalidation else {
      entries = []
      return
    }
    let entries = self.entries
    self.entries = []
    for entry in entries {
      entry.closure()
    }
  }
}

@available(*, unavailable)
extension PendingAnimationCompletionBatch: Sendable {}

/// Internal completion barrier carried across the graph/runtime boundary.
package enum AnimationCompletionBarrier: Sendable, Equatable {
  case logicallyComplete
  case removed
}

/// Sink used by the View-layer `withAnimation` to register completion
/// closures with the animation controller.  The controller fires the
/// closure once every animation and every removal overlay tagged with
/// the batch ID has drained.
package protocol AnimationCompletionSink: AnyObject {
  func registerCompletion(
    batchID: AnimationBatchID,
    barrier: AnimationCompletionBarrier,
    closure: @escaping () -> Void
  )
  func finishEmptyCompletionScope(batchID: AnimationBatchID)
}

extension AnimationCompletionSink {
  package func finishEmptyCompletionScope(batchID: AnimationBatchID) {}
}

package enum AnimationCompletionStorage {
  // A frame-scoped override, bound only by synchronous scopes (a frame
  // head's draft, a transition body evaluated outside the graph). Outside
  // one, the sink is the session's: ``ViewGraphSessionSinks`` on the graph
  // that ``SessionGraphScope`` names.
  private static let slot = ThreadScopedValue<any AnimationCompletionSink>()

  /// Whether a synchronous ``withSink(_:operation:)`` scope on this thread
  /// bound a sink, even a `nil` one. A bound `nil` hides the session's sink.
  package static var isBound: Bool {
    slot.isBound
  }

  /// The sink the innermost ``withSink(_:operation:)`` scope on this thread
  /// bound, or `nil`.
  package static var boundSink: (any AnimationCompletionSink)? {
    slot.current
  }

  /// Binds `sink` for the synchronous `operation` on this thread. A `nil`
  /// sink hides the session's sink for the scope.
  package static func withSink<Result>(
    _ sink: (any AnimationCompletionSink)?,
    operation: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(sink, operation)
  }
}

/// Sink used by the View-layer `withAnimation` to deliver concrete
/// `Animation` values to the renderer's animation controller without
/// introducing a direct module dependency.
///
/// SwiftTUI stores the session's sink on its graph (``ViewGraphSessionSinks``)
/// so concurrent scenes keep their animation registrations isolated.
package protocol AnimationRegistrationSink: AnyObject {
  func registerAnimationBox(_ box: AnimationBox, payload: any Sendable)
}

package enum AnimationRegistrationStorage {
  // A frame-scoped override, bound only by synchronous scopes (a frame
  // head's draft, a transition body evaluated outside the graph). Outside
  // one, the sink is the session's: ``ViewGraphSessionSinks`` on the graph
  // that ``SessionGraphScope`` names.
  private static let slot = ThreadScopedValue<any AnimationRegistrationSink>()

  /// Whether a synchronous ``withSink(_:operation:)`` scope on this thread
  /// bound a sink, even a `nil` one. A bound `nil` hides the session's sink.
  package static var isBound: Bool {
    slot.isBound
  }

  /// The sink the innermost ``withSink(_:operation:)`` scope on this thread
  /// bound, or `nil`.
  package static var boundSink: (any AnimationRegistrationSink)? {
    slot.current
  }

  /// Binds `sink` for the synchronous `operation` on this thread. A `nil`
  /// sink hides the session's sink for the scope.
  package static func withSink<Result>(
    _ sink: (any AnimationRegistrationSink)?,
    operation: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(sink, operation)
  }
}

/// Sink used by the View-layer `.transition()` modifier to register
/// per-node transitions with the renderer's animation controller.
package protocol TransitionRegistrationSink: AnyObject {
  func registerTransition(for identity: Identity, transition: any Sendable)
  func registerTransition(
    for identity: Identity,
    viewNodeID: ViewNodeID?,
    transition: any Sendable
  )
  /// Registers a transition for the node `viewNodeID`, declared by the node
  /// `declaringNodeID`: the node whose evaluation ran the `.transition()`
  /// modifier.
  ///
  /// The two differ when the modifier's content has graph nodes of its own,
  /// as each view of a transition body with several roots does. The
  /// registration then stands until the declaring node is evaluated again
  /// without declaring it. An evaluation of the registered node alone says
  /// nothing about it: that node never declared the transition.
  func registerTransition(
    for identity: Identity,
    viewNodeID: ViewNodeID?,
    declaringNodeID: ViewNodeID?,
    transition: any Sendable
  )
}

extension TransitionRegistrationSink {
  package func registerTransition(
    for identity: Identity,
    viewNodeID: ViewNodeID?,
    transition: any Sendable
  ) {
    registerTransition(for: identity, transition: transition)
  }

  package func registerTransition(
    for identity: Identity,
    viewNodeID: ViewNodeID?,
    declaringNodeID: ViewNodeID?,
    transition: any Sendable
  ) {
    registerTransition(for: identity, viewNodeID: viewNodeID, transition: transition)
  }
}

package enum TransitionRegistrationStorage {
  // A frame-scoped override, bound only by synchronous scopes (a frame
  // head's draft, a transition body evaluated outside the graph). Outside
  // one, the sink is the session's: ``ViewGraphSessionSinks`` on the graph
  // that ``SessionGraphScope`` names.
  private static let slot = ThreadScopedValue<any TransitionRegistrationSink>()

  /// Whether a synchronous ``withSink(_:operation:)`` scope on this thread
  /// bound a sink, even a `nil` one. A bound `nil` hides the session's sink.
  package static var isBound: Bool {
    slot.isBound
  }

  /// The sink the innermost ``withSink(_:operation:)`` scope on this thread
  /// bound, or `nil`.
  package static var boundSink: (any TransitionRegistrationSink)? {
    slot.current
  }

  /// Binds `sink` for the synchronous `operation` on this thread. A `nil`
  /// sink hides the session's sink for the scope.
  package static func withSink<Result>(
    _ sink: (any TransitionRegistrationSink)?,
    operation: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(sink, operation)
  }
}

/// One place in the view tree whose `animatableData` the animation system
/// may animate: a view, or a modifier in a modifier chain, that conforms to
/// `Animatable`.
///
/// Several sites can resolve at one identity: a view and the modifiers
/// around it share their identity. `ordinal` is the site's outer-first
/// position among them, so the pair is stable from one resolve to the next.
package struct AnimatableValueSite: Hashable, Sendable {
  package var identity: Identity
  package var ordinal: Int

  package init(identity: Identity, ordinal: Int) {
    self.identity = identity
    self.ordinal = ordinal
  }
}

/// Sink the View layer asks for the `animatableData` a site presents on the
/// current frame.
///
/// The resolver passes the data the author wrote, which is the site's
/// target, and the transaction the site resolves under. The sink returns the
/// data the body evaluates with: the target when nothing animates, or the
/// sample of the animation toward it. With no sink bound a site evaluates
/// with its target.
///
/// A phase of a transition body that is evaluated outside the graph binds a
/// sink of its own, which answers from values the animation engine supplies
/// and tells the controller nothing: its sites have the names of the live
/// ones, and their data is another phase's.
///
/// `ownerNodeID` is the graph node that evaluates the site, when there is
/// one. The site's identity is the one its view resolves at, which is not
/// always an identity of the resolved tree: a view whose body root is a
/// conditional or a lone `Group` commits its branch's node in its place. The
/// node tells the sink that such a site is still there, and which identity
/// to invalidate for it.
package protocol AnimatableValueSink: AnyObject {
  /// Whether this frame advances a sample the body presented last frame.
  /// This includes the tick that delivers the target and ends the animation.
  func advancesSample(at site: AnimatableValueSite) -> Bool

  func presentedAnimatableData<Data: VectorArithmetic>(
    for target: Data,
    at site: AnimatableValueSite,
    ownerNodeID: ViewNodeID?,
    transaction: TransactionSnapshot,
    reducesMotion: Bool
  ) -> Data
}

extension AnimatableValueSink {
  /// A scratch evaluation has no preceding frame.
  package func advancesSample(at site: AnimatableValueSite) -> Bool { false }

  /// The pull of a site that no graph node evaluates.
  package func presentedAnimatableData<Data: VectorArithmetic>(
    for target: Data,
    at site: AnimatableValueSite,
    transaction: TransactionSnapshot,
    reducesMotion: Bool
  ) -> Data {
    presentedAnimatableData(
      for: target,
      at: site,
      ownerNodeID: nil,
      transaction: transaction,
      reducesMotion: reducesMotion
    )
  }
}

package enum AnimatableValueStorage {
  // A frame-scoped override, bound only by synchronous scopes (a frame
  // head's draft, a transition body evaluated outside the graph). Outside
  // one, the sink is the session's: ``ViewGraphSessionSinks`` on the graph
  // that ``SessionGraphScope`` names.
  private static let slot = ThreadScopedValue<any AnimatableValueSink>()

  /// Whether a synchronous ``withSink(_:operation:)`` scope on this thread
  /// bound a sink, even a `nil` one. A bound `nil` hides the session's sink.
  package static var isBound: Bool {
    slot.isBound
  }

  /// The sink the innermost ``withSink(_:operation:)`` scope on this thread
  /// bound, or `nil`.
  package static var boundSink: (any AnimatableValueSink)? {
    slot.current
  }

  /// Binds `sink` for the synchronous `operation` on this thread. A `nil`
  /// sink hides the session's sink for the scope.
  package static func withSink<Result>(
    _ sink: (any AnimatableValueSink)?,
    operation: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(sink, operation)
  }
}

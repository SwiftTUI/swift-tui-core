import SwiftTUICore

// What a host registers for a transition with a body, and the scratch scope
// that evaluates a phase of that body which is not on screen.
//
// The live view graph only ever holds the identity phase of a body. The
// animation engine needs the other two phases as plain resolved trees: the
// values of `.willAppear` are where an insertion starts, and the values of
// `.didDisappear` are where a removal ends. `TransitionBodyRegistration`
// carries what is needed to produce such a tree later, after the frame that
// registered it has resolved: the body, and a copy of the host's resolve
// context that has no view graph and no registry.
//
// A registration travels inside the `AnyTransition` the host registers, as a
// body box that wraps the body. Every map the animation controller keeps
// transitions in therefore carries it, and so does a removal entry.

/// The body channel of a transition as its host last resolved it.
package struct TransitionBodyRegistration {
  /// The body.
  package let box: any TransitionBodyBox
  /// The context the host resolved the identity phase under, without a view
  /// graph, registries or frame inputs. See
  /// ``ResolveContext/detachedForTransitionPhase()``.
  package let context: ResolveContext
  /// The identities of the boundary nodes whose child is the content, in the
  /// tree the host emitted, in tree order. A body that places `content` twice
  /// has two. The content of each is at its `content` child identity.
  package let boundaryIdentities: [Identity]
  /// What the body alone stamped on each root it emitted, by the root's
  /// identity. A modifier applied outside `.transition(_:)` stamps the same
  /// node afterwards, so the root on screen can carry more than this. The
  /// difference is what a removal has to keep on the root when it draws
  /// another phase of the body.
  package let rootStamps: [Identity: TransitionBodyRootStamps]

  package init(
    box: any TransitionBodyBox,
    context: ResolveContext,
    boundaryIdentities: [Identity],
    rootStamps: [Identity: TransitionBodyRootStamps] = [:]
  ) {
    self.box = box
    self.context = context
    self.boundaryIdentities = boundaryIdentities
    self.rootStamps = rootStamps
  }

  /// The identity the body resolves at: the identity of the view the
  /// transition is attached to.
  package var identity: Identity { context.identity }

  /// During head resolution a GeometryReader has no children. Match only
  /// this body's boundary types once the layout pass has supplied them.
  package func boundaries(in root: ResolvedNode) -> [Identity] {
    transitionContentBoundaryIdentities(in: [root], boundaryTypes: box.boundaryTypes)
  }

  /// The custom transition types of the body, for diagnostics.
  package var transitionTypeDescription: String {
    box.transitionTypeNames.joined(separator: " + ")
  }

  /// Evaluates the body in `phase` around a stand-in for the content and
  /// returns the resolved tree.
  ///
  /// The tree has the identities the live tree has for the same structure,
  /// because it resolves under the host's own identity and structural path.
  /// Each placement of `content` resolves to one leaf at the content's
  /// identity, of kind `transitionContentStandIn`, with the intrinsic size
  /// `contentSize` returns for that identity.
  ///
  /// Nothing here reaches live state. The context has no view graph, so no
  /// node is created, no state slot is read or written, no evaluator is
  /// installed and nothing is committed; a `@State` in a view the body adds
  /// reads its initial value. The context has no registry, so lifecycle
  /// handlers, tasks, gestures, focus bindings, key handlers and preference
  /// observers register nowhere. The animation sinks are unbound on this thread
  /// for the duration, so a `.transition` or an `.animation(_:value:)` inside
  /// the body registers nothing with the animation controller. The ambient
  /// view node and state owner scope are cleared, so a dynamic property
  /// cannot find the node of whatever was evaluating when this was called.
  ///
  /// A view or a modifier of the body that conforms to `Animatable` asks
  /// `valueSink` for the data to evaluate with. With `nil`, the default, it
  /// evaluates with the data the phase wrote. Each such site has the name it
  /// has in the live tree, the host's identity and its position there, so a
  /// caller can answer a site with the sample of that site's animation.
  package func resolve(
    phase: TransitionPhase,
    valueSink: (any AnimatableValueSink)? = nil,
    contentSize: @escaping (Identity) -> CellSize = { _ in .zero }
  ) -> TransitionPhaseTree {
    let recorder = TransitionStandInRecorder()
    let scratchTable = LayoutDependentContentTable()
    let standIn = TransitionContentSource { contentContext in
      recorder.identities.append(contentContext.identity)
      return .value(
        ResolvedNode(
          identity: contentContext.identity,
          kind: .view(.transitionContentStandIn),
          environmentSnapshot: contentContext.environment,
          transactionSnapshot: contentContext.transaction,
          intrinsicSize: contentSize(contentContext.identity)
        )
      )
    }
    let box = box
    let context = context
    let roots = TransitionPhaseScratchScope.evaluate(valueSink: valueSink) {
      TransitionPhaseScratchScope.withContentTable(scratchTable) {
        box.resolveElementsWork(content: standIn, phase: phase, in: context).run()
      }
    }
    return TransitionPhaseTree(
      roots: roots,
      contentIdentities: recorder.identities,
      layoutContentTable: scratchTable
    )
  }
}

/// Marks the evaluation of a transition phase outside the graph.
///
/// Nothing registers in that scope: the context has no registry. A modifier
/// that would register a handler and skips its node when it cannot reads this
/// to keep the stamp it leaves on the node, so the animation engine can
/// report a handler that will never run
/// (`RuntimeIssue.Code.Transition.removalHandlersIgnored`).
package enum TransitionPhaseScratchScope {
  /// True while ``TransitionBodyRegistration/resolve(phase:contentSize:)``
  /// evaluates a body.
  @TaskLocal package static var isActive = false
  /// The table a scratch resolve registers layout-dependent content in; the
  /// resolved tree carries it to the pass that realizes that content.
  /// Thread-confined: bound only for the synchronous scratch resolve.
  package static var contentTable: LayoutDependentContentTable? { contentTableSlot.current }

  private static let contentTableSlot = ThreadScopedReference<LayoutDependentContentTable>()

  static func withContentTable<Result>(
    _ table: LayoutDependentContentTable,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try contentTableSlot.withValue(table, body)
  }

  /// A reader can realize the rest of a scratch phase after its original
  /// resolve has returned. Neither pass publishes registrations or state.
  package static func evaluate<Result>(
    valueSink: (any AnimatableValueSink)? = nil, _ body: () -> Result
  ) -> Result {
    TransitionRegistrationStorage.withSink(nil) {
      AnimationRegistrationStorage.withSink(nil) {
        AnimationCompletionStorage.withSink(nil) {
          AnimatableValueStorage.withSink(valueSink) {
            ViewNodeContext.withCurrentValue(nil) {
              withStateOwnerScope(nil) {
                $isActive.withValue(true) { body() }
              }
            }
          }
        }
      }
    }
  }
}

/// The draw and layout metadata a transition body leaves on one of its roots,
/// before any modifier outside the transition stamps that node.
package struct TransitionBodyRootStamps: Sendable, Equatable {
  package var drawMetadata: DrawMetadata
  package var drawEffects: DrawEffects
  package var surfaceComposition: SurfaceCompositionMetadata
  package var layoutMetadata: LayoutMetadata
  package var matchedGeometry: MatchedGeometryConfig?

  package init(_ node: ResolvedNode) {
    drawMetadata = node.drawMetadata
    drawEffects = node.drawEffects
    surfaceComposition = node.surfaceComposition
    layoutMetadata = node.layoutMetadata
    matchedGeometry = node.matchedGeometry
  }
}

/// A transition body evaluated in one phase around stand-ins for the content.
package struct TransitionPhaseTree {
  /// The roots of the body, as the host would emit them for the phase.
  package var roots: [ResolvedNode]
  /// The identity of each content stand-in, in the order the body resolved
  /// them.
  package var contentIdentities: [Identity]
  /// The head-side realizers of the layout-dependent content (a
  /// `GeometryReader`) the body resolved, which has no graph to own them.
  package var layoutContentTable: LayoutDependentContentTable

  package init(
    roots: [ResolvedNode],
    contentIdentities: [Identity],
    layoutContentTable: LayoutDependentContentTable = LayoutDependentContentTable()
  ) {
    self.roots = roots
    self.contentIdentities = contentIdentities
    self.layoutContentTable = layoutContentTable
  }
}

/// Collects the identities at which a scratch resolve placed its stand-ins.
private final class TransitionStandInRecorder {
  var identities: [Identity] = []
}

/// A body together with the handle of its host's registration.
///
/// The registration carries a resolve context, which is not `Sendable`
/// because a context can name the session's graph and registries (a
/// detached context names neither, but the type cannot say so). It stays in
/// the session's ``ConfinedValueTable``, where hosts register bodies and the
/// animation engine reads them; the transition carries only the handle.
struct RegisteredTransitionBodyBox: TransitionBodyBox {
  private let body: any TransitionBodyBox
  private let registration: ConfinedValue<TransitionBodyRegistration>

  init(registration: TransitionBodyRegistration) {
    body = registration.box
    self.registration = ConfinedValue(registration)
  }

  var boundaryTypes: [ObjectIdentifier] { body.boundaryTypes }
  var transitionTypeNames: [String] { body.transitionTypeNames }
  /// The registration, or `nil` off the session that registered it.
  func hostRegistration(preferring table: ConfinedValueTable?) -> TransitionBodyRegistration? {
    registration.value(preferring: table)
  }
  var unregisteredBox: any TransitionBodyBox { body }

  func resolveElementsWork(
    content: TransitionContentSource,
    phase: TransitionPhase,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    body.resolveElementsWork(content: content, phase: phase, in: context)
  }
}

extension AnyTransition {
  /// The registration the host attached to the body channel, or `nil` for a
  /// transition without a body and for one no host has registered.
  ///
  /// Pass the session's `table`: the session can run on any thread, so no
  /// thread-local lookup reliably finds it.
  package func bodyRegistration(preferring table: ConfinedValueTable?)
    -> TransitionBodyRegistration?
  {
    bodyBox?.hostRegistration(preferring: table)
  }

  /// This transition with its body channel registered for `context`, the
  /// context the host resolved the identity phase under, and `nodes`, the
  /// trees that resolve emitted. A transition without a body is returned
  /// unchanged.
  package func registeringBody(
    in context: ResolveContext,
    emitting nodes: [ResolvedNode]
  ) -> AnyTransition {
    guard let bodyBox else { return self }
    // Never wrap a registration in a registration.
    let box = bodyBox.unregisteredBox
    let registration = TransitionBodyRegistration(
      box: box,
      context: context.detachedForTransitionPhase(),
      boundaryIdentities: transitionContentBoundaryIdentities(
        in: nodes, boundaryTypes: box.boundaryTypes),
      rootStamps: Dictionary(
        nodes.map { ($0.identity, TransitionBodyRootStamps($0)) },
        uniquingKeysWith: { first, _ in first })
    )
    return AnyTransition(
      insertion: insertionModifiers,
      removal: removalModifiers,
      bodyBox: RegisteredTransitionBodyBox(registration: registration),
      insertionAnimation: insertionAnimation,
      removalAnimation: removalAnimation,
      insertionTiming: insertionTiming,
      removalTiming: removalTiming,
      motion: motion
    )
  }
}

/// The identities of the boundary nodes in `nodes` whose child is the content
/// of a body with the given boundary types.
///
/// A body box places one boundary for each custom transition in it, nested
/// outermost first. Walking down from a root, the boundaries of the box are
/// met in that order, and the last one encloses the content. A boundary of
/// another type on the way belongs to a transition applied inside the body
/// (`apply(content:phase:)`) or to a view the body adds, and is passed over.
/// The walk stops at each content boundary, so it never enters the content.
func transitionContentBoundaryIdentities(
  in nodes: [ResolvedNode],
  boundaryTypes: [ObjectIdentifier]
) -> [Identity] {
  guard !boundaryTypes.isEmpty else { return [] }
  var identities: [Identity] = []
  func visit(_ node: ResolvedNode, expecting index: Int) {
    var index = index
    if node.kind == .view(.transitionContent), node.typeDiscriminator == boundaryTypes[index] {
      index += 1
      if index == boundaryTypes.count {
        identities.append(node.identity)
        return
      }
    }
    for child in node.children {
      visit(child, expecting: index)
    }
  }
  for node in nodes {
    visit(node, expecting: 0)
  }
  return identities
}

extension ResolveContext {
  /// This context for evaluating a transition body outside the live graph.
  ///
  /// The copy resolves at the same identity and structural path, under the
  /// same environment values and environment snapshot, with a plain
  /// transaction that requests no animation. It has no view graph, no
  /// runtime registry, no invalidation proxy, no observation bridge, no
  /// frame inputs and no deadline hook, so resolving under it cannot touch
  /// live state. The image asset resolver stays: it is a lookup, and an
  /// image in a body must resolve to the same node in every phase.
  package func detachedForTransitionPhase() -> ResolveContext {
    var detached = self
    var registries = PropagatedRegistries()
    registries.imageAssetResolver = imageAssetResolver
    registries.authoredFocusPressOverrides = propagated.authoredFocusPressOverrides
    registries.gestureSuppressionScopes = gestureSuppressionScopes
    detached.propagated = registries
    detached.transaction = TransactionSnapshot(debugSignature: transaction.debugSignature)
    detached.invalidatedIdentities = []
    detached.rootEvaluationReason = nil
    detached.entityHosting = false
    detached.valueAnimationOrdinalCursor = 0
    // `animatableSiteOrdinalCursor` stays as the host resolved with it: an
    // `Animatable` site of the body has to get the same position here as in
    // the live tree, so the two name one animation.
    detached.animatableDataPresentedByEnclosure = false
    return detached
  }
}

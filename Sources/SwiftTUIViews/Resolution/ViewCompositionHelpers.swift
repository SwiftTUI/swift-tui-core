import SwiftTUICore

/// Authored content with a typed continuation and captured state-owner scope.
///
/// The authored view is not `Sendable` (its state wrappers reference the graph
/// that owns them), so it is held in the session's ``ConfinedValueTable`` and
/// the payload carries only its `Sendable` handle.
package struct ScopedContentPayload: Sendable {
  private let source: ConfinedValue<any ScopedContentSource>

  package init<V: View>(
    stateOwnerScope: StateOwnerScope? = currentStateOwnerScope(),
    @ViewBuilder content: @escaping () -> V
  ) {
    let stateOwnerScope = makeCapturedStateOwnerScope(from: stateOwnerScope)
    source = ConfinedValue(
      BuilderScopedContentSource(
        builder: ScopedBuilder(stateOwnerScope: stateOwnerScope, content: content),
        stateOwnerScope: stateOwnerScope
      ))
  }

  package init(
    resolveElementsWork:
      @escaping (ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>
  ) {
    source = ConfinedValue(ClosureScopedContentSource(resolve: resolveElementsWork))
  }

  /// Content resolved from a non-`Sendable` value: `captured` is stored beside
  /// the closure and handed back to it, so the closure itself captures nothing.
  package init<Captured>(
    capturing captured: Captured,
    resolveElementsWork:
      @escaping (Captured, ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>
  ) {
    source = ConfinedValue(
      CapturingScopedContentSource(captured: captured, resolve: resolveElementsWork))
  }

  private var elements: ScopedContentElements {
    ScopedContentElements(source: source, kind: .elements)
  }
  private var entityElements: ScopedContentElements {
    ScopedContentElements(source: source, kind: .entity)
  }
  private var declaredElements: ScopedContentElements {
    ScopedContentElements(source: source, kind: .declared)
  }

  package func resolveDeclaredElementsWork(
    in context: ResolveContext, placementRoot: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    declaredElements(context, placementRoot)
  }

  package func resolveElements(
    in context: ResolveContext, placementRoot: ResolveContext? = nil
  )
    -> [ResolvedNode]
  {
    resolveElementsWork(in: context, placementRoot: placementRoot).run()
  }

  package func resolveElementsWork(
    in context: ResolveContext, placementRoot: ResolveContext? = nil
  )
    -> ResolveWork<[ResolvedNode]>
  {
    elements(context.asEntityHost(), (placementRoot ?? context).asEntityHost())
  }

  package func resolveElementsInEntityRoutedHostWork(
    in context: ResolveContext, placementRoot: ResolveContext? = nil
  ) -> ResolveWork<[ResolvedNode]> {
    entityElements(context, (placementRoot ?? context).asEntityHost())
  }

  package func resolve(in context: ResolveContext, placementRoot: ResolveContext? = nil)
    -> ResolvedNode
  {
    resolveWork(in: context, placementRoot: placementRoot).run()
  }

  package func resolveWork(
    in context: ResolveContext, placementRoot: ResolveContext? = nil
  )
    -> ResolveWork<ResolvedNode>
  {
    resolveElementsWork(in: context, placementRoot: placementRoot).map {
      normalizeResolvedElements($0, in: context)
    }
  }

  package func resolveInEntityRoutedHostWork(
    in context: ResolveContext, entityIdentity: EntityIdentity,
    structuralIdentity: TabDormantPayloadStructuralIdentity?
  ) -> ResolveWork<ResolvedNode> {
    let route = ResolveEntityRoute(identity: entityIdentity, structuralPath: context.structuralPath)
    return withResolveEntityRoute(route) {
      resolveNodeWork(
        EntityRoutedScopedContentHost(
          payload: self, entityIdentity: entityIdentity,
          structuralIdentity: structuralIdentity), in: context)
    }
  }
}

private enum ScopedContentElementsKind {
  case elements
  case entity
  case declared
}

/// Calls through to one of a source's three resolve entry points with the
/// `(context, placementRoot)` shape the payload's callers use.
private struct ScopedContentElements {
  let source: ConfinedValue<any ScopedContentSource>
  let kind: ScopedContentElementsKind

  func callAsFunction(
    _ context: ResolveContext, _ placementRoot: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    guard let source = source.value(preferring: context.confinedValueTable) else {
      assertionFailure("ScopedContentPayload resolved outside the session that made it")
      return .value([])
    }
    switch kind {
    case .elements: return source.elements(context, placementRoot)
    case .entity: return source.entityElements(context, placementRoot)
    case .declared: return source.declaredElements(context, placementRoot)
    }
  }
}

private protocol ScopedContentSource {
  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  func entityElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  func declaredElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
}

private struct BuilderScopedContentSource<V: View>: ScopedContentSource {
  let builder: ScopedBuilder<V>
  let stateOwnerScope: StateOwnerScope?

  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    builder.makeResolveWork(in: context)
  }

  func entityElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolveNodeWork(builder, in: context).map { [$0] }
  }

  func declaredElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    withStateOwnerScope(stateOwnerScope) {
      resolveNodeWork(builder.build(), in: context).map { [$0] }
    }
  }
}

private struct CapturingScopedContentSource<Captured>: ScopedContentSource {
  let captured: Captured
  let resolve: (Captured, ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>

  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(captured, context, placementRoot)
  }

  func entityElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(captured, context, placementRoot)
  }

  func declaredElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(captured, context, placementRoot)
  }
}

private struct ClosureScopedContentSource: ScopedContentSource {
  let resolve: (ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>

  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(context, placementRoot)
  }

  func entityElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(context, placementRoot)
  }

  func declaredElements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(context, placementRoot)
  }
}

/// Gives a caller-supplied entity route a concrete graph owner at the lazy
/// payload position. Authored content resolves unchanged at a fully qualified,
/// unowned structural child, so its own IDs and metadata cannot displace or
/// overwrite the dormant entity host.
private struct EntityRoutedScopedContentHost: PrimitiveView, IterativeResolvableView {
  var payload: ScopedContentPayload
  var entityIdentity: EntityIdentity
  var structuralIdentity: TabDormantPayloadStructuralIdentity?

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let contentContext = context.child(
      component: tabContentValueComponent(structuralIdentity)
    )
    // Keep the stable dormant entity visible as ancestry for a nested TabView,
    // but leave the qualified authored child unowned: the route is bound to the
    // outer host's path and therefore cannot claim `contentContext`. A public
    // `.id` can still own the child without displacing the tab lifetime.
    let ancestryRoute = ResolveEntityRoute(
      identity: entityIdentity,
      structuralPath: context.structuralPath
    )
    return withResolveEntityRoute(ancestryRoute) {
      payload.resolveElementsInEntityRoutedHostWork(in: contentContext, placementRoot: context).map
      {
        normalizeResolvedElements($0, in: contentContext)
      }
    }.map { content in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.tabContentEntityHost),
          children: [content],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction
        )
      ]
    }
  }
}

private func tabContentValueComponent(
  _ identity: TabDormantPayloadStructuralIdentity?
) -> IdentityComponent {
  guard let identity else {
    return .named("TabContentValue")
  }
  let tag = IdentityComponent.escapedPayload(
    identity.tagValue.typedComponentText, delimiters: "];=")
  return IdentityComponent(
    rawValue:
      "TabContentValue[tag=\(tag);optional=\(identity.includeOptional);occurrence=\(identity.occurrence);generation=\(identity.generation)]"
  )
}

package struct CapturedSubviewPayload: Sendable {
  fileprivate var payload: ScopedContentPayload

  package init(_ payload: ScopedContentPayload) {
    self.payload = payload
  }

  package init<V: View>(
    stateOwnerScope: StateOwnerScope? = currentStateOwnerScope(),
    @ViewBuilder content: @escaping () -> V
  ) {
    payload = ScopedContentPayload(
      stateOwnerScope: stateOwnerScope,
      content: content
    )
  }

  /// A primitive owns the first authored slot occurrence across style moves.
  /// Extra visible copies keep distinct state; the semantic fallback is used
  /// only when the style places none. Carry persistent state across the style
  /// body's teardown without keeping its old nodes, actions or effects alive.
  package func anchored(
    in sourceContext: ResolveContext?, slotName: StaticString = "AuthoredLabel"
  ) -> Self {
    guard let sourceContext else { return self }
    let identity = sourceContext.identity.child(.named(slotName))
    let graph = sourceContext.viewGraph
    let owner = graph?.node(at: sourceContext.identity)?.stateOwnerHandle
    let previous = graph?.node(at: identity)
    let restoration = previous.flatMap { node in
      graph.map {
        $0.captureHostlessContentState(
          using: $0.dormantStateArchiveLocator(rootedAt: node.snapshot()))
      }
    }
    let handoff = AuthoredSlotHandoff(restoration)
    let original = self
    return Self(
      ScopedContentPayload(resolveElementsWork: { context, _ in
        let occurrence =
          owner.flatMap { context.viewGraph?.nodeForViewNodeID($0.ownerNodeID) }?
          .claimExactIdentityOccurrence(for: identity, at: context.structuralPath) ?? 0
        let routedIdentity =
          occurrence == 0 ? identity : identity.child(.indexed("Copy", index: occurrence))
        if occurrence == 0, let state = handoff.take(), let graph = context.viewGraph {
          graph.restoreHostlessContentState(state)
        }
        return original.payload.resolveInEntityRoutedHostWork(
          in: context.replacingIdentity(with: routedIdentity),
          entityIdentity: EntityIdentity(routedIdentity),
          structuralIdentity: nil
        ).map { host in
          // The graph host owns the slot lifetime, while its original layout
          // elements remain direct children of the enclosing style stack.
          guard let content = host.children.first,
            content.typeDiscriminator == ObjectIdentifier(SynthesizedGroupWrapperMarker.self)
          else { return [host] }
          context.viewGraph?.reportDetachedResolvedLifetimeResult(host)
          return content.children
        }
      }))
  }
}

package struct CapturedSubviewView: PrimitiveView, IterativeResolvableView {
  package var payload: CapturedSubviewPayload
  package var isAccessibilityContent: Bool

  package init(payload: CapturedSubviewPayload, isAccessibilityContent: Bool = false) {
    self.payload = payload
    self.isAccessibilityContent = isAccessibilityContent
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let work = payload.resolveElementsWork(in: context)
    return isAccessibilityContent ? work.map(markingAccessibilityContent) : work
  }
}

package enum LazySubviewPayloadOrigin: Sendable, Equatable {
  case tabBody
  case navigationDestination
}

package enum LazySubviewLifecyclePolicy: Sendable, Equatable {
  case activeOnly
  /// Resolve only while active, but preserve explicitly certified value-state
  /// slots in the declaring lazy container's bounded dormant archive.
  case dormantStatePreserving
}

package enum LazySubviewPayloadStorage: Sendable {
  case scopedContent(ScopedContentPayload)
  case portal(PortalAttachmentPayload)
}

package struct LazySubviewPayload: Sendable {
  package var debugName: String
  package var origin: LazySubviewPayloadOrigin
  package var declarationIdentity: Identity?
  package var declarationStructuralPath: StructuralPath?
  package var lifecyclePolicy: LazySubviewLifecyclePolicy
  private var storage: LazySubviewPayloadStorage

  package init(
    debugName: String,
    origin: LazySubviewPayloadOrigin,
    declarationIdentity: Identity? = nil,
    declarationStructuralPath: StructuralPath? = nil,
    lifecyclePolicy: LazySubviewLifecyclePolicy = .activeOnly,
    storage: LazySubviewPayloadStorage
  ) {
    self.debugName = debugName
    self.origin = origin
    self.declarationIdentity = declarationIdentity
    self.declarationStructuralPath = declarationStructuralPath
    self.lifecyclePolicy = lifecyclePolicy
    self.storage = storage
  }

  package init(
    tabBody payload: ScopedContentPayload,
    debugName: String = "TabBody",
    declarationIdentity: Identity? = nil,
    declarationStructuralPath: StructuralPath? = nil
  ) {
    self.init(
      debugName: debugName,
      origin: .tabBody,
      declarationIdentity: declarationIdentity,
      declarationStructuralPath: declarationStructuralPath,
      storage: .scopedContent(payload)
    )
  }

  package init(
    navigationDestination payload: PortalAttachmentPayload,
    debugName: String = "NavigationDestination",
    declarationIdentity: Identity? = nil,
    declarationStructuralPath: StructuralPath? = nil
  ) {
    self.init(
      debugName: debugName,
      origin: .navigationDestination,
      declarationIdentity: declarationIdentity,
      declarationStructuralPath: declarationStructuralPath,
      storage: .portal(payload)
    )
  }

  package init<V: View>(
    navigationDestinationStateOwnerScope stateOwnerScope: StateOwnerScope?,
    debugName: String = "NavigationDestination",
    declarationIdentity: Identity? = nil,
    declarationStructuralPath: StructuralPath? = nil,
    @ViewBuilder content: @escaping () -> V
  ) {
    self.init(
      navigationDestination: PortalAttachmentPayload(
        stateOwnerScope: stateOwnerScope,
        content: content
      ),
      debugName: debugName,
      declarationIdentity: declarationIdentity,
      declarationStructuralPath: declarationStructuralPath
    )
  }
}

package typealias NavigationDestinationPayload = LazySubviewPayload

package struct ScopedContentPayloadGroupView: PrimitiveView, IterativeResolvableView {
  package var kindName: ViewKind
  package var payloads: [ScopedContentPayload]

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    switch payloads.count {
    case 0: return .value([])
    case 1: return payloads[0].resolveElementsWork(in: context, placementRoot: context)
    default:
      return resolveScopedContentGroupElementsWork(
        kindName: kindName, payloads: payloads, in: context
      ).map { [$0] }
    }
  }
}

private func resolveScopedContentGroupElementsWork(
  kindName: ViewKind = .group,
  payloads: [ScopedContentPayload],
  layoutBehavior: LayoutBehavior = .intrinsic,
  layoutMetadata: LayoutMetadata = .init(),
  drawMetadata: DrawMetadata = DrawMetadata(),
  semanticMetadata: SemanticMetadata = SemanticMetadata(),
  in context: ResolveContext
) -> ResolveWork<ResolvedNode> {
  context.recordResolvedComputation()
  let result = DeclaredChildrenWorkState()
  return resolveSequentially(Array(payloads.enumerated())) { index, payload in
    payload.resolveElementsWork(
      in: context.indexedChild(kind: .init(rawValue: kindName.name), index: index),
      placementRoot: context
    ).map { result.nodes.append(contentsOf: $0) }
  }.map {
    let resolvedChildren = result.nodes

    return ResolvedNode(
      identity: context.identity,
      kind: .view(kindName),
      typeDiscriminator: kindName == .group
        ? ObjectIdentifier(SynthesizedGroupWrapperMarker.self) : nil,
      children: resolvedChildren,
      environmentSnapshot: context.environment,
      transactionSnapshot: context.transaction,
      layoutBehavior: layoutBehavior,
      layoutMetadata: layoutMetadata,
      drawMetadata: drawMetadata,
      semanticMetadata: semanticMetadata
    )
  }
}

extension CapturedSubviewPayload {
  package func resolveElementsWork(in context: ResolveContext) -> ResolveWork<
    [ResolvedNode]
  > {
    payload.resolveElementsWork(in: context)
  }
}

extension LazySubviewPayload {
  package func resolveWork(
    in context: ResolveContext, placementRoot: ResolveContext? = nil
  )
    -> ResolveWork<ResolvedNode>
  {
    switch storage {
    case .scopedContent(let payload):
      return payload.resolveWork(in: context, placementRoot: placementRoot)
    case .portal(let payload): return payload.resolveWork(in: context, placementRoot: placementRoot)
    }
  }
  package func resolveInEntityRoutedHostWork(
    in context: ResolveContext, entityIdentity: EntityIdentity,
    structuralIdentity: TabDormantPayloadStructuralIdentity?
  ) -> ResolveWork<ResolvedNode> {
    switch storage {
    case .scopedContent(let payload):
      return payload.resolveInEntityRoutedHostWork(
        in: context, entityIdentity: entityIdentity, structuralIdentity: structuralIdentity)
    case .portal(let payload): return payload.resolveWork(in: context, placementRoot: context)
    }
  }
}

/// A one-resolution handoff carries persistent state, never a graph owner or an action.
private final class AuthoredSlotHandoff {
  private var state: HostlessContentState?
  init(_ state: HostlessContentState?) { self.state = state }
  func take() -> HostlessContentState? {
    defer { state = nil }
    return state
  }
}

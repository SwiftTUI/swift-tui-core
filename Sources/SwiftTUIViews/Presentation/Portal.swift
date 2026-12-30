import SwiftTUICore

/// Destination-owned content, scheduled at its placement context.
/// Authored attachment content. The authored view is not `Sendable`, so it is
/// held in the session's ``ConfinedValueTable`` and named by handle.
package struct PortalAttachmentPayload: Sendable {
  package let hasDeclaredContent: Bool
  private let source: ConfinedValue<any PortalAttachmentContentSource>

  package init<V: View>(
    stateOwnerScope: StateOwnerScope? = currentStateOwnerScope(),
    @ViewBuilder content: @escaping () -> V
  ) {
    let output = withStateOwnerScope(stateOwnerScope) { content() }
    hasDeclaredContent = !(output is EmptyView)
    source = ConfinedValue(ViewPortalAttachmentContentSource(output: output))
  }

  package init(
    hasDeclaredContent: Bool = true,
    resolveElementsWork:
      @escaping (ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>
  ) {
    self.init(hasDeclaredContent: hasDeclaredContent, capturing: ()) { _, context, root in
      resolveElementsWork(context, root)
    }
  }

  /// Content resolved from a non-`Sendable` value handed back to the closure
  /// (see `ScopedContentPayload.init(capturing:resolveElementsWork:)`).
  package init<Captured>(
    hasDeclaredContent: Bool = true,
    capturing captured: Captured,
    resolveElementsWork:
      @escaping (Captured, ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>
  ) {
    self.hasDeclaredContent = hasDeclaredContent
    source = ConfinedValue(
      CapturingPortalAttachmentContentSource(captured: captured, resolve: resolveElementsWork))
  }

  private func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    guard let source = source.value(preferring: context.confinedValueTable) else {
      assertionFailure("PortalAttachmentPayload resolved outside the session that made it")
      return .value([])
    }
    return source.elements(context, placementRoot)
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
    elements(context, placementRoot ?? context)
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
}

private protocol PortalAttachmentContentSource {
  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
}

private struct ViewPortalAttachmentContentSource<V: View>: PortalAttachmentContentSource {
  let output: V

  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolveNodeWork(output, in: context).map { [$0] }
  }
}

private struct CapturingPortalAttachmentContentSource<Captured>: PortalAttachmentContentSource {
  let captured: Captured
  let resolve: (Captured, ResolveContext, ResolveContext) -> ResolveWork<[ResolvedNode]>

  func elements(_ context: ResolveContext, _ placementRoot: ResolveContext)
    -> ResolveWork<[ResolvedNode]>
  {
    resolve(captured, context, placementRoot)
  }
}


package struct PortalAttachmentView: PrimitiveView, IterativeResolvableView {
  package var payload: PortalAttachmentPayload
  package var placementRoot: ResolveContext? = nil

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    payload.resolveElementsWork(in: context, placementRoot: placementRoot)
  }
}

/// A transparent destination-side expansion of already-authored portal
/// payloads. Unlike an implementation-only `ForEach` over payload indices, the
/// sequence adds no competing entity route; every deferred payload resolves
/// relative to the stable sequence slot and keeps its declaration-side ID.
package struct PortalAttachmentSequenceView: PrimitiveView, IterativeResolvableView,
  DeclaredChildrenView
{
  package var payloads: [PortalAttachmentPayload]
  package var fixedSizeChildren = false
  package var marksPresentationContent = false
  /// Installed on a prompt's action row: its buttons dismiss the prompt after
  /// their actions run (``PromptActionDismissal``).
  package var promptActionDismissal: PromptActionDismissal? = nil

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let context =
      promptActionDismissal.map {
        context.settingEnvironment(\.promptActionDismissal, to: $0)
      } ?? context
    let result = DeclaredChildrenWorkState()
    return resolveSequentially(Array(payloads.enumerated())) { index, payload in
      let childContext = payloadContext(index: index, root: context)
      if fixedSizeChildren {
        return resolveNodeWork(
          PortalAttachmentView(payload: payload, placementRoot: context).fixedSize(),
          in: childContext
        ).map {
          result.nodes.append($0)
        }
      }
      return payload.resolveElementsWork(in: childContext, placementRoot: context).map {
        result.nodes.append(contentsOf: $0)
      }
    }.map {
      result.nodes.map { completed in
        var node = completed
        node.semanticMetadata.isAccessibilityContent = true
        if marksPresentationContent, result.nodes.count == 1 {
          node.presentationTransitionRole = .content
        }
        return node
      }
    }
  }

  package func appendDeclaredChildrenWork(
    in context: ResolveContext, kindName: ViewKind, into state: DeclaredChildrenWorkState
  ) -> ResolveWork<Void> {
    .deferred {
      let childContext = context.indexedChild(
        kind: .init(rawValue: kindName.name), index: state.nextIndex)
      state.nextIndex += 1
      return makeResolveWork(in: childContext).map { state.nodes.append(contentsOf: $0) }
    }
  }

  package func appendDeclaredChildren(
    in context: ResolveContext,
    kindName: ViewKind,
    nextIndex: inout Int,
    into resolved: inout [ResolvedNode]
  ) {
    let sequenceContext = context.indexedChild(
      kind: .init(rawValue: kindName.name),
      index: nextIndex
    )
    nextIndex += 1
    resolved.append(contentsOf: resolveElements(in: sequenceContext))
  }

  package func appendScopedDeclaredChildren(
    in context: DeclaredPayloadTraversalContext,
    kindName: ViewKind,
    nextIndex: inout Int,
    into children: inout [ScopedContentPayload]
  ) {
    let sequenceContext = context.indexedChild(
      kind: .init(rawValue: kindName.name),
      index: nextIndex
    )
    nextIndex += 1
    children.append(
      ScopedContentPayload(capturing: self) { view, _, placementRoot in
        view.makeResolveWork(in: sequenceContext.applying(to: placementRoot))
      }
    )
  }

  package func appendPortalDeclaredChildren(
    in context: DeclaredPayloadTraversalContext,
    kindName: ViewKind,
    nextIndex: inout Int,
    into children: inout [PortalAttachmentPayload]
  ) {
    let sequenceContext = context.indexedChild(
      kind: .init(rawValue: kindName.name),
      index: nextIndex
    )
    nextIndex += 1
    children.append(
      PortalAttachmentPayload(
        hasDeclaredContent: payloads.contains { $0.hasDeclaredContent },
        resolveElementsWork: { _, placementRoot in
          makeResolveWork(in: sequenceContext.applying(to: placementRoot))
        })
    )
  }

  package func enumerateDeclaredChildren(
    in context: ResolveContext,
    kindName: ViewKind,
    nextIndex: inout Int,
    visitor: (
      _ child: Any,
      _ childContext: ResolveContext,
      _ resolveOne: @escaping () -> ResolvedNode
    ) -> Void
  ) {
    let sequenceContext = context.indexedChild(
      kind: .init(rawValue: kindName.name),
      index: nextIndex
    )
    nextIndex += 1
    visitor(self, sequenceContext) {
      resolveNode(self, in: sequenceContext)
    }
  }

  private func payloadContext(
    index: Int,
    root: ResolveContext
  ) -> ResolveContext {
    root.indexedChild(
      kind: .init(rawValue: "PortalAttachment"),
      index: index
    )
  }
}

package func appendPortalDeclaredBuilderChildren<V: View>(
  from view: V,
  into children: inout [PortalAttachmentPayload]
) {
  var nextIndex = 0
  appendPortalDeclaredBuilderChildren(
    from: view,
    in: .root,
    kindName: .group,
    nextIndex: &nextIndex,
    into: &children
  )
}

package func appendPortalDeclaredBuilderChildren<V: View>(
  from view: V,
  in context: DeclaredPayloadTraversalContext,
  kindName: ViewKind,
  nextIndex: inout Int,
  into children: inout [PortalAttachmentPayload]
) {
  let erased: Any = view
  if let structural = erased as? any DeclaredChildrenView {
    structural.appendPortalDeclaredChildren(
      in: context,
      kindName: kindName,
      nextIndex: &nextIndex,
      into: &children
    )
    return
  }
  nextIndex += 1
  children.append(
    PortalAttachmentPayload {
      view
    }
  )
}

package func portalDeclaredBuilderChildren<V: View>(
  from view: V
) -> [PortalAttachmentPayload] {
  var children: [PortalAttachmentPayload] = []
  appendPortalDeclaredBuilderChildren(
    from: view,
    into: &children
  )
  return children
}


package struct PortalAttachmentGroupView: PrimitiveView, IterativeResolvableView {
  package var kindName: ViewKind
  package var payloads: [PortalAttachmentPayload]

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    switch payloads.count {
    case 0: return .value([])
    default:
      context.recordResolvedComputation()
      let result = DeclaredChildrenWorkState()
      return resolveSequentially(Array(payloads.enumerated())) { index, payload in
        payload.resolveElementsWork(
          in: context.indexedChild(kind: .init(rawValue: kindName.name), index: index),
          placementRoot: context
        ).map {
          result.nodes.append(contentsOf: $0)
        }
      }.map {
        var metadata = SemanticMetadata()
        metadata.isAccessibilityContent = true
        let marksContent = kindName == .presentationContent || kindName == .toastContent
        return [
          ResolvedNode(
            identity: context.identity, kind: .view(kindName),
            typeDiscriminator: ObjectIdentifier(SynthesizedGroupWrapperMarker.self),
            children: result.nodes, environmentSnapshot: context.environment,
            transactionSnapshot: context.transaction, semanticMetadata: metadata
          ).decoratingChildren { children in
            if marksContent, children.count == 1 {
              children[0].presentationTransitionRole = .content
            }
          }
        ]
      }
    }
  }
}

import SwiftTUICore

package struct BuiltinItemPopoverPresentationModifier<
  Item: Identifiable & Sendable,
  PopoverContent: View
>: IterativePrimitiveViewModifier where Item.ID: Sendable {
  package var item: Binding<Item?>
  package var attachmentAnchor: PopoverAttachmentAnchor
  package var arrowEdge: Edge?
  package var transition: AnyTransition? = nil
  package var popoverContent: @MainActor (Item) -> PopoverContent
  package var popoverContentStateOwnerScope: StateOwnerScope?
  package var dismissStateOwnerScope: StateOwnerScope?
  package var onDismiss: (@MainActor @Sendable () -> Void)? = nil
  package var onDismissStateOwnerScope: StateOwnerScope? = nil

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let itemBinding = item
    let attachmentAnchor = attachmentAnchor
    let arrowEdge = arrowEdge
    let transition = transition
    let popoverContent = popoverContent
    let popoverContentStateOwnerScope = popoverContentStateOwnerScope
    let dismissStateOwnerScope = dismissStateOwnerScope
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let popoverStyle = context.environmentValues.popoverStyle
    let styleInputs = PortalStyleResolveInputs(context)
    return resolveItemPresentationModifier(
      content: content,
      item: itemBinding,
      in: context
    ) { background, triggerIdentity, currentItem in
      let resolvedStyle = styleInputs.resolvedPopoverStyle(style: popoverStyle)
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(
        for: background,
        token: .item(.popover, AnyID(currentItem.id))
      )
      let item = popoverPresentationItem(
        id: portalEntryID,
        sourceIdentity: backgroundIdentity,
        attachmentAnchor: attachmentAnchor,
        arrowEdge: arrowEdge,
        modalPolicy: .disablesBaseInteraction,
        resolvedStyle: resolvedStyle,
        transition: transition,
        contentPayloads: withStateOwnerScope(popoverContentStateOwnerScope) {
          portalDeclaredBuilderChildren(from: popoverContent(currentItem))
        },
        dismiss: { [itemBinding, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
          withStateOwnerScope(dismissStateOwnerScope) {
            itemBinding.wrappedValue = nil
          }
          requestPresentationDismissReconcile(
            dismissInvalidator,
            triggerIdentity: triggerIdentity
          )
        },
        onDismiss: onDismiss
      )
      return popoverDeclarationValue(item, backgroundIdentity: backgroundIdentity)
    }
  }
}

package struct PopoverTipModifier<Tip: PopoverTip>: IterativePrimitiveViewModifier {
  @State private var dismissedTipIDs: Set<Tip.ID> = []

  package var tip: Tip?
  package var isPresented: Binding<Bool>?
  package var attachmentAnchor: PopoverAttachmentAnchor
  package var arrowEdge: Edge?
  package var transition: AnyTransition? = nil
  package var action: @MainActor @Sendable (PopoverTipAction) -> Void
  package var actionStateOwnerScope: StateOwnerScope?
  package var dismissStateOwnerScope: StateOwnerScope?
  package var onDismiss: (@MainActor @Sendable () -> Void)? = nil
  package var onDismissStateOwnerScope: StateOwnerScope? = nil

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    // Lever B for tips: only the hot `isPresented` binding read moves into
    // the trigger leaf. Tip eligibility and the one-shot dismissal `@State`
    // stay read here (moving a `@State` read to the leaf would rebind its
    // slot; dismissal is rare, so one background re-resolve on dismiss
    // matches the previous behavior).
    //
    // Suppressed states (no tip, ineligible, bindingless-dismissed) resolve
    // through the same wrapper topology as the active state. An early
    // `content.resolve(in: context)` return would flip the resolved kind at
    // this identity ("Presentation" ↔ the content's own kind) whenever
    // `tip`/eligibility churns, tearing down the subtree — including the
    // `@State` slot holding `dismissedTipIDs`, which must survive
    // `tip == nil` round trips so a dismissed tip stays suppressed when the
    // same tip ID returns.
    let tip = tip
    let suppressed: Bool
    if let tip, tip.isEligible {
      suppressed = isPresented == nil && dismissedTipIDs.contains(tip.id)
    } else {
      suppressed = true
    }

    let isPresented = isPresented
    let attachmentAnchor = attachmentAnchor
    let arrowEdge = arrowEdge
    let transition = transition
    let action = action
    let actionStateOwnerScope = actionStateOwnerScope
    let dismissStateOwnerScope = dismissStateOwnerScope
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let dismissedTipIDs = $dismissedTipIDs
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let popoverStyle = context.environmentValues.popoverStyle
    let styleInputs = PortalStyleResolveInputs(context)
    let isActive: @MainActor @Sendable () -> Bool
    if suppressed {
      isActive = { false }
    } else {
      isActive = { isPresented?.wrappedValue ?? true }
    }
    return resolvePresentationModifier(
      content: content,
      isActive: isActive,
      in: context
    ) { background, triggerIdentity in
      // Defensive: the leaf only requests a declaration while active, and a
      // suppressed resolve installs `isActive: { false }` — but a spared
      // leaf could still hold a declaration closure from the last active
      // resolve, so re-check here.
      guard !suppressed, let tip else {
        return .init(declarations: [])
      }
      let resolvedStyle = styleInputs.resolvedPopoverStyle(style: popoverStyle)
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(
        for: background,
        token: .item(.popoverTip, AnyID(tip.id))
      )
      let dismiss: @MainActor @Sendable () -> Void = {
        [
          isPresented, dismissStateOwnerScope, dismissInvalidator, triggerIdentity,
          dismissedTipIDs, tip
        ] in
        withStateOwnerScope(dismissStateOwnerScope) {
          if let isPresented {
            isPresented.wrappedValue = false
          } else {
            dismissedTipIDs.wrappedValue.insert(tip.id)
          }
        }
        requestPresentationDismissReconcile(
          dismissInvalidator,
          triggerIdentity: triggerIdentity
        )
      }
      let performAction: @MainActor @Sendable (PopoverTipAction) -> Void = { tipAction in
        withStateOwnerScope(actionStateOwnerScope) {
          action(tipAction)
        }
      }
      let tipActions = tip.actions
      var item = popoverPresentationItem(
        id: portalEntryID,
        sourceIdentity: backgroundIdentity,
        attachmentAnchor: attachmentAnchor,
        arrowEdge: arrowEdge,
        modalPolicy: tipActions.isEmpty ? .nonModal : .disablesBaseInteraction,
        resolvedStyle: resolvedStyle,
        transition: transition,
        contentPayloads: portalDeclaredBuilderChildren(
          from: PopoverTipContent(
            title: tip.title,
            message: tip.message,
            icon: tip.icon,
            actions: tipActions,
            action: performAction,
            dismiss: dismiss
          )
        ),
        dismiss: dismiss,
        onDismiss: onDismiss
      )
      item.enablementPolicy = .inheritsPresenter
      item.surfaceItem.title = tip.title.semanticMetadata.accessibilityLabel ?? tip.title.content
      return popoverDeclarationValue(item, backgroundIdentity: backgroundIdentity)
    }
  }
}

private struct PopoverTipContent: View {
  var title: Text
  var message: Text?
  var icon: Text?
  var actions: [PopoverTipAction]
  var action: @MainActor @Sendable (PopoverTipAction) -> Void
  var dismiss: @MainActor @Sendable () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 1) {
        if let icon {
          icon
        }
        title
          .bold()
      }
      if let message {
        message
          .foregroundStyle(.muted)
      }
      if !actions.isEmpty {
        HStack(spacing: 1) {
          ForEach(actions) { tipAction in
            Button(tipAction.title) {
              action(tipAction)
              dismiss()
            }
          }
        }
        .padding(.top, 1)
      }
    }
  }
}

@MainActor
package struct HostedPopoverPresentation: View {
  package var item: PopoverPresentationItem

  package init(
    item: PopoverPresentationItem
  ) {
    self.item = item
  }

  package var body: some View {
    // Only positioning needs geometry. Resolve the surface in the normal
    // portal pass so nested presentation declarations participate in that
    // pass's activation, refresh, and dismissal reconciliation.
    PopoverPlacementLayout(
      sourceIdentity: item.sourceIdentity,
      attachmentAnchor: item.attachmentAnchor,
      arrowEdge: item.arrowEdge,
      passive: item.modalPolicy == .nonModal
    ) {
      PortalSurfaceRoot(item: item.surfaceItem)
        .clipped()
        .presentationPanelTransition(item.surfaceItem.surface.transition)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

private struct PopoverPlacementLayout: Layout {
  var sourceIdentity: Identity
  var attachmentAnchor: PopoverAttachmentAnchor
  var arrowEdge: Edge?
  var passive: Bool

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews _: LayoutSubviews,
    cache _: inout Void
  ) -> LayoutSize {
    LayoutSize(
      width: resolvedLength(proposal.width, fallback: 10),
      height: resolvedLength(proposal.height, fallback: 10)
    )
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal _: ProposedViewSize,
    subviews: LayoutSubviews,
    cache _: inout Void
  ) {
    guard let surface = subviews.first else {
      return
    }

    let width = min(surface.sizeThatFits(.unspecified).width, max(0, bounds.size.width))
    let height = min(
      surface.sizeThatFits(.init(width: width, height: nil)).height, max(0, bounds.size.height))
    let size = CellSize(width: width, height: height)
    let origin = presentationSourceOrigin(
      for: size, source: surface.visibleSource(for: sourceIdentity, in: bounds),
      anchor: attachmentAnchor, in: bounds, preferredEdge: arrowEdge, gap: 1, passive: passive)
    let placed = origin == nil ? CellSize.zero : size
    surface.place(
      at: origin ?? .zero, proposal: .init(width: placed.width, height: placed.height),
      exactSize: placed)
  }
}

@MainActor
func popoverPresentationItem(
  id: PortalEntryID,
  sourceIdentity: Identity,
  attachmentAnchor: PopoverAttachmentAnchor,
  arrowEdge: Edge?,
  modalPolicy: PortalModalPolicy,
  resolvedStyle: ResolvedAnchoredSurfaceStyle,
  transition: AnyTransition? = nil,
  contentPayloads: [PortalAttachmentPayload],
  dismiss: @escaping @MainActor @Sendable () -> Void,
  onDismiss: (@MainActor @Sendable () -> Void)? = nil
) -> PopoverPresentationItem {
  let surfaceItem = PromptPresentationItem(
    id: id,
    title: "",
    surface: PreparedPortalSurface { _, _ in
      var surface = anchoredSurfacePresentation(
        resolvedStyle, accessibilityRole: .popover,
        createsFocusScope: modalPolicy == .disablesBaseInteraction)
      surface.transition = transition
      return surface
    },
    actionPayloads: [],
    messagePayloads: [],
    contentPayloads: contentPayloads,
    dismiss: dismiss,
    onDismiss: onDismiss
  )
  return PopoverPresentationItem(
    id: id,
    sourceIdentity: sourceIdentity,
    attachmentAnchor: attachmentAnchor,
    arrowEdge: arrowEdge,
    modalPolicy: modalPolicy,
    surfaceItem: surfaceItem
  )
}

@MainActor
func popoverDeclarationValue(
  _ item: PopoverPresentationItem,
  backgroundIdentity: Identity
) -> PresentationCoordinatorDeclarationPreferenceValue {
  .init(
    declarations: [
      .init(backgroundIdentity: backgroundIdentity) { registry in
        registry.popover.sync(
          sourceIdentity: backgroundIdentity,
          items: [item]
        )
      }
    ]
  )
}

private func resolvedLength(
  _ dimension: ProposedDimension,
  fallback: Int
) -> Int {
  switch dimension {
  case .finite(let value):
    max(0, value)
  case .infinity, .unspecified:
    max(0, fallback)
  }
}

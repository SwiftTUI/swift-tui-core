import SwiftTUICore

@_documentation(visibility: internal)
public struct BuiltinPromptPresentationModifier<Actions: View, Message: View>:
  IterativePrimitiveViewModifier
{
  var title: String
  var isPresented: Binding<Bool>
  var spec: PromptPresentationSpec
  var actions: Actions
  var message: Message
  var actionsStateOwnerScope: StateOwnerScope?
  var messageStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?
  var onDismiss: (@MainActor @Sendable () -> Void)? = nil
  var onDismissStateOwnerScope: StateOwnerScope? = nil

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let surface = spec.prepareSurface(context)
    return resolvePresentationModifier(
      content: content,
      isPresented: isPresented,
      in: context
    ) { background, triggerIdentity in
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(for: background, token: .family(spec.token))
      let dismiss: @MainActor @Sendable () -> Void = {
        [isPresented, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
        withStateOwnerScope(dismissStateOwnerScope) {
          isPresented.wrappedValue = false
        }
        requestPresentationDismissReconcile(
          dismissInvalidator,
          triggerIdentity: triggerIdentity
        )
      }
      let item = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: title,
        surface: surface,
        actionPayloads: withStateOwnerScope(actionsStateOwnerScope) {
          portalDeclaredBuilderChildren(from: actions)
        },
        messagePayloads: withStateOwnerScope(messageStateOwnerScope) {
          portalDeclaredBuilderChildren(from: message)
        },
        contentPayloads: [],
        dismiss: dismiss,
        onDismiss: onDismiss,
        actionDismissal: PromptActionDismissal(
          isPresented: isPresented, portalEntryID: portalEntryID, dismiss: dismiss)
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity) { registry in
            spec.reconcile(
              registry,
              backgroundIdentity,
              item
            )
          }
        ]
      )
    }
  }
}

@_documentation(visibility: internal)
public struct BuiltinSheetPresentationModifier<SheetContent: View>: IterativePrimitiveViewModifier {
  var title: String
  var isPresented: Binding<Bool>
  var spec: PromptPresentationSpec
  var sheetContent: SheetContent
  var sheetContentStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?
  var onDismiss: (@MainActor @Sendable () -> Void)? = nil
  var onDismissStateOwnerScope: StateOwnerScope? = nil

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let surface = spec.prepareSurface(context)
    return resolvePresentationModifier(
      content: content,
      isPresented: isPresented,
      in: context
    ) { background, triggerIdentity in
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(for: background, token: .family(spec.token))
      let item = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: title,
        surface: surface,
        actionPayloads: [],
        messagePayloads: [],
        contentPayloads: withStateOwnerScope(sheetContentStateOwnerScope) {
          portalDeclaredBuilderChildren(from: sheetContent)
        },
        dismiss: { [isPresented, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
          withStateOwnerScope(dismissStateOwnerScope) {
            isPresented.wrappedValue = false
          }
          requestPresentationDismissReconcile(
            dismissInvalidator,
            triggerIdentity: triggerIdentity
          )
        },
        onDismiss: onDismiss
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity, presenterValues: spec.presenterValues) {
            registry in
            spec.reconcile(
              registry,
              backgroundIdentity,
              item
            )
          }
        ]
      )
    }
  }
}

package struct BuiltinItemPromptPresentationModifier<
  Item: Identifiable & Sendable,
  Actions: View,
  Message: View
>: IterativePrimitiveViewModifier where Item.ID: Sendable {
  var title: String
  var item: Binding<Item?>
  var spec: PromptPresentationSpec
  var actions: @MainActor (Item) -> Actions
  var message: @MainActor (Item) -> Message
  var actionsStateOwnerScope: StateOwnerScope?
  var messageStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?
  var onDismiss: (@MainActor @Sendable () -> Void)?
  var onDismissStateOwnerScope: StateOwnerScope?

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let itemBinding = item
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let surface = spec.prepareSurface(context)
    return resolveItemPresentationModifier(
      content: content,
      item: itemBinding,
      in: context
    ) { background, triggerIdentity, currentItem in
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(
        for: background,
        token: .item(spec.token, AnyID(currentItem.id))
      )
      let dismiss: @MainActor @Sendable () -> Void = {
        [itemBinding, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
        withStateOwnerScope(dismissStateOwnerScope) {
          itemBinding.wrappedValue = nil
        }
        requestPresentationDismissReconcile(
          dismissInvalidator,
          triggerIdentity: triggerIdentity
        )
      }
      let presentationItem = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: title,
        surface: surface,
        actionPayloads: withStateOwnerScope(actionsStateOwnerScope) {
          portalDeclaredBuilderChildren(from: actions(currentItem))
        },
        messagePayloads: withStateOwnerScope(messageStateOwnerScope) {
          portalDeclaredBuilderChildren(from: message(currentItem))
        },
        contentPayloads: [],
        dismiss: dismiss,
        onDismiss: onDismiss,
        actionDismissal: PromptActionDismissal(
          item: itemBinding, portalEntryID: portalEntryID, dismiss: dismiss)
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity) { registry in
            spec.reconcile(registry, backgroundIdentity, presentationItem)
          }
        ]
      )
    }
  }
}

package struct BuiltinItemSheetPresentationModifier<
  Item: Identifiable & Sendable,
  SheetContent: View
>: IterativePrimitiveViewModifier where Item.ID: Sendable {
  var title: String
  var item: Binding<Item?>
  var spec: PromptPresentationSpec
  var sheetContent: @MainActor (Item) -> SheetContent
  var sheetContentStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?
  var onDismiss: (@MainActor @Sendable () -> Void)?
  var onDismissStateOwnerScope: StateOwnerScope?

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let itemBinding = item
    let sourceEnvironment = context.environmentValues
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let surface = spec.prepareSurface(context)
    return resolveItemPresentationModifier(
      content: content,
      item: itemBinding,
      in: context
    ) { background, triggerIdentity, currentItem in
      let backgroundIdentity = background.identity
      let selectedID = currentItem.id
      let portalEntryID = presentationAttachment(
        for: background,
        token: .item(spec.token, AnyID(selectedID))
      )
      let presentationItem = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: title,
        surface: surface,
        actionPayloads: [],
        messagePayloads: [],
        itemContent: { [sheetContent, sheetContentStateOwnerScope] in
          // Layout can refresh the declaration after the portal has composed.
          // Restore the author's scope, leaving the mounted surface as the
          // graph reader. An outgoing attachment keeps its own selection.
          withStateOwnerScope(sheetContentStateOwnerScope) {
            EnvironmentValuesStorage.binding(sourceEnvironment) {
              let live = itemBinding.wrappedValue
              let selected = live.flatMap { $0.id == selectedID ? $0 : nil } ?? currentItem
              return portalDeclaredBuilderChildren(from: sheetContent(selected))
            }
          }
        },
        dismiss: { [itemBinding, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
          withStateOwnerScope(dismissStateOwnerScope) {
            // A captured dismissal can run after selection has changed, even before
            // the next frame has replaced the outgoing surface.
            guard spec.presenterValues == nil || itemBinding.wrappedValue?.id == selectedID else {
              return
            }
            itemBinding.wrappedValue = nil
          }
          requestPresentationDismissReconcile(
            dismissInvalidator,
            triggerIdentity: triggerIdentity
          )
        },
        onDismiss: onDismiss
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity, presenterValues: spec.presenterValues) {
            registry in
            spec.reconcile(registry, backgroundIdentity, presentationItem)
          }
        ]
      )
    }
  }
}

package struct MenuStylePresentationModifier<MenuContent: View>: IterativePrimitiveViewModifier {
  var isPresented: Binding<Bool>
  var menuContent: MenuContent
  var menuContentStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?
  var resolvedStyle: ResolvedAnchoredSurfaceStyle

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let spec = menuPromptPresentationSpec(resolvedStyle: resolvedStyle)
    let surface = spec.prepareSurface(context)
    return resolvePresentationModifier(
      content: content,
      isPresented: isPresented,
      in: context
    ) { background, triggerIdentity in
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(for: background, token: .family(spec.token))
      let item = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: "",
        surface: surface,
        actionPayloads: [],
        messagePayloads: [],
        contentPayloads: withStateOwnerScope(menuContentStateOwnerScope) {
          portalDeclaredBuilderChildren(from: menuContent)
        },
        dismiss: { [isPresented, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
          withStateOwnerScope(dismissStateOwnerScope) {
            isPresented.wrappedValue = false
          }
          requestPresentationDismissReconcile(
            dismissInvalidator,
            triggerIdentity: triggerIdentity
          )
        }
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity) { registry in
            spec.reconcile(
              registry,
              backgroundIdentity,
              item
            )
          }
        ]
      )
    }
  }
}

/// Sheet variant that absorbs `paletteCommand` contributions from the
/// subtree via `PaletteCommandsPreferenceKey` and projects them into its style.
@_documentation(visibility: internal)
public struct BuiltinPaletteSheetPresentationModifier: IterativePrimitiveViewModifier {
  package let title: String
  package let transition: AnyTransition?
  package let isPresented: Binding<Bool>
  package let sheetContentStateOwnerScope: StateOwnerScope?
  package let dismissStateOwnerScope: StateOwnerScope?
  package let onDismiss: (@MainActor @Sendable () -> Void)?
  package let onDismissStateOwnerScope: StateOwnerScope?

  package init(
    title: String,
    transition: AnyTransition? = nil,
    isPresented: Binding<Bool>,
    sheetContentStateOwnerScope: StateOwnerScope?,
    dismissStateOwnerScope: StateOwnerScope?,
    onDismiss: (@MainActor @Sendable () -> Void)?,
    onDismissStateOwnerScope: StateOwnerScope?
  ) {
    self.title = title
    self.transition = transition
    self.isPresented = isPresented
    self.sheetContentStateOwnerScope = sheetContentStateOwnerScope
    self.dismissStateOwnerScope = dismissStateOwnerScope
    self.onDismiss = onDismiss
    self.onDismissStateOwnerScope = onDismissStateOwnerScope
  }

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let dismissInvalidator = context.invalidationProxy?.invalidator
    let onDismiss = presentationDismissObserver(
      onDismiss,
      stateOwnerScope: onDismissStateOwnerScope
    )
    let spec = palettePromptPresentationSpec(transition: transition)
    // Read while closed too, so a retained declaration observes style changes
    // before its next opening. The body itself resolves only when presented.
    let style = context.environmentValues.paletteStyle
    let terminalSize = context.environmentValues.terminalSize
    let prominence = context.environmentValues.controlProminence
    let styleEnvironment = context.environmentValues.styleEnvironmentSnapshot
    // Absorbed `paletteCommand(...)` contributions are captured off the
    // background before they are cleared, so they reach the palette body
    // even when the background is reused (toggle-only frames) rather than
    // re-resolved.
    var absorbed: [ActivePaletteCommand] = []
    let surface = spec.prepareSurface(context)
    return resolvePresentationModifier(
      content: content,
      isPresented: isPresented,
      in: context,
      prepareBackground: { background in
        absorbed = background.preferenceValues[PaletteCommandsPreferenceKey.self]
        background.preferenceValues[PaletteCommandsPreferenceKey.self] = []
      }
    ) { background, triggerIdentity in
      let backgroundIdentity = background.identity
      let portalEntryID = presentationAttachment(for: background, token: .family(spec.token))
      let dismiss: @MainActor @Sendable () -> Void = {
        [isPresented, dismissStateOwnerScope, dismissInvalidator, triggerIdentity] in
        withStateOwnerScope(dismissStateOwnerScope) {
          isPresented.wrappedValue = false
        }
        requestPresentationDismissReconcile(dismissInvalidator, triggerIdentity: triggerIdentity)
      }
      let item = PromptPresentationItem(
        id: portalEntryID,
        enablementPolicy: spec.enablementPolicy,
        title: title,
        surface: surface,
        actionPayloads: [],
        messagePayloads: [],
        contentPayloads: withStateOwnerScope(sheetContentStateOwnerScope) {
          portalDeclaredBuilderChildren(
            from: PaletteStyleHost(
              style: style, title: title, commands: absorbed, sourceIdentity: context.identity,
              terminalSize: terminalSize, prominence: prominence,
              styleEnvironment: styleEnvironment,
              isPresented: { [isPresented, dismissStateOwnerScope] in
                withStateOwnerScope(dismissStateOwnerScope) { isPresented.wrappedValue }
              }, dismiss: dismiss)
          )
        },
        dismiss: dismiss,
        onDismiss: onDismiss
      )

      return .init(
        declarations: [
          .init(backgroundIdentity: backgroundIdentity) { registry in
            spec.reconcile(
              registry,
              backgroundIdentity,
              item
            )
          }
        ]
      )
    }.map { nodes in
      nodes.map { node in
        var node = node
        // The declaration remains an absorption boundary while closed.
        node.layoutMetadata = node.layoutMetadata.settingLayoutValue(
          context.identity, for: ObjectIdentifier(PaletteSheetBoundary.self),
          debugName: "palette-sheet", debugValue: title)
        return node
      }
    }
  }
}

extension View {
  /// Presents a palette of the `paletteCommand(...)` contributions
  /// absorbed from this view’s subtree, including when the sheet is closed.
  ///
  /// A palette is declaration plus command data: the framework renders the
  /// commands, so there is no content closure. The snapshot is recomputed
  /// each resolve, so an open palette stays in sync with subtree changes.
  ///
  /// Apply `paletteStyle(_:)` to the result to style this sheet.
  @MainActor
  public func paletteSheet<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    paletteSheet(title, isPresented: isPresented, transition: nil, onDismiss: onDismiss)
  }

  /// Presents the collected commands with an explicit transition on the dropdown.
  @MainActor
  public func paletteSheet<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    modifier(
      BuiltinPaletteSheetPresentationModifier(
        title: String(title), transition: transition,
        isPresented: isPresented,
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }
}

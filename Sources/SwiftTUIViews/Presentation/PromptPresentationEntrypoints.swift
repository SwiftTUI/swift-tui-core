import SwiftTUICore

package struct PromptPresentationSpec: Sendable {
  package var presenterValues: PresenterSurfaceValues? = nil
  package var token: PresentationKind
  package var defaultDismissTitle: String
  package var enablementPolicy: PresentationEnablementPolicy
  package var prepareSurface: @MainActor @Sendable (ResolveContext) -> PreparedPortalSurface
  package var reconcile:
    @MainActor @Sendable (PresentationCoordinatorRegistry, Identity, PromptPresentationItem) -> Void
}

package func alertPromptPresentationSpec() -> PromptPresentationSpec {
  promptPresentationSpec(
    token: .alert, alignment: .center, accessibilityRole: .alert,
    defaultDismissTitle: "Dismiss", baseline: .init(),
    reconcile: { registry, identity, item in
      registry.alert.sync(sourceIdentity: identity, items: [item])
    })
}

package func confirmationDialogPromptPresentationSpec() -> PromptPresentationSpec {
  promptPresentationSpec(
    token: .confirmationDialog, alignment: .bottomLeading, accessibilityRole: .confirmationDialog,
    defaultDismissTitle: "Cancel",
    baseline: .init(
      headerTone: .accent, minimumWidth: 20, maximumWidth: nil,
      scrollMinimumHeight: 3, scrollIdealHeight: 4, scrollMaximumHeight: 6),
    reconcile: { registry, identity, item in
      registry.confirmationDialog.sync(sourceIdentity: identity, items: [item])
    })
}

private func promptPresentationSpec(
  token: PresentationKind,
  alignment: Alignment,
  accessibilityRole: AccessibilityRole,
  defaultDismissTitle: String,
  baseline: ResolvedPromptSurfaceStyle,
  reconcile:
    @escaping @MainActor @Sendable (
      PresentationCoordinatorRegistry, Identity, PromptPresentationItem
    ) -> Void
) -> PromptPresentationSpec {
  .init(
    token: token, defaultDismissTitle: defaultDismissTitle,
    enablementPolicy: .independent,
    prepareSurface: { context in
      let style = context.environmentValues.promptStyle
      let inputs = PortalStyleResolveInputs(context)
      return PreparedPortalSurface { hasMessage, hasActions in
        var resolvedStyle = inputs.resolvedPromptStyle(
          style: style, baseline: baseline, hasMessage: hasMessage, hasActions: hasActions)
        // Give up the outer margin before clipping the header or buttons.
        // Reserve one header row and up to two rows of actions.
        let size = inputs.terminalSize
        let narrow = size.width - 2 < resolvedStyle.minimumWidth
        let messageRows = max(1, size.height - resolvedStyle.contentInsets.vertical - 3)
        let short = messageRows - 2 < resolvedStyle.scrollMinimumHeight
        resolvedStyle.minimumWidth = min(size.width, resolvedStyle.minimumWidth)
        if short {
          resolvedStyle.scrollMinimumHeight = min(messageRows, resolvedStyle.scrollMinimumHeight)
          resolvedStyle.scrollIdealHeight = min(messageRows, resolvedStyle.scrollIdealHeight)
          resolvedStyle.scrollMaximumHeight = min(messageRows, resolvedStyle.scrollMaximumHeight)
        }
        return PortalSurfacePresentation(
          alignment: alignment, backdropOpacity: resolvedStyle.backdropOpacity,
          hostInsets: .init(horizontal: narrow ? 0 : 1, vertical: short ? 0 : 1),
          accessibilityRole: accessibilityRole
        ) { [resolvedStyle] item in
          PromptActionPortalSurface(
            item: item, resolvedStyle: resolvedStyle, compactHeight: short)
        }
      }
    }, reconcile: reconcile)
}

package func menuPromptPresentationSpec(
  resolvedStyle: ResolvedAnchoredSurfaceStyle = .init()
) -> PromptPresentationSpec {
  .init(
    token: .menu, defaultDismissTitle: "Close",
    enablementPolicy: .inheritsPresenter,
    prepareSurface: { _ in
      PreparedPortalSurface { _, _ in
        anchoredSurfacePresentation(
          resolvedStyle, accessibilityRole: .group,
          hostInsets: .init(top: 0, leading: 1, bottom: 0, trailing: 0))
      }
    },
    reconcile: { registry, identity, item in
      registry.menu.sync(sourceIdentity: identity, items: [item])
    })
}

package func sheetPromptPresentationSpec(
  backdropOpacity: Double = 0.35,
  container: SheetSurfaceContainer = .standard
) -> PromptPresentationSpec {
  let baseline = ResolvedSheetSurfaceStyle(
    container: container, backdropOpacity: backdropOpacity,
    minimumWidth: container == .dropdown ? 0 : 20)
  return .init(
    token: .sheet, defaultDismissTitle: "Close",
    enablementPolicy: .independent,
    prepareSurface: { context in
      let style = context.environmentValues.sheetStyle
      let inputs = PortalStyleResolveInputs(context)
      return PreparedPortalSurface { _, _ in
        sheetSurfacePresentation(inputs.resolvedSheetStyle(style: style, baseline: baseline))
      }
    },
    reconcile: { registry, identity, item in
      registry.sheet.sync(sourceIdentity: identity, items: [item])
    })
}

/// Palette declarations keep their fixed dropdown surface until their own
/// data-driven style resolves one; SheetStyle does not govern them.
package func palettePromptPresentationSpec(transition: AnyTransition? = nil)
  -> PromptPresentationSpec
{
  .init(
    token: .sheet, defaultDismissTitle: "Close",
    enablementPolicy: .independent,
    prepareSurface: { _ in
      PreparedPortalSurface { _, _ in
        PortalSurfacePresentation(alignment: .topLeading, accessibilityRole: .sheet) { item in
          // A scrolling dropdown uses the available viewport up to the style's cap.
          // Its unconstrained ideal height would clip the last selected commands.
          let style = ResolvedSheetSurfaceStyle(container: .dropdown, minimumWidth: 0)
          PresentationPlacementLayout(
            layout: .container(
              pinned: [.top, .horizontal], inset: 0, height: .cells(style.scrollMaximumHeight)),
            source: item.portalEntryID.sourceIdentity
          ) {
            DropdownContentPortalSurface(item: item, resolvedStyle: style)
              .presentationPanelTransition(transition)
          }
        }
      }
    },
    reconcile: { registry, identity, item in
      registry.sheet.sync(sourceIdentity: identity, items: [item])
    })
}

@MainActor
private func sheetSurfacePresentation(_ resolvedStyle: ResolvedSheetSurfaceStyle)
  -> PortalSurfacePresentation
{
  switch resolvedStyle.container {
  case .standard:
    PortalSurfacePresentation(
      alignment: .center, backdropOpacity: resolvedStyle.backdropOpacity,
      hostInsets: .init(horizontal: 1, vertical: 1), accessibilityRole: .sheet
    ) { item in StandardContentPortalSurface(item: item, resolvedStyle: resolvedStyle) }
  case .dropdown:
    PortalSurfacePresentation(
      alignment: .topLeading, backdropOpacity: resolvedStyle.backdropOpacity,
      accessibilityRole: .sheet
    ) { item in DropdownContentPortalSurface(item: item, resolvedStyle: resolvedStyle) }
  }
}

package func fullScreenCoverPromptPresentationSpec() -> PromptPresentationSpec {
  .init(
    token: .fullScreenCover, defaultDismissTitle: "Close",
    enablementPolicy: .independent,
    prepareSurface: { context in
      let style = context.environmentValues.fullScreenCoverStyle
      let inputs = PortalStyleResolveInputs(context)
      return PreparedPortalSurface { _, _ in
        let resolvedStyle = inputs.resolvedFullScreenCoverStyle(
          style: style, baseline: ResolvedFullScreenSurfaceStyle())
        return PortalSurfacePresentation(alignment: .topLeading, accessibilityRole: .sheet) {
          item in
          FullScreenContentPortalSurface(item: item, resolvedStyle: resolvedStyle)
        }
      }
    },
    reconcile: { registry, identity, item in
      registry.sheet.sync(sourceIdentity: identity, items: [item])
    })
}

@MainActor
package func anchoredSurfacePresentation(
  _ resolvedStyle: ResolvedAnchoredSurfaceStyle,
  accessibilityRole: AccessibilityRole,
  createsFocusScope: Bool = true,
  hostInsets: EdgeInsets = .zero
) -> PortalSurfacePresentation {
  PortalSurfacePresentation(
    alignment: .topLeading, hostInsets: hostInsets, isIntrinsic: true,
    accessibilityRole: accessibilityRole, createsFocusScope: createsFocusScope
  ) { item in
    AnchoredContentPortalSurface(
      content: VStack(alignment: .leading, spacing: 0) {
        PortalAttachmentSequenceView(payloads: item.contentPayloads, marksPresentationContent: true)
      }, resolvedStyle: resolvedStyle, semanticMetadata: item.semanticMetadata)
  }
}

extension View {
  /// Presents an alert with a default dismiss action.
  public func alert<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    alert(title, isPresented: isPresented, transition: nil, onDismiss: onDismiss)
  }

  /// Presents an alert with a default dismiss action.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func alert<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    let spec = alertPromptPresentationSpec().withTransition(transition)
    return modifier(
      BuiltinPromptPresentationModifier(
        title: String(title),
        isPresented: isPresented,
        spec: spec,
        actions: defaultPresentationActions(
          defaultDismissTitle: spec.defaultDismissTitle,
          isPresented: isPresented,
          dismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
        ),
        message: EmptyView(),
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents an alert with custom actions and message content.
  public func alert<S: StringProtocol, Actions: View, Message: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: () -> Actions,
    @ViewBuilder message: () -> Message
  ) -> some View {
    alert(
      title, isPresented: isPresented, transition: nil, onDismiss: onDismiss, actions: actions,
      message: message)
  }

  /// Presents an alert with custom actions and message content.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func alert<S: StringProtocol, Actions: View, Message: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: () -> Actions,
    @ViewBuilder message: () -> Message
  ) -> some View {
    modifier(
      BuiltinPromptPresentationModifier(
        title: String(title),
        isPresented: isPresented,
        spec: alertPromptPresentationSpec().withTransition(transition),
        actions: actions(),
        message: message(),
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents an alert for the current optional item with a default dismiss action.
  public func alert<S: StringProtocol, Item: Identifiable & Sendable>(
    _ title: S,
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View where Item.ID: Sendable {
    alert(title, item: item, transition: nil, onDismiss: onDismiss)
  }

  /// Presents an alert for the current optional item with a default dismiss action.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func alert<S: StringProtocol, Item: Identifiable & Sendable>(
    _ title: S,
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View where Item.ID: Sendable {
    let spec = alertPromptPresentationSpec().withTransition(transition)
    let dismissStateOwnerScope = makePortalAttachmentStateOwnerScope()
    return modifier(
      BuiltinItemPromptPresentationModifier(
        title: String(title),
        item: item,
        spec: spec,
        actions: { _ in
          defaultItemPresentationActions(
            defaultDismissTitle: spec.defaultDismissTitle,
            item: item,
            dismissStateOwnerScope: dismissStateOwnerScope
          )
        },
        message: { _ in EmptyView() },
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: dismissStateOwnerScope,
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents an alert whose actions and message receive the current optional item.
  public func alert<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    Actions: View,
    Message: View
  >(
    _ title: S,
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: @escaping @MainActor (Item) -> Actions,
    @ViewBuilder message: @escaping @MainActor (Item) -> Message
  ) -> some View where Item.ID: Sendable {
    alert(
      title, item: item, transition: nil, onDismiss: onDismiss, actions: actions, message: message)
  }

  /// Presents an alert whose actions and message receive the current optional item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func alert<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    Actions: View,
    Message: View
  >(
    _ title: S,
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: @escaping @MainActor (Item) -> Actions,
    @ViewBuilder message: @escaping @MainActor (Item) -> Message
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemPromptPresentationModifier(
        title: String(title),
        item: item,
        spec: alertPromptPresentationSpec().withTransition(transition),
        actions: actions,
        message: message,
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents a confirmation dialog with a default dismiss action.
  public func confirmationDialog<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    confirmationDialog(title, isPresented: isPresented, transition: nil, onDismiss: onDismiss)
  }

  /// Presents a confirmation dialog with a default dismiss action.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func confirmationDialog<S: StringProtocol>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View {
    let spec = confirmationDialogPromptPresentationSpec().withTransition(transition)
    return modifier(
      BuiltinPromptPresentationModifier(
        title: String(title),
        isPresented: isPresented,
        spec: spec,
        actions: defaultPresentationActions(
          defaultDismissTitle: spec.defaultDismissTitle,
          isPresented: isPresented,
          dismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
        ),
        message: EmptyView(),
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents a confirmation dialog with custom actions and message content.
  public func confirmationDialog<S: StringProtocol, Actions: View, Message: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: () -> Actions,
    @ViewBuilder message: () -> Message
  ) -> some View {
    confirmationDialog(
      title, isPresented: isPresented, transition: nil, onDismiss: onDismiss, actions: actions,
      message: message)
  }

  /// Presents a confirmation dialog with custom actions and message content.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func confirmationDialog<S: StringProtocol, Actions: View, Message: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: () -> Actions,
    @ViewBuilder message: () -> Message
  ) -> some View {
    modifier(
      BuiltinPromptPresentationModifier(
        title: String(title),
        isPresented: isPresented,
        spec: confirmationDialogPromptPresentationSpec().withTransition(transition),
        actions: actions(),
        message: message(),
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents a confirmation dialog for the current optional item.
  public func confirmationDialog<S: StringProtocol, Item: Identifiable & Sendable>(
    _ title: S,
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View where Item.ID: Sendable {
    confirmationDialog(title, item: item, transition: nil, onDismiss: onDismiss)
  }

  /// Presents a confirmation dialog for the current optional item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func confirmationDialog<S: StringProtocol, Item: Identifiable & Sendable>(
    _ title: S,
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil
  ) -> some View where Item.ID: Sendable {
    let spec = confirmationDialogPromptPresentationSpec().withTransition(transition)
    let dismissStateOwnerScope = makePortalAttachmentStateOwnerScope()
    return modifier(
      BuiltinItemPromptPresentationModifier(
        title: String(title),
        item: item,
        spec: spec,
        actions: { _ in
          defaultItemPresentationActions(
            defaultDismissTitle: spec.defaultDismissTitle,
            item: item,
            dismissStateOwnerScope: dismissStateOwnerScope
          )
        },
        message: { _ in EmptyView() },
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: dismissStateOwnerScope,
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents a confirmation dialog whose builders receive the current item.
  public func confirmationDialog<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    Actions: View,
    Message: View
  >(
    _ title: S,
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: @escaping @MainActor (Item) -> Actions,
    @ViewBuilder message: @escaping @MainActor (Item) -> Message
  ) -> some View where Item.ID: Sendable {
    confirmationDialog(
      title, item: item, transition: nil, onDismiss: onDismiss, actions: actions, message: message)
  }

  /// Presents a confirmation dialog whose builders receive the current item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func confirmationDialog<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    Actions: View,
    Message: View
  >(
    _ title: S,
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder actions: @escaping @MainActor (Item) -> Actions,
    @ViewBuilder message: @escaping @MainActor (Item) -> Message
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemPromptPresentationModifier(
        title: String(title),
        item: item,
        spec: confirmationDialogPromptPresentationSpec().withTransition(transition),
        actions: actions,
        message: message,
        actionsStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        messageStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents custom sheet content without a title.
  public func sheet<SheetContent: View>(
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: () -> SheetContent
  ) -> some View {
    sheet(isPresented: isPresented, transition: nil, onDismiss: onDismiss, content: sheetContent)
  }

  /// Presents custom sheet content without a title.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func sheet<SheetContent: View>(
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: () -> SheetContent
  ) -> some View {
    modifier(
      BuiltinSheetPresentationModifier(
        title: "",
        isPresented: isPresented,
        spec: sheetPromptPresentationSpec().withTransition(transition),
        sheetContent: sheetContent(),
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents titled custom sheet content.
  public func sheet<S: StringProtocol, SheetContent: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: () -> SheetContent
  ) -> some View {
    sheet(
      title, isPresented: isPresented, transition: nil, onDismiss: onDismiss, content: sheetContent)
  }

  /// Presents titled custom sheet content.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func sheet<S: StringProtocol, SheetContent: View>(
    _ title: S,
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: () -> SheetContent
  ) -> some View {
    modifier(
      BuiltinSheetPresentationModifier(
        title: String(title),
        isPresented: isPresented,
        spec: sheetPromptPresentationSpec().withTransition(transition),
        sheetContent: sheetContent(),
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents custom sheet content for the current optional item.
  public func sheet<Item: Identifiable & Sendable, SheetContent: View>(
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: @escaping @MainActor (Item) -> SheetContent
  ) -> some View where Item.ID: Sendable {
    sheet(item: item, transition: nil, onDismiss: onDismiss, content: sheetContent)
  }

  /// Presents custom sheet content for the current optional item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func sheet<Item: Identifiable & Sendable, SheetContent: View>(
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: @escaping @MainActor (Item) -> SheetContent
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemSheetPresentationModifier(
        title: "",
        item: item,
        spec: sheetPromptPresentationSpec().withTransition(transition),
        sheetContent: sheetContent,
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents titled custom sheet content for the current optional item.
  public func sheet<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    SheetContent: View
  >(
    _ title: S,
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: @escaping @MainActor (Item) -> SheetContent
  ) -> some View where Item.ID: Sendable {
    sheet(title, item: item, transition: nil, onDismiss: onDismiss, content: sheetContent)
  }

  /// Presents titled custom sheet content for the current optional item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func sheet<
    S: StringProtocol,
    Item: Identifiable & Sendable,
    SheetContent: View
  >(
    _ title: S,
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content sheetContent: @escaping @MainActor (Item) -> SheetContent
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemSheetPresentationModifier(
        title: String(title),
        item: item,
        spec: sheetPromptPresentationSpec().withTransition(transition),
        sheetContent: sheetContent,
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents content that occupies the full terminal surface.
  public func fullScreenCover<CoverContent: View>(
    isPresented: Binding<Bool>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content coverContent: () -> CoverContent
  ) -> some View {
    fullScreenCover(
      isPresented: isPresented, transition: nil, onDismiss: onDismiss, content: coverContent)
  }

  /// Presents content that occupies the full terminal surface.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func fullScreenCover<CoverContent: View>(
    isPresented: Binding<Bool>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content coverContent: () -> CoverContent
  ) -> some View {
    modifier(
      BuiltinSheetPresentationModifier(
        title: "",
        isPresented: isPresented,
        spec: fullScreenCoverPromptPresentationSpec().withTransition(transition),
        sheetContent: coverContent(),
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

  /// Presents full-screen content for the current optional item.
  public func fullScreenCover<
    Item: Identifiable & Sendable,
    CoverContent: View
  >(
    item: Binding<Item?>,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content coverContent: @escaping @MainActor (Item) -> CoverContent
  ) -> some View where Item.ID: Sendable {
    fullScreenCover(item: item, transition: nil, onDismiss: onDismiss, content: coverContent)
  }

  /// Presents full-screen content for the current optional item.
  ///
  /// An explicit transition animates the entire surface and fades its backdrop
  /// in place. A transition with its own timing can run on a plain binding write.
  public func fullScreenCover<
    Item: Identifiable & Sendable,
    CoverContent: View
  >(
    item: Binding<Item?>,
    transition: AnyTransition?,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content coverContent: @escaping @MainActor (Item) -> CoverContent
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemSheetPresentationModifier(
        title: "",
        item: item,
        spec: fullScreenCoverPromptPresentationSpec().withTransition(transition),
        sheetContent: coverContent,
        sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss,
        onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()
      )
    )
  }

}

@MainActor
private func defaultPresentationActions(
  defaultDismissTitle: String,
  isPresented: Binding<Bool>,
  dismissStateOwnerScope: StateOwnerScope?
) -> Button<Text> {
  Button(
    defaultDismissTitle,
    action: {
      withStateOwnerScope(dismissStateOwnerScope) {
        isPresented.wrappedValue = false
      }
    }
  )
}

@MainActor
private func defaultItemPresentationActions<Item>(
  defaultDismissTitle: String,
  item: Binding<Item?>,
  dismissStateOwnerScope: StateOwnerScope?
) -> Button<Text> {
  Button(
    defaultDismissTitle,
    action: {
      withStateOwnerScope(dismissStateOwnerScope) {
        item.wrappedValue = nil
      }
    }
  )
}

public import SwiftTUICore

/// Paint applied to the scene behind a presentation. It never changes input routing.
public struct PresentationBackdrop: Equatable, Sendable {
  private init(_ paint: AnyShapeStyle?) { self.paint = paint }
  let paint: AnyShapeStyle?

  /// Leaves the underlying scene as drawn.
  public static let unchanged = Self(nil)

  /// Blends the theme background over earlier layers. The amount is clamped to 0...1.
  public static func dim(_ amount: Double) -> Self {
    guard amount.isFinite, amount > 0 else { return .unchanged }
    return Self(SemanticShapeStyle.background.opacity(min(amount, 1)))
  }

  /// Fills the viewport behind the panel with the given style.
  public static func fill(_ style: some ShapeStyle) -> Self {
    Self(AnyShapeStyle(style))
  }
}

extension View {
  /// Presents content in the scene while the binding is true.
  ///
  /// The modified view supplies the anchor for source-relative placement. Container
  /// layouts use the scene viewport even when the modified view has zero size.
  /// Change the layout, interaction or paint to update an existing presentation.
  /// The optional title labels the presentation for accessibility without adding a header.
  ///
  /// By default a modal panel leaves the scene visible and closes on Escape.
  /// A passive panel accepts no input. Pass an empty trigger set to require a binding
  /// write or an explicit dismissal. Give interactive panels a reachable way to close.
  /// A transition here applies to the whole panel and overrides a transition on the
  /// content root. With neither, opening and closing are immediate.
  public func presentation<Content: View>(
    _ title: String = "",
    isPresented: Binding<Bool>,
    layout: PresentationLayout = .container(),
    interaction: PresentationInteraction = .modal,
    backdrop: PresentationBackdrop = .unchanged,
    surfaceBackground: some ShapeStyle = .terminalSurfaceBackground,
    dismissOn: PresentationDismissalTriggers? = nil,
    transition: AnyTransition? = nil,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content: () -> Content
  ) -> some View {
    modifier(
      BuiltinSheetPresentationModifier(
        title: title, isPresented: isPresented,
        spec: PresenterSurfaceValues(
          title: title, layout: layout, interaction: interaction, backdrop: backdrop,
          background: AnyShapeStyle(surfaceBackground), dismissOn: dismissOn
        ).spec(transition: transition),
        sheetContent: content(), sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss, onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()))
  }

  /// Presents the selected item. A new value with the same ID refreshes the mounted view.
  ///
  /// Changing IDs replaces the presentation and starts fresh local state. Each committed
  /// removal calls `onDismiss` once. Layout, interaction, paint and transition precedence
  /// follow the Boolean overload.
  public func presentation<Item: Identifiable & Sendable, Content: View>(
    _ title: String = "",
    item: Binding<Item?>,
    layout: PresentationLayout = .container(),
    interaction: PresentationInteraction = .modal,
    backdrop: PresentationBackdrop = .unchanged,
    surfaceBackground: some ShapeStyle = .terminalSurfaceBackground,
    dismissOn: PresentationDismissalTriggers? = nil,
    transition: AnyTransition? = nil,
    onDismiss: (@MainActor @Sendable () -> Void)? = nil,
    @ViewBuilder content: @escaping @MainActor (Item) -> Content
  ) -> some View where Item.ID: Sendable {
    modifier(
      BuiltinItemSheetPresentationModifier(
        title: title, item: item,
        spec: PresenterSurfaceValues(
          title: title, layout: layout, interaction: interaction, backdrop: backdrop,
          background: AnyShapeStyle(surfaceBackground), dismissOn: dismissOn
        ).spec(transition: transition),
        sheetContent: content, sheetContentStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        dismissStateOwnerScope: makePortalAttachmentStateOwnerScope(),
        onDismiss: onDismiss, onDismissStateOwnerScope: makePortalAttachmentStateOwnerScope()))
  }
}

/// A layout-realized declaration may change after the portal composed. Compare
/// actual values to request a second pass only when the mounted surface changed.
/// A transaction, transition closure or declaration mint is not a layout input.
package struct PresenterSurfaceValues: Equatable, Sendable {
  let title: String
  let layout: PresentationLayout
  let interaction: PresentationInteraction
  let backdrop: PresentationBackdrop
  let background: AnyShapeStyle
  let dismissOn: PresentationDismissalTriggers?

  /// Reuse the sheet coordinator's activation and live payload. Neither the
  /// placement nor the appearance contributes to the portal identity.
  func spec(transition: AnyTransition?) -> PromptPresentationSpec {
    .init(
      presenterValues: self,
      token: .sheet, defaultDismissTitle: "Close", enablementPolicy: .independent,
      prepareSurface: { context in
        layout.diagnoseConflicts(in: context)
        let policy = PresentationInputPolicy(interaction: interaction, dismissOn: dismissOn)
        return PreparedPortalSurface { _, _ in
          PortalSurfacePresentation(
            alignment: .topLeading, accessibilityRole: policy.accessibilityRole,
            createsFocusScope: interaction == .modal, inputPolicy: policy
          ) { item in
            PresenterDefinedSurface(item: item, configuration: self, transition: transition)
          }
        }
      },
      reconcile: { registry, identity, item in
        registry.sheet.sync(sourceIdentity: identity, items: [item])
      })
  }
}

private struct PresenterDefinedSurface: View {
  let item: PromptPresentationItem
  let configuration: PresenterSurfaceValues
  let transition: AnyTransition?

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let paint = configuration.backdrop.paint {
        Rectangle().fill(paint)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .presentationBackdropTransition(transition)
      }
      PresentationPlacementLayout(
        layout: configuration.layout, source: item.portalEntryID.sourceIdentity,
        passive: configuration.interaction == .passive
      ) {
        PortalAttachmentGroupView(kindName: .presentationContent, payloads: item.contentPayloads)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .clipped()
          .background { Rectangle().fill(configuration.background) }
          .semanticMetadata(item.semanticMetadata)
          .presentationInput(item)
          .presentationPanelTransition(transition)
      }
    }
  }
}

import SwiftTUICore

/// The declaration captures its style environment before the presentation
/// trigger is evaluated. Even a closed declaration therefore records its
/// style read and cannot retain a stale style across an environment change.
package struct PreparedPortalSurface: Sendable {
  package var make: @Sendable (_ hasMessage: Bool, _ hasActions: Bool) -> PortalSurfacePresentation
}

/// Placement and a typed surface resolver selected by the declaration.
/// No originating-kind, body-mode, or chrome discriminator crosses this seam.
package struct PortalSurfacePresentation: Sendable {
  package var alignment: Alignment
  package var backdropOpacity: Double
  package var transition: AnyTransition?
  package var hostInsets: EdgeInsets
  package var isIntrinsic: Bool
  package var accessibilityRole: AccessibilityRole
  package var createsFocusScope: Bool
  package var inputPolicy: PresentationInputPolicy?
  private var resolveBody:
    @Sendable (PromptPresentationItem, ResolveContext) -> ResolveWork<ResolvedNode>

  package init<Content: View>(
    alignment: Alignment,
    backdropOpacity: Double = 0,
    hostInsets: EdgeInsets = .zero,
    isIntrinsic: Bool = false,
    accessibilityRole: AccessibilityRole,
    createsFocusScope: Bool = true,
    inputPolicy: PresentationInputPolicy? = nil,
    @ViewBuilder content: @escaping @Sendable (PromptPresentationItem) -> Content
  ) {
    self.alignment = alignment
    self.backdropOpacity = backdropOpacity
    self.hostInsets = hostInsets
    self.isIntrinsic = isIntrinsic
    self.accessibilityRole = accessibilityRole
    self.createsFocusScope = createsFocusScope
    self.inputPolicy = inputPolicy
    self.resolveBody = { item, context in resolveNodeWork(content(item), in: context) }
  }

  package func resolveWork(_ item: PromptPresentationItem, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
  {
    resolveBody(item, context)
  }

  package var semanticMetadata: SemanticMetadata {
    let metadata = SemanticMetadata(accessibilityRole: accessibilityRole)
    return createsFocusScope
      ? metadata.merging(focusStructureMetadata(scopeBoundary: true)) : metadata
  }
}

/// Whether the presentation is a new interaction domain or an extension of
/// its presenter. This is independent of whether it blocks background input.
package enum PresentationEnablementPolicy: Sendable {
  case inheritsPresenter
  case independent
}

package protocol PortalPresentationItem: Identifiable, Sendable where ID == PortalEntryID {
  var portalEntryID: PortalEntryID { get }
  var inputPolicy: PresentationInputPolicy? { get }
  var enablementPolicy: PresentationEnablementPolicy { get }
  var entryDismissObserver: ConfinedAction<Void>? { get }
}

extension PortalPresentationItem {
  package var id: PortalEntryID { portalEntryID }
  package var inputPolicy: PresentationInputPolicy? { nil }
  package var enablementPolicy: PresentationEnablementPolicy { .inheritsPresenter }
}

package struct PromptPresentationItem: PortalPresentationItem {
  package var inputPolicy: PresentationInputPolicy? { surface.inputPolicy }
  package var enablementPolicy: PresentationEnablementPolicy
  package var portalEntryID: PortalEntryID
  package var title: String
  package var surface: PortalSurfacePresentation
  package var actionPayloads: [PortalAttachmentPayload]
  package var messagePayloads: [PortalAttachmentPayload]
  private let declaredContent: [PortalAttachmentPayload]
  private let itemContent: ConfinedValue<() -> [PortalAttachmentPayload]>?

  /// The mounted surface reads its item while evaluating its body. Registry
  /// reconciliation and dismissal queries must not run the content builder.
  package var contentPayloads: [PortalAttachmentPayload] {
    itemContent?.value()?() ?? declaredContent
  }

  package var dismiss: ConfinedAction<Void>
  package var onDismiss: ConfinedAction<Void>?
  /// The dismissal an alert's or confirmation dialog's action row applies
  /// after each action runs; `nil` for every other surface.
  package var actionDismissal: PromptActionDismissal?

  package var entryDismissObserver: ConfinedAction<Void>? {
    onDismiss
  }

  package var semanticMetadata: SemanticMetadata {
    var metadata = surface.semanticMetadata
    if !title.isEmpty { metadata.accessibilityLabel = title }
    return metadata
  }

  package init(
    id: PortalEntryID,
    enablementPolicy: PresentationEnablementPolicy = .inheritsPresenter,
    title: String,
    surface: PreparedPortalSurface,
    actionPayloads: [PortalAttachmentPayload],
    messagePayloads: [PortalAttachmentPayload],
    contentPayloads: [PortalAttachmentPayload] = [],
    itemContent: (() -> [PortalAttachmentPayload])? = nil,
    dismiss: @escaping () -> Void,
    onDismiss: ConfinedAction<Void>? = nil,
    actionDismissal: PromptActionDismissal? = nil
  ) {
    self.portalEntryID = id
    self.enablementPolicy = enablementPolicy
    self.title = title
    self.surface = surface.make(
      messagePayloads.contains { $0.hasDeclaredContent },
      actionPayloads.contains { $0.hasDeclaredContent })
    self.actionPayloads = actionPayloads
    self.messagePayloads = messagePayloads
    self.declaredContent = contentPayloads
    self.itemContent = itemContent.map { ConfinedValue($0) }
    self.dismiss = ConfinedAction(perform: dismiss)
    self.onDismiss = onDismiss
    self.actionDismissal = actionDismissal
  }
}

/// SwiftUI's prompt rule: every action of an alert or confirmation dialog
/// dismisses the prompt after the action runs. The prompt surface installs it
/// on its action row (`PromptActionPortalSurface`), and a `Button` there runs
/// its action through ``perform(_:)``. An action that changes the prompt's
/// source itself — it dismisses the prompt, presents a different item, or
/// writes a binding that reports its writes (a `@State` projection) — keeps
/// that outcome, so an action that re-presents still works (STUI-1309).
///
/// Equal for reuse per activation: the closures read the presentation's
/// binding when they run, so an earlier resolve's copy behaves the same.
package struct PromptActionDismissal: Sendable, Equatable {
  private struct Source {
    /// The presented activation: `"presented"` for a Boolean prompt, the
    /// item's ID for an item prompt, `nil` when nothing is presented.
    var activation: AnyID?
    /// The binding's write identity, when its storage reports one.
    var writeIdentity: StateValueIdentity?
  }

  /// The prompt's source reader and dismiss action, held in the session's
  /// confined-value table: the environment carries only the handle.
  private struct Actions {
    var source: () -> Source
    var dismiss: () -> Void
  }

  private let portalEntryID: PortalEntryID
  private let bindingSourceID: AnyID?
  private let actions: ConfinedValue<Actions>

  package init(
    isPresented: Binding<Bool>,
    portalEntryID: PortalEntryID,
    dismiss: @escaping () -> Void
  ) {
    self.portalEntryID = portalEntryID
    bindingSourceID = isPresented.bindingSourceID
    actions = ConfinedValue(
      Actions(
        source: {
          Source(
            activation: isPresented.wrappedValue ? AnyID(true) : nil,
            writeIdentity: presentationWriteIdentity(of: isPresented)
          )
        },
        dismiss: dismiss
      )
    )
  }

  package init<Item: Identifiable & Sendable>(
    item: Binding<Item?>,
    portalEntryID: PortalEntryID,
    dismiss: @escaping () -> Void
  ) where Item.ID: Sendable {
    self.portalEntryID = portalEntryID
    bindingSourceID = item.bindingSourceID
    actions = ConfinedValue(
      Actions(
        source: {
          Source(
            activation: item.wrappedValue.map { AnyID($0.id) },
            writeIdentity: presentationWriteIdentity(of: item)
          )
        },
        dismiss: dismiss
      )
    )
  }

  /// The dismissal's closures on the session that made it, for a control to
  /// capture while it resolves; `nil` when `table` cannot reach them.
  package func resolved(preferring table: ConfinedValueTable?) -> ResolvedPromptActionDismissal? {
    guard let actions = actions.value(preferring: table) else { return nil }
    return ResolvedPromptActionDismissal(
      bindingSourceID: bindingSourceID,
      source: { actions.source().activation },
      writeIdentity: { actions.source().writeIdentity },
      dismiss: actions.dismiss
    )
  }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.portalEntryID.hasSameAttachment(as: rhs.portalEntryID)
  }
}

/// A ``PromptActionDismissal`` recovered on its session: plain closures a
/// control captures and runs around its action.
package struct ResolvedPromptActionDismissal {
  fileprivate let bindingSourceID: AnyID?
  fileprivate let source: () -> AnyID?
  fileprivate let writeIdentity: () -> StateValueIdentity?
  fileprivate let dismiss: () -> Void
  /// Runs `action`, then dismisses the prompt unless the action changed it.
  package func perform(_ action: () -> Void) {
    let beforeActivation = source()
    let beforeWriteIdentity = writeIdentity()
    if let bindingSourceID, bindingSourceID != bindingSourceID.derivationRoot {
      let root = bindingSourceID.derivationRoot
      var changedPresentation = false
      BindingWriteObservation.observe(
        { written in
          guard !changedPresentation else { return }
          if written == bindingSourceID {
            changedPresentation = true
          } else if written == root {
            // A write through the model can dismiss and re-present within the
            // action. Check the presentation after each store at its owner.
            changedPresentation = source() != beforeActivation
          }
        }, during: action)
      if changedPresentation { return }
    } else {
      action()
    }
    guard beforeActivation != nil else {
      return
    }
    // The action dismissed the prompt or presented a different item.
    guard source() == beforeActivation else {
      return
    }
    // The action wrote the binding itself, for instance to re-present.
    if let original = beforeWriteIdentity, let written = writeIdentity(),
      written !== original
    {
      return
    }
    dismiss()
  }
}

/// Only a whole storage slot can identify a write to this presentation.
/// An element or member inherits its owner's currency, which also changes
/// when an action writes a sibling. Its activation is checked directly.
func presentationWriteIdentity<Value>(of binding: Binding<Value>) -> StateValueIdentity? {
  guard let source = binding.bindingSourceID, source == source.derivationRoot else { return nil }
  return binding.valueIdentity?()
}

@available(*, unavailable)
extension ResolvedPromptActionDismissal: Sendable {}

private enum PromptActionDismissalKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: PromptActionDismissal? = nil
}

extension EnvironmentValues {
  /// The prompt dismissal a `Button` in an alert's or confirmation dialog's
  /// action row applies after its action runs.
  package var promptActionDismissal: PromptActionDismissal? {
    get { self[PromptActionDismissalKey.self] }
    set { self[PromptActionDismissalKey.self] = newValue }
  }
}

package struct PopoverPresentationItem: PortalPresentationItem {
  package var portalEntryID: PortalEntryID
  package var sourceIdentity: Identity
  package var attachmentAnchor: PopoverAttachmentAnchor
  package var arrowEdge: Edge?
  package var modalPolicy: PortalModalPolicy
  package var enablementPolicy: PresentationEnablementPolicy = .independent
  package var surfaceItem: PromptPresentationItem

  package var entryDismissObserver: ConfinedAction<Void>? {
    surfaceItem.onDismiss
  }

  package init(
    id: PortalEntryID,
    sourceIdentity: Identity,
    attachmentAnchor: PopoverAttachmentAnchor,
    arrowEdge: Edge?,
    modalPolicy: PortalModalPolicy,
    surfaceItem: PromptPresentationItem
  ) {
    self.portalEntryID = id
    self.sourceIdentity = sourceIdentity
    self.attachmentAnchor = attachmentAnchor
    self.arrowEdge = arrowEdge
    self.modalPolicy = modalPolicy
    self.surfaceItem = surfaceItem
  }
}

package struct ToastPresentationItem: PortalPresentationItem {
  package var portalEntryID: PortalEntryID
  package var contentPayloads: [PortalAttachmentPayload]
  /// The declaration's style, resolved at composition time — a toast's
  /// `stackIndex`/`stackCount` are only known once the coordinator has
  /// composed the active stack.
  package var style: AnyToastStyle
  package var duration: Double?
  package var transition: AnyTransition?
  package var sourceEnvironmentValues: EnvironmentValues?
  /// Plain and session-confined, like a prompt item's.
  package var dismiss: ConfinedAction<Void>
  package var onDismiss: ConfinedAction<Void>?

  // A toast overlay can host several independently-lived items. Each toast
  // row registers its own committed disappearance observer instead of using
  // the family overlay entry root.
  package var entryDismissObserver: ConfinedAction<Void>? {
    nil
  }

  package init(
    id: PortalEntryID,
    contentPayloads: [PortalAttachmentPayload],
    style: AnyToastStyle,
    duration: Double?,
    transition: AnyTransition? = nil,
    sourceEnvironmentValues: EnvironmentValues? = nil,
    dismiss: @escaping () -> Void,
    onDismiss: ConfinedAction<Void>? = nil
  ) {
    self.portalEntryID = id
    self.contentPayloads = contentPayloads
    self.style = style
    self.duration = duration
    self.transition = transition
    self.sourceEnvironmentValues = sourceEnvironmentValues
    self.dismiss = ConfinedAction(perform: dismiss)
    self.onDismiss = onDismiss
  }
}

/// The authored `onDismiss` of a presentation, run under its authoring
/// context and held by handle in the session's confined-value table so the
/// `Sendable` presentation item can carry it.
package func presentationDismissObserver(
  _ onDismiss: (() -> Void)?,
  stateOwnerScope: StateOwnerScope?,
  in context: ResolveContext
) -> ConfinedAction<Void>? {
  guard let onDismiss else {
    return nil
  }
  return ConfinedAction(
    perform: { [stateOwnerScope] in
      withStateOwnerScope(stateOwnerScope) {
        onDismiss()
      }
    },
    in: context.confinedValueTable ?? .current
  )
}

package func presentationAttachment(
  for node: ResolvedNode,
  token: PresentationToken
) -> PortalEntryID {
  PortalEntryID(
    sourceIdentity: node.identity,
    sourceStructuralPath: node.structuralPath,
    sourceEntityIdentity: node.entityIdentity,
    token: token
  )
}

package func presentationAttachmentID(for sourceIdentity: Identity, token: PresentationKind)
  -> PortalEntryID
{
  PortalEntryID(sourceIdentity: sourceIdentity, token: .family(token))
}

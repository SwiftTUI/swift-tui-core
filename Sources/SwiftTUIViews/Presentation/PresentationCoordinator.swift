import SwiftTUICore
import Synchronization

// MARK: - View Update Guard

package enum ViewUpdateGuard {
  private static let slot = ThreadScopedValue<Int>()

  package static var isUpdating: Bool {
    (slot.current ?? 0) > 0
  }

  package static func withViewUpdate<Result>(
    _ apply: () -> Result
  ) -> Result {
    slot.withValue((slot.current ?? 0) + 1, apply)
  }
}

/// Refuses imperative presentation mutations issued while a view body is
/// being evaluated.
///
/// SwiftUI reports "Modifying state during view update" as a runtime warning
/// and leaves the outcome undefined. SwiftTUI warns the same way in every
/// build configuration and defines the outcome: the mutation is refused, in
/// this frame and in every later one (`PresentationPortalState` does not
/// replay it at commit). Each refusal records one
/// `presentation.mutationDuringViewUpdate` warning through
/// `RuntimeIssueMailbox`, which surfaces it on the frame being
/// resolved and through the host's `RuntimeIssueSink`. Present or dismiss
/// from an action, a task, or a binding instead.
package enum PresentationMutationGuard {
  package static let mutationDuringViewUpdateCode = RuntimeIssue.Code.Presentation
    .mutationDuringViewUpdate.rawValue

  /// Test observer, called with the coordinator's message after each refusal
  /// is reported.
  package typealias InvalidMutationHandler = (String) -> Void
  /// Per thread: a test installs it on the thread its session runs on.
  package static var onInvalidMutation: InvalidMutationHandler? {
    get { invalidMutationHook.instance.handler }
    set { invalidMutationHook.instance.handler = newValue }
  }

  private final class HookBox {
    var handler: InvalidMutationHandler?
  }

  private static let invalidMutationHook = PerThreadInstance { HookBox() }

  /// Returns whether the coordinator method `call` may take effect now. Each
  /// method is the reason of its own warning, so one view that makes two
  /// different calls gets two.
  package static func allowMutation(
    _ call: String
  ) -> Bool {
    guard !ViewUpdateGuard.isUpdating else {
      let message = "\(call) must not be called during view update."
      RuntimeIssueMailbox.record(
        RuntimeIssue(
          severity: .warning,
          code: mutationDuringViewUpdateCode, origin: .app,
          message: message + " The mutation was refused.",
          reason: .init(rawValue: call),
          identity: ViewNodeContext.current?.identity
        )
      )
      onInvalidMutation?(message)
      return false
    }
    return true
  }
}

// MARK: - Public Coordinator Interface

package struct PresentationCoordinatorHandle<Item: Identifiable & Sendable>: Sendable
where Item.ID: Sendable {
  package let snapshotLabel: String
  package let isAvailable: Bool
  private let presentHandler: @Sendable (Item) -> Void
  private let dismissHandler: @Sendable (Item.ID) -> Void
  private let dismissActiveItemHandler: (@Sendable (Item.ID, Item) -> Void)?

  package init(
    snapshotLabel: String,
    isAvailable: Bool = true,
    present: @escaping @Sendable (Item) -> Void,
    dismiss: @escaping @Sendable (Item.ID) -> Void,
    dismissActiveItem: (@Sendable (Item.ID, Item) -> Void)? = nil
  ) {
    self.snapshotLabel = snapshotLabel
    self.isAvailable = isAvailable
    presentHandler = present
    dismissHandler = dismiss
    dismissActiveItemHandler = dismissActiveItem
  }

  /// Presents `item`. During a view update the call is refused with a runtime
  /// warning (see `PresentationMutationGuard`). When called outside a bound
  /// session turn (for example after an `await` in `.task`), the command is
  /// queued for the session to apply on its next turn.
  package func present(
    _ item: Item
  ) {
    presentHandler(item)
  }

  /// Dismisses the item with `id`. During a view update the call is refused
  /// with a runtime warning (see `PresentationMutationGuard`). When called
  /// outside a bound session turn, the command is queued for the session to
  /// apply on its next turn.
  package func dismiss(
    id: Item.ID
  ) {
    dismissHandler(id)
  }

  /// Dismisses the live registry's currently-active item for `id` (falling
  /// back to `fallback` if none is active) using the session's confined-value
  /// table. When called outside a bound session turn, the command is queued
  /// for the session to drain on its next turn so fire-time dismissal always
  /// resolves the current closure on the session itself.
  package func dismissActiveItem(
    id: Item.ID,
    fallback: Item
  ) {
    dismissActiveItemHandler?(id, fallback)
  }

  package static func unavailable(
    _ snapshotLabel: String
  ) -> Self {
    Self(
      snapshotLabel: snapshotLabel,
      isAvailable: false,
      present: { _ in },
      dismiss: { _ in }
    )
  }
}

extension PresentationCoordinatorHandle: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else {
      return false
    }
    // Handles are injected by one live portal state and route through that
    // state at call time; within a graph, family label + availability is the
    // stable semantic carrier. Unlike public custom environment actions there
    // is no user-authored closure surface here.
    return snapshotLabel == other.snapshotLabel
      && isAvailable == other.isAvailable
  }
}

package protocol PresentationCoordinator: AnyObject {
  associatedtype Item: Identifiable & Sendable where Item.ID: Sendable
  associatedtype Body: View

  static var zIndex: Int { get }

  init()

  @ViewBuilder
  func makeBody(for item: Item) -> Body

  func present(_ item: Item)
  func dismiss(id: Item.ID)
}

package enum PresentationOverlayCompositionPolicy: Sendable {
  /// Every active item owns a separately mounted overlay entry.
  case eachActiveItem

  /// Only the oldest active item is visible; later items wait in FIFO order.
  case oldestActiveItem

  /// One family-level entry renders the coordinator's aggregate item body.
  case aggregateNewestItem
}

package protocol ManagedPresentationCoordinator: PresentationCoordinator
where Item: PortalPresentationItem {
  static var modalPolicy: PortalModalPolicy { get }
  /// The kind that this coordinator hosts. It is one of the six kinds that
  /// ``PresentationKind/coordinatorKind`` returns.
  static var overlayKind: PresentationKind { get }
  static var overlayCompositionPolicy: PresentationOverlayCompositionPolicy { get }

  var isActive: Bool { get }
  var declaredSourceIdentities: Set<Identity> { get }
  var overlayItemsOldestFirst: [PresentationOverlayItem<Item>] { get }
  func activeItem(id: Item.ID) -> Item?
  func dismissAction(for item: Item) -> ConfinedAction<Void>?
  // Requirement (not just the extension default) so per-item policies like the
  // popover tip's read-only `.nonModal` dispatch dynamically through generic
  // coordinator boxes.
  func modalPolicy(for item: Item) -> PortalModalPolicy

  func beginSynchronizing()
  func sync(sourceIdentity: Identity, items: [Item])
  func endSynchronizing()
  func setImperativeInvalidationTarget(
    identity: Identity,
    invalidator: (any Invalidating)?
  )
  func makeCheckpoint() -> StoredPresentationCoordinatorCheckpoint<Item>
  func restoreCheckpoint(_ checkpoint: StoredPresentationCoordinatorCheckpoint<Item>)
}

extension ManagedPresentationCoordinator {
  package static var overlayCompositionPolicy: PresentationOverlayCompositionPolicy {
    .eachActiveItem
  }

  package func modalPolicy(
    for _: Item
  ) -> PortalModalPolicy {
    Self.modalPolicy
  }
}

// MARK: - Environment Handles

private enum AlertPresentationCoordinatorHandleKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = PresentationCoordinatorHandle<PromptPresentationItem>.unavailable(
    "AlertPresentationCoordinatorHandle"
  )
}

private enum ConfirmationDialogPresentationCoordinatorHandleKey: EnvironmentKey,
  UnattributedEnvironmentKey
{
  static let defaultValue = PresentationCoordinatorHandle<PromptPresentationItem>.unavailable(
    "ConfirmationDialogPresentationCoordinatorHandle"
  )
}

private enum ToastPresentationCoordinatorHandleKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = PresentationCoordinatorHandle<ToastPresentationItem>.unavailable(
    "ToastPresentationCoordinatorHandle"
  )
}

extension EnvironmentValues {
  /// Test seam for driving an alert through the portal's live environment.
  package var alertPresentationCoordinator: PresentationCoordinatorHandle<PromptPresentationItem> {
    get { self[AlertPresentationCoordinatorHandleKey.self] }
    set { self[AlertPresentationCoordinatorHandleKey.self] = newValue }
  }

  /// Test seam for driving a confirmation dialog through the portal's live environment.
  package var confirmationDialogPresentationCoordinator:
    PresentationCoordinatorHandle<PromptPresentationItem>
  {
    get { self[ConfirmationDialogPresentationCoordinatorHandleKey.self] }
    set { self[ConfirmationDialogPresentationCoordinatorHandleKey.self] = newValue }
  }

  package var toastPresentationCoordinator: PresentationCoordinatorHandle<ToastPresentationItem> {
    get { self[ToastPresentationCoordinatorHandleKey.self] }
    set { self[ToastPresentationCoordinatorHandleKey.self] = newValue }
  }

}

// MARK: - Declarative Reconciliation Preferences

/// Monotonic mint for declaration freshness. A presentation declaration is
/// value-carried (its payload is closures), so the portal cannot compare two
/// declarations' content — but it can tell a *re-built* declaration from a
/// committed one carried forward by a spared trigger leaf: every construction
/// mints a new generation.
package enum PresentationDeclarationGenerationMint {
  private static let nextGeneration = Atomic<UInt64>(0)

  package static func next() -> UInt64 {
    nextGeneration.wrappingAdd(1, ordering: .relaxed).newValue
  }
}

package struct PresentationCoordinatorDeclaration: Sendable {
  /// The identity of the background: the resolved view that the presentation
  /// modifier is attached to. The portal uses it as the source identity of
  /// the declaration's entries. A dismiss invalidates the trigger leaf's
  /// identity and not this one; only a toast, which has no trigger leaf,
  /// invalidates its background.
  package var backgroundIdentity: Identity
  /// An item replacement can change the active presentation without
  /// changing the identity of the view declaring it.
  package var selectedItemID: AnyID?
  package var presenterValues: PresenterSurfaceValues?
  /// A new payload for the same ID keeps its lifetime but refreshes its
  /// content. Only whole-slot bindings can certify that write.
  package var selectedItemWrite: StateValueIdentity?
  /// Construction-time mint — see ``PresentationDeclarationGenerationMint``.
  package var mintGeneration: UInt64
  /// The presenting declaration's inherited environment, captured when the
  /// declaration was built. Overlay entry composition resolves portal-hosted
  /// content under it (`ResolveContext.replacingEnvironmentValues`) so the
  /// presenter's authored environment reaches the presented content. `nil`
  /// for imperative presentations, which have no declaration context.
  package var sourceEnvironmentValues: EnvironmentValues?
  package var apply: ConfinedValue<(PresentationCoordinatorRegistry) -> Void>

  package init(
    backgroundIdentity: Identity,
    presenterValues: PresenterSurfaceValues? = nil,
    apply: @escaping (PresentationCoordinatorRegistry) -> Void
  ) {
    self.backgroundIdentity = backgroundIdentity
    self.presenterValues = presenterValues
    mintGeneration = PresentationDeclarationGenerationMint.next()
    self.apply = ConfinedValue(apply)
  }
}

package struct PresentationCoordinatorDeclarationPreferenceValue: Sendable,
  CustomStringConvertible,
  CustomDebugStringConvertible
{
  package var declarations: [PresentationCoordinatorDeclaration] = []

  package var description: String {
    debugDescription
  }

  package var debugDescription: String {
    let backgroundPaths = declarations.map(\.backgroundIdentity.path)
    return "PresentationCoordinatorDeclarationPreferenceValue(\(backgroundPaths))"
  }
}

package enum PresentationCoordinatorDeclarationPreferenceKey: PreferenceKey {
  package static let defaultValue = PresentationCoordinatorDeclarationPreferenceValue()

  package static func reduce(
    value: inout PresentationCoordinatorDeclarationPreferenceValue,
    nextValue: () -> PresentationCoordinatorDeclarationPreferenceValue
  ) {
    value.declarations.append(contentsOf: nextValue().declarations)
  }
}

// MARK: - Hosting Root

package func presentationPortalIdentity(
  for contentRootIdentity: Identity
) -> Identity {
  Identity(
    components: [
      "__TerminalUIPortalHost",
      contentRootIdentity.path.isEmpty ? "$root" : contentRootIdentity.path,
    ])
}

package struct PresentationPortalRoot<Content: View>: PrimitiveView, IterativeResolvableView {
  package var content: Content
  package var portalState: PresentationPortalDraft
  package var contentRootIdentity: Identity

  package init(
    content: Content,
    portalState: PresentationPortalDraft,
    contentRootIdentity: Identity
  ) {
    self.content = content
    self.portalState = portalState
    self.contentRootIdentity = contentRootIdentity
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    // Snapshot the three handles together, even when no descendant edits the
    // environment. Their actions still resolve through the live portal state.
    let contentContext = context.replacingIdentity(with: contentRootIdentity)
      .transformingEnvironment(\.self) { values in
        portalState.injectHandles(
          into: &values,
          hostIdentity: context.identity,
          invalidator: context.invalidationProxy?.invalidator
        )
      }

    return resolveNodeWork(content, in: contentContext).flatMap { baseNode in
      composePresentationPortalTreeWork(
        baseNode: baseNode,
        portalState: portalState,
        in: context
      ).map { [$0] }
    }
  }
}

package func composePresentationPortalTreeWork(
  baseNode: ResolvedNode,
  portalState: PresentationPortalDraft,
  in context: ResolveContext
) -> ResolveWork<ResolvedNode> {
  // The portal root is a graph-owned wrapper. Reconcile from the
  // current base snapshot before choosing the wrapper children so stale
  // declarations are removed through ordinary structural child diffing.
  //
  // Declarations emitted inside detached overlay content (a tip declared in
  // sheet content) never bubble into `baseNode` — they surface on the
  // overlay subtree, which only exists *after* composing. Seed the first
  // reconcile with the committed overlay host's declarations so steady
  // frames keep overlay-declared sources without re-minting them (activation
  // ordinals decide escape recency; a drop-and-re-add would make the entry
  // newest every escalated frame), then iterate to a bounded fixpoint: a
  // compose whose overlay subtree carries different declarations than the
  // reconcile consumed re-reconciles and recomposes. Activation, dismissal,
  // and content-refresh frames converge on the second compose; steady
  // frames exit after the first.
  let baseDeclarations = baseNode.preferenceValues[
    PresentationCoordinatorDeclarationPreferenceKey.self
  ].declarations
  let overlaysIdentity =
    context
    .child(component: .named("PortalHost"))
    .child(component: .named("overlays"))
    .identity
  let seedOverlayDeclarations =
    context.viewGraph?.node(at: overlaysIdentity)?.committed.preferenceValues[
      PresentationCoordinatorDeclarationPreferenceKey.self
    ].declarations ?? []

  var reconciledMints = declarationMints(baseDeclarations + seedOverlayDeclarations)
  var declarationsRefreshed = portalState.reconcile(baseDeclarations + seedOverlayDeclarations)
  func compose(_ remaining: Int) -> ResolveWork<ResolvedNode> {
    composePortalRootTreeWork(
      baseNode: baseNode,
      entries: portalState.overlayEntries(),
      in: context,
      forceEntryRefresh: declarationsRefreshed
    ).flatMap { composed in
      let composedDeclarations = composed.preferenceValues[
        PresentationCoordinatorDeclarationPreferenceKey.self
      ].declarations
      let composedMints = declarationMints(composedDeclarations)
      guard remaining > 0, composedMints != reconciledMints else {
        return .value(composed)
      }
      reconciledMints = composedMints
      let refreshed = portalState.reconcile(composedDeclarations)
      declarationsRefreshed = declarationsRefreshed || refreshed
      return compose(remaining - 1)
    }
  }
  return compose(3)
}

package func composePresentationPortalTree(
  baseNode: ResolvedNode, portalState: PresentationPortalDraft, in context: ResolveContext
) -> ResolvedNode {
  composePresentationPortalTreeWork(baseNode: baseNode, portalState: portalState, in: context).run()
}

/// The (background, mint-generation) fingerprint of a declaration list — the
/// fixpoint's convergence currency. Declarations are closure payloads, so
/// content cannot be compared; a rebuilt declaration mints a new generation.
private func declarationMints(
  _ declarations: [PresentationCoordinatorDeclaration]
) -> Set<DeclarationMint> {
  Set(
    declarations.map {
      DeclarationMint(
        backgroundIdentity: $0.backgroundIdentity, mintGeneration: $0.mintGeneration)
    }
  )
}

private struct DeclarationMint: Hashable {
  var backgroundIdentity: Identity
  var mintGeneration: UInt64
}

private func composePortalRootTreeWork(
  baseNode: ResolvedNode,
  entries: [OverlayStackEntry],
  in context: ResolveContext,
  forceEntryRefresh: Bool
) -> ResolveWork<ResolvedNode> {
  guard !entries.isEmpty else {
    return .value(
      ResolvedNode(
        identity: context.identity,
        structuralPath: context.structuralPath,
        structuralEdgeRole: .detachedOverlayRoot,
        kind: .view(.presentationPortalRoot),
        children: [baseNode],
        environmentSnapshot: context.environment,
        transactionSnapshot: context.transaction,
        surfaceComposition: .init(
          role: .detachedOverlayRoot,
          stableKey: context.structuralPath.description,
          invalidationScope: .fullSurfaceDiff
        )
      ))
  }

  return composeOverlayStackTreeWork(
    baseNode: baseNode,
    entries: entries,
    in: context,
    forceEntryRefresh: forceEntryRefresh
  )
}

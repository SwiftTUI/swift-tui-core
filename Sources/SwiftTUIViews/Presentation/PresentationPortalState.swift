import SwiftTUICore
import Synchronization

private final class WeakPresentationPortalState {
  weak var state: PresentationPortalState?

  init(_ state: PresentationPortalState) {
    self.state = state
  }
}

private enum PortalCommand: Sendable {
  case presentAlert(PromptPresentationItem)
  case dismissAlert(PromptPresentationItem.ID)
  case presentConfirmationDialog(PromptPresentationItem)
  case dismissConfirmationDialog(PromptPresentationItem.ID)
  case presentSheet(PromptPresentationItem)
  case dismissSheet(PromptPresentationItem.ID)
  case presentToast(ToastPresentationItem)
  case dismissToast(ToastPresentationItem.ID)
  case dismissActiveToast(ToastPresentationItem.ID, fallback: ToastPresentationItem)
}

/// Thread-safe command mailbox for imperative portal operations issued outside
/// a bound session turn (for example from a `.task` body after an `await`).
/// The session drains queued commands on its own turn where its
/// `ConfinedValueTable` is directly reachable.
private final class PortalCommandQueue: Sendable {
  private struct State {
    var pending: [PortalCommand] = []
    var weakWake: (any ThreadSafeInvalidating)?
    var hostIdentity: Identity?
  }

  private let state = Mutex(State())

  func configure(
    invalidator: (any Invalidating)?,
    hostIdentity: Identity?
  ) {
    let threadSafe = invalidator as? any ThreadSafeInvalidating
    state.withLock {
      $0.weakWake = threadSafe
      $0.hostIdentity = hostIdentity
    }
  }

  func enqueue(_ command: PortalCommand) {
    let target = state.withLock { state -> (any ThreadSafeInvalidating, Identity?)? in
      state.pending.append(command)
      guard let wake = state.weakWake else { return nil }
      return (wake, state.hostIdentity)
    }
    guard let (wake, hostIdentity) = target else { return }
    if let scheduler = wake as? any FrameScheduling {
      scheduler.requestExternalWake(reason: "portal-command")
    } else if let hostIdentity {
      wake.requestInvalidation(of: [hostIdentity])
    } else {
      wake.requestInvalidation(of: [])
    }
  }

  func drain() -> [PortalCommand] {
    state.withLock { state in
      guard !state.pending.isEmpty else { return [] }
      defer { state.pending.removeAll(keepingCapacity: true) }
      return state.pending
    }
  }
}

package final class PresentationPortalState {
  package struct Checkpoint: Sendable {
    fileprivate var registry: PresentationCoordinatorRegistry.Checkpoint
  }

  private var registry = PresentationCoordinatorRegistry()
  private var imperativeHostIdentity: Identity?
  private weak var imperativeInvalidator: (any Invalidating)?
  /// Frame-scoped declaration-emitter observations; reset by the frame head
  /// at every head attempt. Lives here (not on the per-frame draft) so
  /// evaluator closures captured on earlier frames keep a valid sink.
  package let triggerObservations = PresentationTriggerObservationLog()
  /// Imperative present/dismiss operations applied to the live registry since
  /// the newest draft was checkpointed. A draft commit replaces the live
  /// registry wholesale with the draft's copy, so an operation that landed
  /// while that frame was in flight would be silently wiped by the publish —
  /// input actions dispatch concurrently with the async frame pipeline, which
  /// makes that window routine, not exotic. `publish` replays the operations
  /// recorded after the committing draft's floor onto the incoming registry
  /// (the same shape as the graph draft's state-mutation overlay).
  private var pendingImperativeOperations: [(PresentationCoordinatorRegistry) -> Void] =
    []
  private let commandQueue = PortalCommandQueue()

  package init() {}

  package func makeCheckpoint() -> Checkpoint {
    Checkpoint(registry: registry.makeCheckpoint())
  }

  package func makeDraft() -> PresentationPortalDraft {
    PresentationPortalDraft(
      liveState: self,
      checkpoint: makeCheckpoint(),
      imperativeOperationFloor: pendingImperativeOperations.count
    )
  }

  fileprivate func publish(
    _ draft: PresentationPortalDraft
  ) {
    registry = draft.registry
    let missedOperations = pendingImperativeOperations[draft.imperativeOperationFloor...]
    if !missedOperations.isEmpty {
      retargetImperativeInvalidation()
      for operation in missedOperations {
        operation(registry)
      }
    }
    pendingImperativeOperations.removeAll(keepingCapacity: true)
  }

  /// Imperative present/dismiss handles route through this live state at call
  /// time. Env snapshots (and control action closures) captured by memo-reused
  /// subtrees outlive any single frame's draft registry, which is replaced
  /// wholesale at every commit — a handle bound to a draft's coordinator box
  /// goes silently dead after the next portal-root re-resolve. Binding to the
  /// live state keeps imperative presentation valid for the runtime's
  /// lifetime, and writing into the live registry (not an in-flight draft)
  /// survives frame aborts.
  package func injectHandles(
    into environmentValues: inout EnvironmentValues,
    hostIdentity: Identity,
    invalidator: (any Invalidating)?
  ) {
    imperativeHostIdentity = hostIdentity
    imperativeInvalidator = invalidator
    commandQueue.configure(invalidator: invalidator, hostIdentity: hostIdentity)
    // When called synchronously inside a bound session turn (button actions,
    // unit tests), the confined weak handle resolves immediately and mutates
    // the live registry inline. When called after a suspension where no
    // registry is bound (for example a toast auto-dismiss `.task`), the
    // `Sendable` command is queued and drained on the session's next turn.
    let state = ConfinedValue(WeakPresentationPortalState(self))
    let queue = commandQueue
    environmentValues.alertPresentationCoordinator = PresentationCoordinatorHandle(
      snapshotLabel: "AlertPresentation",
      present: { [state, queue] item in
        if let portal = state.value()?.state {
          portal.presentImperatively(item, on: \.alert)
        } else {
          queue.enqueue(.presentAlert(item))
        }
      },
      dismiss: { [state, queue] itemID in
        if let portal = state.value()?.state {
          portal.dismissImperatively(id: itemID, on: \.alert)
        } else {
          queue.enqueue(.dismissAlert(itemID))
        }
      }
    )
    environmentValues.confirmationDialogPresentationCoordinator = PresentationCoordinatorHandle(
      snapshotLabel: "ConfirmationDialogPresentation",
      present: { [state, queue] item in
        if let portal = state.value()?.state {
          portal.presentImperatively(item, on: \.confirmationDialog)
        } else {
          queue.enqueue(.presentConfirmationDialog(item))
        }
      },
      dismiss: { [state, queue] itemID in
        if let portal = state.value()?.state {
          portal.dismissImperatively(id: itemID, on: \.confirmationDialog)
        } else {
          queue.enqueue(.dismissConfirmationDialog(itemID))
        }
      }
    )

    environmentValues.toastPresentationCoordinator = PresentationCoordinatorHandle(
      snapshotLabel: "ToastPresentation",
      present: { [state, queue] item in
        if let portal = state.value()?.state {
          portal.presentImperatively(item, on: \.toast)
        } else {
          queue.enqueue(.presentToast(item))
        }
      },
      dismiss: { [state, queue] itemID in
        if let portal = state.value()?.state {
          portal.dismissImperatively(id: itemID, on: \.toast)
        } else {
          queue.enqueue(.dismissToast(itemID))
        }
      },
      dismissActiveItem: { [state, queue] itemID, fallback in
        if let portal = state.value()?.state {
          portal.dismissActiveToast(
            id: itemID,
            fallback: fallback,
            confinedValues: ConfinedValueTable.current
          )
        } else {
          queue.enqueue(.dismissActiveToast(itemID, fallback: fallback))
        }
      }
    )
  }

  /// Applies commands queued from off-turn callers (for example auto-dismiss
  /// `.task` bodies) on the session's own turn using `confinedValues`.
  package func drainPendingCommands(confinedValues: ConfinedValueTable) {
    let commands = commandQueue.drain()
    guard !commands.isEmpty else { return }
    for command in commands {
      switch command {
      case .presentAlert(let item):
        presentImperatively(item, on: \.alert)
      case .dismissAlert(let itemID):
        dismissImperatively(id: itemID, on: \.alert)
      case .presentConfirmationDialog(let item):
        presentImperatively(item, on: \.confirmationDialog)
      case .dismissConfirmationDialog(let itemID):
        dismissImperatively(id: itemID, on: \.confirmationDialog)
      case .presentSheet(let item):
        presentImperatively(item, on: \.sheet)
      case .dismissSheet(let itemID):
        dismissImperatively(id: itemID, on: \.sheet)
      case .presentToast(let item):
        presentImperatively(item, on: \.toast)
      case .dismissToast(let itemID):
        dismissImperatively(id: itemID, on: \.toast)
      case .dismissActiveToast(let itemID, let fallback):
        dismissActiveToast(id: itemID, fallback: fallback, confinedValues: confinedValues)
      }
    }
  }

  private func dismissActiveToast(
    id itemID: ToastPresentationItem.ID,
    fallback: ToastPresentationItem,
    confinedValues: ConfinedValueTable
  ) {
    let target = registry.toast.activeItem(id: itemID) ?? fallback
    target.dismiss((), preferring: confinedValues)
  }

  private func presentImperatively<C: ManagedPresentationCoordinator>(
    _ item: C.Item,
    on box: KeyPath<PresentationCoordinatorRegistry, PresentationCoordinatorBox<C>>
  ) where C.Item: PortalPresentationItem, C.Item.ID: Sendable {
    applyImperatively { registry in
      registry[keyPath: box].present(item)
    }
  }

  private func dismissImperatively<C: ManagedPresentationCoordinator>(
    id itemID: C.Item.ID,
    on box: KeyPath<PresentationCoordinatorRegistry, PresentationCoordinatorBox<C>>
  ) where C.Item: PortalPresentationItem, C.Item.ID: Sendable {
    applyImperatively { registry in
      registry[keyPath: box].dismiss(id: itemID)
    }
  }

  private func applyImperatively(
    _ operation: @escaping (PresentationCoordinatorRegistry) -> Void
  ) {
    retargetImperativeInvalidation()
    operation(registry)
    // During a view update `PresentationMutationGuard` refused the operation
    // and reported it. Replaying it at `publish` would apply it after the
    // update, so the refusal is final and the operation is not recorded.
    guard !ViewUpdateGuard.isUpdating else {
      return
    }
    pendingImperativeOperations.append(operation)
  }

  /// The current (live) registry's boxes are re-created on every draft
  /// publish, so the imperative invalidation target is re-applied at call
  /// time rather than at handle-injection time.
  private func retargetImperativeInvalidation() {
    guard let imperativeHostIdentity else {
      return
    }
    registry.setImperativeInvalidationTarget(
      identity: imperativeHostIdentity,
      invalidator: imperativeInvalidator
    )
  }

  package func overlayEntries() -> [OverlayStackEntry] {
    registry.overlayEntries()
  }

  fileprivate func dismissPresenter(id: PortalEntryID, activationOrdinal: Int) {
    registry.sheet.activeItem(id: id, activationOrdinal: activationOrdinal)?.dismiss()
  }

  package func dismissStack(
    excluding hidden: Set<PortalEntryID> = [],
    confinedValues: ConfinedValueTable? = nil
  ) -> DismissStack {
    registry.dismissStack(excluding: hidden, confinedValues: confinedValues)
  }
}

package final class PresentationPortalDraft {
  private let liveState: PresentationPortalState
  fileprivate let registry = PresentationCoordinatorRegistry()
  /// Count of live-state imperative operations already baked into this
  /// draft's checkpoint; `publish` replays only the operations past it.
  fileprivate let imperativeOperationFloor: Int
  private var didCommit = false
  private var didDiscard = false

  fileprivate init(
    liveState: PresentationPortalState,
    checkpoint: PresentationPortalState.Checkpoint,
    imperativeOperationFloor: Int
  ) {
    self.liveState = liveState
    self.imperativeOperationFloor = imperativeOperationFloor
    registry.restoreCheckpoint(checkpoint.registry)
  }

  package func injectHandles(
    into environmentValues: inout EnvironmentValues,
    hostIdentity: Identity,
    invalidator: (any Invalidating)?
  ) {
    precondition(!didCommit && !didDiscard)
    // Handles bind to the live state, not this draft's registry — see
    // ``PresentationPortalState/injectHandles(into:hostIdentity:invalidator:)``.
    liveState.injectHandles(
      into: &environmentValues,
      hostIdentity: hostIdentity,
      invalidator: invalidator
    )
  }

  @discardableResult
  package func reconcile(
    _ declarations: [PresentationCoordinatorDeclaration]
  ) -> Bool {
    precondition(!didCommit && !didDiscard)
    return registry.reconcile(declarations)
  }

  package func overlayEntries() -> [OverlayStackEntry] {
    precondition(!didCommit && !didDiscard)
    var entries = registry.overlayEntries()
    for index in entries.indices {
      guard case .presentation(.sheet, _) = entries[index].id,
        let id = entries[index].portalEntryID, registry.sheet.activeItem(id: id)?.inputPolicy != nil
      else { continue }
      // A captured environment action can outlive its draft, even across a
      // close and reopen of the same ID. Resolve it against the live activation.
      let ordinal = entries[index].ordering.activationOrdinal
      entries[index].dismiss = ConfinedAction(perform: { [weak liveState] in
        liveState?.dismissPresenter(id: id, activationOrdinal: ordinal)
      })
    }
    return entries
  }

  /// Sources with declaratively-synced items in this draft's (last committed)
  /// registry state — the escalation comparison baseline for the frame head.
  package func declaredSourceIdentities() -> Set<Identity> {
    precondition(!didCommit && !didDiscard)
    return registry.declaredSourceIdentities()
  }

  package func commit() {
    precondition(!didCommit && !didDiscard)
    liveState.publish(self)
    didCommit = true
  }

  package func discard() {
    precondition(!didCommit && !didDiscard)
    didDiscard = true
  }
}

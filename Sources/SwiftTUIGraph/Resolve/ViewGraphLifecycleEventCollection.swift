/// The descriptor fields that participate in equality, plus the identity
/// under which the event will be dispatched. A flattened view can emit the
/// same start from several backing nodes.
package struct TaskStartEventKey: Hashable {
  let identity: Identity
  let owner: Identity?
  let id: TaskDescriptor.ID
  let priority: ViewTaskPriority

  init(identity: Identity, task: TaskDescriptor) {
    self.identity = identity
    owner = task.owner
    id = task.id
    priority = task.priority
  }
}

/// A cancel must reach each backing node that could hold the running task.
package struct TaskCancelEventKey: Hashable {
  let viewNodeID: ViewNodeID?
  let task: TaskStartEventKey
}

@MainActor
enum ViewGraphLifecycleEventCollector {
  // The stable and structural cancel buffers cross as ONE `inout` group value:
  // they live in the caller's single stored `LifecycleEventBuffers` property,
  // and two simultaneous `inout` projections of one class ivar are a dynamic
  // exclusivity violation under the `_modify` field accessors.
  static func appendTaskCancelEvent(
    viewNodeID: ViewNodeID?,
    identity: Identity,
    task: TaskDescriptor,
    isStructural: Bool,
    buffers: inout ViewGraph.LifecycleEventBuffers
  ) {
    let key = TaskCancelEventKey(
      viewNodeID: viewNodeID, task: .init(identity: identity, task: task))
    guard buffers.taskCancelKeys.insert(key).inserted else { return }
    let event = LifecycleCommitEntry(
      viewNodeID: viewNodeID,
      identity: identity,
      operation: .taskCancel(task)
    )
    if isStructural {
      buffers.structuralTaskCancelEvents.append(event)
    } else {
      buffers.stableTaskCancelEvents.append(event)
    }
  }

  /// One start per (identity, descriptor) per frame plan. Two nodes emit the
  /// same task start when a host node's committed root aliases a descendant
  /// branch node's identity (`.background { if flag { Pane() } }`: the branch
  /// node's structural appearing arm fires while the host's stable diff also
  /// sees the task appear). The two events differ only in `viewNodeID` — the
  /// identity index re-aliases from the branch node to the host during the
  /// host's apply — so whole-event dedupe missed them, the commit effects
  /// carried both, and the second dispatch restarted the one-shot task 0-1ms
  /// after its first run (counter-demo RippleLayer, 2026-08-06; SwiftUI
  /// starts it once). Merge instead of append: keep one entry and refresh
  /// its node key to the latest non-nil claimant, which matches the
  /// end-of-frame index state that subsequent cancels resolve against. The
  /// cancel arm keeps whole-event identity: its double dispatch is what
  /// reaches a run keyed to either aliased node.
  static func appendTaskStartEvent(
    viewNodeID: ViewNodeID?,
    identity: Identity,
    task: TaskDescriptor,
    buffers: inout ViewGraph.LifecycleEventBuffers
  ) {
    let key = TaskStartEventKey(identity: identity, task: task)
    if let existingIndex = buffers.taskStartIndices[key] {
      if let viewNodeID {
        buffers.stableTaskStartEvents[existingIndex].viewNodeID = viewNodeID
      }
      return
    }
    buffers.taskStartIndices[key] = buffers.stableTaskStartEvents.count
    buffers.stableTaskStartEvents.append(
      LifecycleCommitEntry(
        viewNodeID: viewNodeID,
        identity: identity,
        operation: .taskStart(task)
      )
    )
  }

  static func nodeEmitsOwnLifecycleEvents(
    _ node: ViewNode,
    ownerNodeID: ViewNodeID?,
    ownerExists: Bool
  ) -> Bool {
    guard node.participatesInStructuralLifecycle else {
      return false
    }
    guard let ownerNodeID,
      ownerNodeID != node.viewNodeID,
      ownerExists
    else {
      return true
    }
    return false
  }

  static func frameLifecycleEventPlan(
    resolved: ResolvedNode,
    placed: ViewportVisibilitySummary?,
    nodesByNodeID: [ViewNodeID: ViewNode],
    nodeIDByIdentity: [Identity: ViewNodeID],
    frameOrder: [ViewNodeID],
    viewportLifecycleNodesByKey: [ViewportLifecycleKey: LifecycleStateNode],
    viewportLifecycleOrder: [ViewportLifecycleKey],
    stableTaskCancelEvents: [LifecycleCommitEntry],
    stableTaskStartEvents: [LifecycleCommitEntry],
    structuralAppearEvents: [LifecycleCommitEntry],
    structuralTaskCancelEvents: [LifecycleCommitEntry],
    structuralDisappearEvents: [LifecycleCommitEntry]
  ) -> ViewGraphFrameLifecycleEventPlan {
    ViewGraphLifecyclePlanner.plan(
      resolved: resolved,
      placed: placed,
      input: ViewGraphLifecyclePlanningInput(
        viewportLifecycleNodesByKey: viewportLifecycleNodesByKey,
        viewportLifecycleOrder: viewportLifecycleOrder,
        nodeIDByIdentity: nodeIDByIdentity,
        changeHandlerIDsByIdentity: frameOrder.compactMap { viewNodeID in
          guard let node = nodesByNodeID[viewNodeID],
            !node.pendingChangeHandlerIDs.isEmpty
          else {
            return nil
          }
          return (
            identity: node.identity,
            handlerIDs: node.pendingChangeHandlerIDs
          )
        },
        stableTaskCancelEvents: stableTaskCancelEvents,
        stableTaskStartEvents: stableTaskStartEvents,
        structuralAppearEvents: structuralAppearEvents,
        structuralTaskCancelEvents: structuralTaskCancelEvents,
        structuralDisappearEvents: structuralDisappearEvents
      )
    )
  }
}

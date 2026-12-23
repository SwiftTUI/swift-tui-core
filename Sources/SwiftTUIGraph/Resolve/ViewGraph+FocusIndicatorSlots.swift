// The focus-indicator slots that a control declares, and which invalidations
// they exempt.

extension ViewGraph {
  /// Records a focus-indicator-inert slot declaration on the declaring
  /// control's node — see `ViewNode.declareFocusIndicatorInertSlot(_:)`.
  /// No-op when the control has no graph node yet (a declaration always runs
  /// inside the control's own resolve, so the node exists on live paths).
  package func declareFocusIndicatorInertSlot(
    _ slotIdentity: Identity,
    forControl controlIdentity: Identity
  ) {
    guard let node = nodeIfExists(for: controlIdentity) else {
      if ReuseDenialTrace.isEnabled {
        ReuseDenialTrace.recordSuppressionScopeDescription(
          "inert-slot-NO-NODE(control=\(controlIdentity.path))"
        )
      }
      return
    }
    if ReuseDenialTrace.isEnabled,
      !node.focusIndicatorInertSlotIdentities.contains(slotIdentity)
    {
      ReuseDenialTrace.recordSuppressionScopeDescription(
        "inert-slot(control=\(controlIdentity.path),slot=\(slotIdentity.path))"
      )
    }
    node.declareFocusIndicatorInertSlot(slotIdentity)
  }

  /// Whether `identity` sits at or below a focus-indicator-inert slot that
  /// `member` (a focus/press suppression-scope member) itself declared, which
  /// exempts it from the member's descendant suppression cone. The slot node
  /// itself is included: its handed-down value is covered by the same promise.
  package func focusIndicatorInertSlotExempts(
    member: Identity,
    identity: Identity
  ) -> Bool {
    guard let node = nodeIfExists(for: member) else {
      return false
    }
    return node.focusIndicatorInertSlotIdentities.contains { slot in
      identity.isDescendant(of: slot)
    }
  }

  /// Whether the control at `identity` has declared any
  /// focus-indicator-inert slots. The run loop uses this to decide whether
  /// a focus/press move's tracker invalidation of that identity can ride the
  /// suppression scope instead of the frame's invalidation set — for a
  /// declaring control the invalidation's blanket descendant cone would
  /// conflict-deny exactly the content the slot declaration exempts.
  package func hasFocusIndicatorInertSlots(for identity: Identity) -> Bool {
    nodeIfExists(for: identity)?
      .focusIndicatorInertSlotIdentities.isEmpty == false
  }

  /// Records a focus-indicator value-verified slot declaration on the
  /// declaring control's node — see
  /// `ViewNode.declareFocusIndicatorValueVerifiedSlot(_:)`. No-op when the
  /// control has no graph node yet (a declaration always runs inside the
  /// control's own resolve, so the node exists on live paths).
  package func declareFocusIndicatorValueVerifiedSlot(
    _ slotIdentity: Identity,
    forControl controlIdentity: Identity
  ) {
    guard let node = nodeIfExists(for: controlIdentity) else {
      if ReuseDenialTrace.isEnabled {
        ReuseDenialTrace.recordSuppressionScopeDescription(
          "vv-slot-NO-NODE(control=\(controlIdentity.path))"
        )
      }
      return
    }
    if ReuseDenialTrace.isEnabled,
      !node.focusIndicatorValueVerifiedSlotIdentities.contains(slotIdentity)
    {
      ReuseDenialTrace.recordSuppressionScopeDescription(
        "vv-slot(control=\(controlIdentity.path),slot=\(slotIdentity.path))"
      )
    }
    node.declareFocusIndicatorValueVerifiedSlot(slotIdentity)
  }

  /// Whether `identity` sits at or below a focus-indicator value-verified
  /// slot that `member` (a focus/press suppression-scope member) itself
  /// declared. Such a descendant is exempt from the member's scheduling walk
  /// and from *memoized* (value-verified) reuse denial — but never from
  /// value-blind retained-reuse denial: the slot's handed-down value may flip with
  /// the member's focus indicator, and only an `Equatable`-equal value
  /// proves the subtree unchanged.
  package func focusIndicatorValueVerifiedSlotExempts(
    member: Identity,
    identity: Identity
  ) -> Bool {
    guard let node = nodeIfExists(for: member) else {
      return false
    }
    return node.focusIndicatorValueVerifiedSlotIdentities.contains { slot in
      identity.isDescendant(of: slot)
    }
  }

  /// Whether a runtime-focus side-field reader on the root path TO
  /// `identity` (self-inclusive) is AFFECTED by a focus/press move onto or
  /// off `identity`. The run loop's focus/press scope legs and the tracker's
  /// move-notification filter use this: framework controls compare the
  /// side-fields against identities at or below themselves, so a focus move
  /// onto `identity` can only change the output of readers on its root path
  /// — an identity whose path carries no affected reader needs no recompute
  /// cone at all (a chrome-only member).
  ///
  /// Two reader classes, distinguished by sentinel key:
  /// - `broadKey` readers recorded a plain side-field read; any move on
  ///   their path affects them.
  /// - `targetScopedKey` readers declared the exact identities they compare
  ///   against (`DependencySet.focusComparisonTargets`); they are affected
  ///   only when the moved identity is among their targets — a sheet's
  ///   `ScrollView` compares exclusively against itself and its synthetic
  ///   indicator identities, so a move onto an unrelated content descendant
  ///   leaves its output byte-identical and must not block that
  ///   descendant's demotion.
  ///
  /// Containment-bake and wrapper readers are outside this reasoning by
  /// construction: they record the wholesale-union `FocusedIdentityKey`
  /// dependency instead.
  package func hasRuntimeFocusReaderOnPath(
    affecting identity: Identity,
    broadKey: ObjectIdentifier,
    targetScopedKey: ObjectIdentifier
  ) -> Bool {
    let broadDependents = environmentDependents[broadKey] ?? []
    let targetScopedDependents = environmentDependents[targetScopedKey] ?? []
    guard !broadDependents.isEmpty || !targetScopedDependents.isEmpty else {
      return false
    }
    func isAffectedReader(_ nodeID: ViewNodeID, at prefix: Identity) -> Bool {
      if broadDependents.contains(nodeID) {
        if ReuseDenialTrace.isEnabled {
          ReuseDenialTrace.recordSuppressionScopeDescription(
            "focus-reader-path(reader=\(prefix.path))"
          )
        }
        return true
      }
      if targetScopedDependents.contains(nodeID),
        let node = nodeIfExists(for: nodeID),
        node.dependencies.focusComparisonTargets.contains(identity)
      {
        if ReuseDenialTrace.isEnabled {
          ReuseDenialTrace.recordSuppressionScopeDescription(
            "focus-reader-path(target-reader=\(prefix.path))"
          )
        }
        return true
      }
      return false
    }

    var current: Identity? = identity
    while let prefix = current {
      if let indexed = viewNodeID(for: prefix) {
        if isAffectedReader(indexed, at: prefix) { return true }
        // A wrapper such as a modified Group can commit its only child's
        // identity. The wrapper owns the index entry, but the child still
        // owns its focus reads and exact comparison targets.
        if let authored = flattenedAuthoredOwnerNodeIDByIdentity[prefix],
          authored != indexed, isAffectedReader(authored, at: prefix)
        {
          return true
        }
      }
      current = prefix.parent
    }
    return false
  }
}

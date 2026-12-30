package struct FocusedValuesRegistrationSnapshot {
  package var identity: Identity
  package var descendantIdentities: Set<Identity>
  package var values: FocusedValues
  package var isSceneValue: Bool
  /// See ``DefaultFocusScopeRegistrationSnapshot/ownerIdentity``.
  package var ownerIdentity: Identity?

  package init(
    identity: Identity,
    descendantIdentities: Set<Identity>,
    values: FocusedValues,
    isSceneValue: Bool = false,
    ownerIdentity: Identity? = nil
  ) {
    self.identity = identity
    self.descendantIdentities = descendantIdentities
    self.values = values.attributed(to: identity)
    self.isSceneValue = isSceneValue
    self.ownerIdentity = ownerIdentity
  }
}

package final class FocusedValuesRegistry: Equatable {
  package let registryIdentityToken = RuntimeRegistryIdentityToken.issue()
  private var registrations: [FocusedValuesRegistrationSnapshot] = []

  package init() {}

  nonisolated package static func == (
    lhs: FocusedValuesRegistry,
    rhs: FocusedValuesRegistry
  ) -> Bool {
    lhs === rhs
  }

  package func register(
    identity: Identity,
    descendantIdentities: Set<Identity>? = nil,
    values: FocusedValues,
    isSceneValue: Bool = false
  ) {
    guard !values.isEmpty else {
      return
    }

    let registration = FocusedValuesRegistrationSnapshot(
      identity: identity,
      descendantIdentities: descendantIdentities ?? [identity],
      values: values,
      isSceneValue: isSceneValue
    )

    merge(registration)
    ViewNodeContext.current?.recordFocusedValuesRegistration(registration)
  }

  package func focusedValues(
    for focusedIdentity: Identity?
  ) -> FocusedValues {
    // Snapshot-only clients have no tree to disambiguate authoring order.
    var merged = FocusedValues()
    for registration in registrations.reversed() where registration.isSceneValue {
      merged.merge(registration.values)
    }
    guard let focusedIdentity else { return merged }
    for registration in matchingPublishers(for: focusedIdentity) {
      merged.merge(registration.values)
    }
    return merged
  }

  private func matchingPublishers(for focusedIdentity: Identity)
    -> [FocusedValuesRegistrationSnapshot]
  {
    registrations.filter { registration in
      !registration.isSceneValue
        && (registration.descendantIdentities.contains(focusedIdentity)
          || registration.identity.isAncestor(of: focusedIdentity))
    }.sorted {
      if $0.identity.typedComponents.count == $1.identity.typedComponents.count {
        return $0.identity < $1.identity
      }
      return $0.identity.typedComponents.count < $1.identity.typedComponents.count
    }
  }

  /// Scene values follow committed tree order, independent of the order in
  /// which retained and freshly resolved nodes restored their registrations.
  /// A modal is a separate presentation. Its covered tree can remain resolved
  /// without contributing either a scene default or a focused override.
  package func focusedValues(
    for focusedIdentity: Identity?,
    in resolvedTree: ResolvedNode,
    activeModalRoot: Identity? = nil,
    ownerIdentity: Identity? = nil
  ) -> FocusedValues {
    guard !registrations.isEmpty else { return .init() }
    var scene: [Identity: FocusedValues] = [:]
    var local: [Identity: FocusedValues] = [:]
    for registration in registrations {
      if registration.isSceneValue {
        scene[registration.identity] = registration.values
      } else {
        local[registration.identity] = registration.values
      }
    }

    var root = resolvedTree
    if let activeModalRoot {
      var pending = [root]
      while let node = pending.popLast() {
        if (node.semanticMetadata.focusScopeIdentity ?? node.identity) == activeModalRoot {
          root = node
          break
        }
        pending.append(contentsOf: node.children.reversed())
      }
      guard (root.semanticMetadata.focusScopeIdentity ?? root.identity) == activeModalRoot
      else { return .init() }
    }

    var merged = FocusedValues()
    if !scene.isEmpty {
      var pending = [root]
      while let node = pending.popLast() {
        if var contribution = scene.removeValue(forKey: node.identity) {
          // Earlier siblings supply the default for every key they declare.
          contribution.merge(merged)
          merged = contribution
          if scene.isEmpty { break }
        }
        pending.append(contentsOf: node.children.reversed())
      }
    }
    guard let focusedIdentity, !local.isEmpty else { return merged }
    if let path = root.path(to: focusedIdentity) ?? ownerIdentity.flatMap({ root.path(to: $0) }) {
      for identity in path {
        if let values = local[identity] {
          merged.merge(values)
        }
      }
    } else {
      // Synthetic targets such as rich text links may have no resolved node.
      // Limit prefix matching to publishers still in this presentation.
      let visible = Set(root.collectIdentities())
      for publisher in matchingPublishers(for: focusedIdentity)
      where visible.contains(publisher.identity) {
        merged.merge(publisher.values)
      }
    }
    return merged
  }

  package func reset() {
    registrations.removeAll(keepingCapacity: true)
  }

  package func removeSubtrees(
    rootedAt roots: [Identity]
  ) {
    guard !roots.isEmpty else {
      return
    }

    registrations.removeAll { registration in
      focusRegistrationMatchesAnySubtreeRoot(
        identity: registration.identity,
        ownerIdentity: registration.ownerIdentity,
        roots: roots
      )
    }
  }

  package func snapshot() -> [FocusedValuesRegistrationSnapshot] {
    registrations
  }

  package func restore(
    _ snapshot: [FocusedValuesRegistrationSnapshot]
  ) {
    guard !snapshot.isEmpty else {
      return
    }

    // Merge same-identity entries exactly like `register` does (F103): a
    // bare append relied on callers always clearing before restoring, but
    // focus-binding churn restores over a live same-identity entry (caught
    // by the assert this merge replaced). Duplicates were mostly latent —
    // the consumers merge per identity — but a stale copy would still merge
    // its values over the churned entry's.
    for entry in snapshot {
      merge(entry)
    }
  }

  private func merge(_ entry: FocusedValuesRegistrationSnapshot) {
    if let existingIndex = registrations.firstIndex(where: {
      $0.identity == entry.identity && $0.isSceneValue == entry.isSceneValue
    }) {
      registrations[existingIndex].descendantIdentities.formUnion(entry.descendantIdentities)
      registrations[existingIndex].values.merge(entry.values)
    } else {
      registrations.append(entry)
    }
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension FocusedValuesRegistry: Sendable {}

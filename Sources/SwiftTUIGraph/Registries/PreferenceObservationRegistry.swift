package struct PreferenceObservationKeySuffix: Hashable, Sendable,
  CustomStringConvertible
{
  private let keyType: Any.Type
  package var preferenceKeyID: ObjectIdentifier { ObjectIdentifier(keyType) }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.preferenceKeyID == rhs.preferenceKeyID && lhs.ordinal == rhs.ordinal
  }
  package func hash(into hasher: inout Hasher) {
    hasher.combine(preferenceKeyID)
    hasher.combine(ordinal)
  }
  package var ordinal: Int

  package init<K: PreferenceKey>(
    key: K.Type,
    ordinal: Int
  ) {
    keyType = key
    self.ordinal = ordinal
  }

  package var description: String {
    "preference[\(String(reflecting: keyType))][\(ordinal)]"
  }
}

package typealias PreferenceObservationKey =
  ViewNodeRuntimeKey<PreferenceObservationKeySuffix>

package struct PreferenceObservationRegistrationSnapshot {
  package var identity: Identity
  package var key: PreferenceObservationKey
  package var handlerID: String { "\(identity)#\(key.suffix)" }
  fileprivate var box: any PreferenceObservationBox
  fileprivate let observesLayout: Bool

  fileprivate init(
    identity: Identity,
    key: PreferenceObservationKey,
    box: any PreferenceObservationBox, observesLayout: Bool = false
  ) {
    self.identity = identity
    self.key = key
    self.box = box
    self.observesLayout = observesLayout
  }
}

private protocol PreferenceObservationBox {
  func value<Value>(as type: Value.Type) -> Value?
  func changed(
    from previous: (any PreferenceObservationBox)?
  ) -> Bool
  func reading(_ preferences: PreferenceValues) -> any PreferenceObservationBox
  func apply()
}

private struct TypedPreferenceObservationBox<Key: PreferenceKey>: PreferenceObservationBox
where Key.Value: Equatable {
  let value: Key.Value
  let action: (Key.Value) -> Void

  func value<Value>(as type: Value.Type) -> Value? {
    value as? Value
  }

  func changed(
    from previous: (any PreferenceObservationBox)?
  ) -> Bool {
    guard let previous else {
      return value != Key.defaultValue
    }
    guard let previousValue: Key.Value = previous.value(as: Key.Value.self) else {
      return true
    }
    return previousValue != value
  }

  func reading(_ preferences: PreferenceValues) -> any PreferenceObservationBox {
    Self(value: preferences[Key.self], action: action)
  }

  func apply() {
    action(value)
  }
}

package final class PreferenceObservationRegistry: Equatable {
  package let registryIdentityToken = RuntimeRegistryIdentityToken.issue()
  private var registrations: [PreferenceObservationKey: PreferenceObservationRegistrationSnapshot] =
    [:]

  package init() {}

  nonisolated package static func == (
    lhs: PreferenceObservationRegistry,
    rhs: PreferenceObservationRegistry
  ) -> Bool {
    lhs === rhs
  }

  @discardableResult
  package func register<K: PreferenceKey>(
    identity: Identity,
    key: K.Type,
    value: K.Value,
    observesLayout: Bool = false,
    action: @escaping (K.Value) -> Void
  ) -> PreferenceObservationKey where K.Value: Equatable {
    let keyID = ObjectIdentifier(key)
    // A selective evaluation can be followed by a root evaluation in the
    // same draft. The registry still contains the first pass. Count within
    // the owner's current capture so the second pass replaces the same
    // observation instead of changing its identity and firing twice.
    let owner = ViewNodeContext.current
    let ordinal: Int
    if let owner {
      ordinal = owner.registeredHandlers.preferenceObservation.registrations.count {
        $0.key.ownerNodeID == owner.viewNodeID && $0.key.suffix.preferenceKeyID == keyID
      }
    } else {
      ordinal = registrations.keys.count {
        $0.ownerNodeID == nil && $0.suffix.preferenceKeyID == keyID
      }
    }
    let registrationKey = PreferenceObservationKey(
      ownerNodeID: owner?.viewNodeID,
      suffix: .init(
        key: key,
        ordinal: ordinal
      )
    )
    let registration = PreferenceObservationRegistrationSnapshot(
      identity: identity,
      key: registrationKey,
      box: TypedPreferenceObservationBox<K>(
        value: value,
        action: action
      ), observesLayout: observesLayout
    )
    registrations[registrationKey] = registration
    owner?.recordPreferenceObservationRegistration(registration)
    return registrationKey
  }

  package func applyChanges(
    since previous: [PreferenceObservationRegistrationSnapshot],
    committedTree: ResolvedNode? = nil
  ) -> Bool {
    let previousByID = Dictionary(
      uniqueKeysWithValues: previous.map { ($0.key, $0) }
    )

    // Read the values materialized at each modifier position in this
    // accepted frame. A worker snapshot can remove the reader boundary,
    // and a consuming host can replace its entire provisional child.
    var observed: [PreferenceObservationKey: PreferenceValues] = [:]
    if let committedTree, registrations.values.contains(where: { $0.observesLayout }) {
      var pending = [committedTree]
      while let node = pending.popLast() {
        for case .observe(let key, let values) in node.preferenceOperations {
          observed[key] = values
        }
        pending.append(contentsOf: node.children)
      }
    }
    var appliedChange = false
    for var registration in sortedRegistrations() {
      if let values = observed[registration.key] {
        registration.box = registration.box.reading(values)
        registrations[registration.key] = registration
      }
      if registration.box.changed(from: previousByID[registration.key]?.box) {
        registration.box.apply()
        appliedChange = true
      }
    }
    return appliedChange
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

    for (registrationKey, _) in registrations.filter({
      identityMatchesAnySubtreeRoot($0.value.identity, roots: roots)
    }) {
      registrations.removeValue(forKey: registrationKey)
    }
  }

  package func snapshot() -> [PreferenceObservationRegistrationSnapshot] {
    sortedRegistrations()
  }

  package func restore(
    _ snapshot: [PreferenceObservationRegistrationSnapshot]
  ) {
    guard !snapshot.isEmpty else {
      return
    }

    for registration in snapshot {
      registrations[registration.key] = registration
    }
  }

  private func sortedRegistrations() -> [PreferenceObservationRegistrationSnapshot] {
    registrations.values.sorted { lhs, rhs in
      let left = lhs.key.ownerNodeID?.rawValue
      let right = rhs.key.ownerNodeID?.rawValue
      if left != right { return left.map { l in right.map { l < $0 } ?? false } ?? true }
      if lhs.key.suffix.ordinal != rhs.key.suffix.ordinal {
        return lhs.key.suffix.ordinal < rhs.key.suffix.ordinal
      }
      return lhs.handlerID < rhs.handlerID
    }
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension PreferenceObservationRegistry: Sendable {}

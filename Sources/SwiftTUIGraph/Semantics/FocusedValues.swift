/// Declares a typed focused value exported by the currently focused subtree.
public protocol FocusedValueKey {
  associatedtype Value
}

/// A focused value that reports its own equality on the main actor.
///
/// Focus synchronization compares the focused values of a rendered tree with the
/// values before it. When only the values changed, it schedules their readers for
/// the next frame; it does not render this frame again. Some focused-value types
/// (notably `Binding`, the payload of `@FocusedBinding`) are neither `Hashable`
/// nor cheaply comparable off the main actor, so they cannot participate in the
/// nonisolated `FocusedValues.==`. Conforming such a type here lets it define a
/// main-actor comparison (e.g. a `Binding` compared by its current value). A
/// value that compared unequal in every frame would schedule its readers again
/// in every frame.
package protocol MainActorFocusedValueEquatable {
  func isFocusedValueEqual(to other: Any) -> Bool
}

private protocol FocusedValueBox {
  var valueTypeDescription: String { get }
  var publisher: Identity? { get }
  func attributed(to identity: Identity) -> any FocusedValueBox

  func value<Value>(as type: Value.Type) -> Value?
  func isEqual(
    to other: any FocusedValueBox
  ) -> Bool
  func isMainActorEqual(
    to other: any FocusedValueBox
  ) -> Bool
}

private struct TypedFocusedValueBox<Value>: FocusedValueBox {
  let base: Value
  var publisher: Identity? = nil

  func attributed(to identity: Identity) -> any FocusedValueBox {
    var copy = self
    copy.publisher = identity
    return copy
  }

  var valueTypeDescription: String {
    String(reflecting: Value.self)
  }

  func value<T>(as type: T.Type) -> T? {
    base as? T
  }

  func isEqual(
    to other: any FocusedValueBox
  ) -> Bool {
    guard let otherValue: Value = other.value(as: Value.self) else {
      return false
    }

    if let lhs = base as? AnyHashable,
      let rhs = otherValue as? AnyHashable
    {
      return lhs == rhs
    }

    // Conservative fallback for non-Hashable focused values: we cannot prove the
    // two values are equal, so we must assume they changed and report inequality.
    // Returning true here would swallow real updates (a changed value would be
    // seen as unchanged), so we return false to force an update instead.
    return false
  }

  func isMainActorEqual(
    to other: any FocusedValueBox
  ) -> Bool {
    guard let otherValue: Value = other.value(as: Value.self) else {
      return false
    }

    // Stable publishers can re-create closure bindings every frame. Their
    // provenance and source tokens distinguish equal-valued different owners.
    if let comparable = base as? any MainActorFocusedValueEquatable {
      return comparable.isFocusedValueEqual(to: otherValue)
    }

    // A freshly captured command action has no meaningful equality. Its
    // presence and publisher determine reader invalidation. Focus sync still
    // replaces the live value every frame so dispatch uses the latest action.
    if Value.self == (() -> Void).self
      || Value.self == (@MainActor () -> Void).self
      || Value.self == (@MainActor @Sendable () -> Void).self
      || Value.self == (@Sendable () -> Void).self
    {
      return true
    }

    // Otherwise fall back to the nonisolated structural comparison.
    return isEqual(to: other)
  }
}

/// A typed container of values exported by the currently focused subtree.
public struct FocusedValues: Equatable {
  // A key can also conform to EnvironmentKey. Namespace its token so the
  // environment reverse index can serve both kinds of read independently.
  private enum Dependency<Key: FocusedValueKey> {}
  private enum SnapshotDependency {}

  // Open the actual metatype. Two subclass keys passed as the same base
  // metatype must remain distinct and match lookup by their concrete type.
  private static func dependencyID(for key: any FocusedValueKey.Type) -> ObjectIdentifier {
    func token<K: FocusedValueKey>(_: K.Type) -> ObjectIdentifier {
      ObjectIdentifier(Dependency<K>.self)
    }
    return token(key)
  }

  // Only a synchronous, authored key-path read records dependencies. The
  // nonisolated subscript re-enters the evaluating node like EnvironmentValues.
  private static let activeReadSlot = ThreadScopedValue<(reader: ViewNode, recorded: Bool)>()

  package func read<Value>(_ path: KeyPath<Self, Value?>, for reader: ViewNode) -> Value? {
    Self.activeReadSlot.withValue((reader, false)) {
      let value = self[keyPath: path]
      // A projection can return the entire collection, or derive a result
      // without going through a typed key. Keep those reads conservative.
      if Value.self == Self.self || Self.activeReadSlot.current?.recorded != true {
        reader.recordEnvironmentRead(ObjectIdentifier(SnapshotDependency.self))
      }
      return value
    }
  }

  private static func recordRead(_ identifier: ObjectIdentifier) {
    ViewNodeContext.withEvaluatingNode { node in
      guard let active = Self.activeReadSlot.current, active.reader === node else { return }
      Self.activeReadSlot.setCurrent((reader: active.reader, recorded: true))
      node.recordEnvironmentRead(identifier)
    }
  }

  private var storage: [ObjectIdentifier: any FocusedValueBox]

  /// Creates an empty focused-value container.
  public init() {
    storage = [:]
  }

  public subscript<K: FocusedValueKey>(key: K.Type) -> K.Value? {
    get {
      let identifier = Self.dependencyID(for: key)
      // An absent value still has a reader when the first publisher arrives.
      Self.recordRead(identifier)
      guard let boxed = storage[identifier] else {
        return nil
      }
      guard let typed: K.Value = boxed.value(as: K.Value.self) else {
        preconditionFailure(
          "Focused value type mismatch for \(String(reflecting: key)). Expected \(K.Value.self), found \(boxed.valueTypeDescription)."
        )
      }
      return typed
    }
    set {
      let identifier = Self.dependencyID(for: key)
      if let newValue {
        storage[identifier] = TypedFocusedValueBox(base: newValue)
      } else {
        storage.removeValue(forKey: identifier)
      }
    }
  }

  package func attributed(to identity: Identity) -> Self {
    var copy = self
    copy.storage = storage.mapValues { $0.attributed(to: identity) }
    return copy
  }

  package var isEmpty: Bool {
    storage.isEmpty
  }

  package func merging(
    _ other: Self
  ) -> Self {
    var merged = self
    merged.storage.merge(other.storage) { _, new in new }
    return merged
  }

  package mutating func merge(
    _ other: Self
  ) {
    self = merging(other)
  }

  public static func == (
    lhs: Self,
    rhs: Self
  ) -> Bool {
    Self.recordRead(ObjectIdentifier(SnapshotDependency.self))
    guard lhs.storage.keys == rhs.storage.keys else {
      return false
    }

    for identifier in lhs.storage.keys {
      guard let lhsValue = lhs.storage[identifier],
        let rhsValue = rhs.storage[identifier],
        lhsValue.isEqual(to: rhsValue)
      else {
        return false
      }
    }

    return true
  }

  /// The same publisher and payload rules apply to eager focus changes and
  /// in-place updates. Include removed keys and whole-collection readers.
  package func changedDependencies(from previous: Self) -> Set<ObjectIdentifier> {
    var changed: Set<ObjectIdentifier> = []
    for (key, value) in storage {
      if let old = previous.storage[key], value.publisher == old.publisher,
        value.isMainActorEqual(to: old)
      {
        continue
      }
      changed.insert(key)
    }
    for key in previous.storage.keys where storage[key] == nil {
      changed.insert(key)
    }
    if !changed.isEmpty {
      changed.insert(ObjectIdentifier(SnapshotDependency.self))
    }
    return changed
  }

  /// Main-actor semantic equality used by the focus-sync convergence loop.
  ///
  /// Unlike ``==``, this compares self-comparing values (`Binding`, via
  /// ``MainActorFocusedValueEquatable``) by their current value rather than
  /// reporting them as always-changed. A focused field that publishes a stable
  /// `Binding` therefore converges the loop in one extra pass instead of
  /// rerendering until the budget trips.
  package func focusSyncEquals(_ other: FocusedValues) -> Bool {
    changedDependencies(from: other).isEmpty
  }
}

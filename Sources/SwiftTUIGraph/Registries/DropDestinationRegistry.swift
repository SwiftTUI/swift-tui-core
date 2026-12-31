/// Location and modifiers supplied by a file drop. A terminal path paste
/// typically carries neither a point nor pointer data.
public struct DropContext: Equatable, Sendable {
  public var location: Point?
  public var pointer: PointerLocation?
  public var modifiers: EventModifiers

  public init(
    location: Point? = nil,
    pointer: PointerLocation? = nil,
    modifiers: EventModifiers = []
  ) {
    self.location = location
    self.pointer = pointer
    self.modifiers = modifiers
  }
}

package typealias DropDestinationHandler =
  ([DroppedPath], DropContext) -> Bool

package struct DropDestinationRegistrySnapshot {
  package var handlersByScope: [Identity: DropDestinationHandler]
  package var ownersByScope: [Identity: RuntimeRegistrationOwnerKey]

  package init(
    handlersByScope: [Identity: DropDestinationHandler] = [:],
    ownersByScope: [Identity: RuntimeRegistrationOwnerKey] = [:]
  ) {
    self.handlersByScope = handlersByScope
    self.ownersByScope = ownersByScope
  }

  package var isEmpty: Bool {
    handlersByScope.isEmpty
  }
}

/// Owns the live handler at each registered view identity. Placement supplies
/// the matching destination routes independently of keyboard focus regions.
package final class DropDestinationRegistry: Equatable {
  package let registryIdentityToken = RuntimeRegistryIdentityToken.issue()
  private var store = IdentityKeyedRegistryStorage<DropDestinationHandler>()

  package init() {}

  nonisolated package static func == (
    lhs: DropDestinationRegistry,
    rhs: DropDestinationRegistry
  ) -> Bool {
    lhs === rhs
  }

  /// A second registration on the same resolved node replaces the first.
  package func register(
    at scope: Identity,
    handler: @escaping DropDestinationHandler
  ) {
    let owner = RuntimeRegistrationOwnerKey.current(identity: scope)
    store.set(handler, for: scope, owner: owner)
    ViewNodeContext.current?.recordDropDestinationRegistration(
      DropDestinationRegistrySnapshot(
        handlersByScope: [scope: handler],
        ownersByScope: [scope: owner]
      )
    )
  }

  package func register(
    at scope: Identity,
    handler: @escaping ([DroppedPath]) -> Bool
  ) {
    register(at: scope) { paths, _ in
      handler(paths)
    }
  }

  /// Returns the registered handler at `scope`, if any.
  package func handler(at scope: Identity) -> DropDestinationHandler? {
    store[scope]
  }

  package func hasHandler(at scope: Identity) -> Bool {
    store[scope] != nil
  }

  /// The outermost destination is first in each path. Visit it last and
  /// skip shared ancestors already attempted along the focused path.
  @discardableResult
  package func dispatch(
    paths: [DroppedPath],
    context: DropContext = .init(),
    along scopePath: [Identity],
    fallback: [Identity] = []
  ) -> Bool {
    guard !paths.isEmpty else { return false }
    var visited: Set<Identity> = []
    for path in [scopePath, fallback] {
      for identity in path.reversed() where visited.insert(identity).inserted {
        if store[identity]?(paths, context) == true { return true }
      }
    }
    return false
  }

  /// Clears every registration.
  package func reset() {
    store.reset()
  }

  package func snapshot() -> DropDestinationRegistrySnapshot {
    DropDestinationRegistrySnapshot(
      handlersByScope: store.values,
      ownersByScope: store.ownersByIdentity
    )
  }

  package func restore(_ snapshot: DropDestinationRegistrySnapshot) {
    store.restore(snapshot.handlersByScope, ownersByIdentity: snapshot.ownersByScope)
  }

  /// Removes every registration whose identity sits under any of
  /// `roots`. Called by `RuntimeRegistrationSet.removeSubtrees` during
  /// partial re-resolves so stale handlers don't linger.
  package func removeSubtrees(rootedAt roots: [Identity]) {
    store.removeSubtrees(rootedAt: roots)
  }

  /// The node axis of teardown — see
  /// ``RuntimeRegistry/removeUnjustifiedRegistrations(_:)``.
  package func removeUnjustifiedRegistrations(
    _ record: (ViewNodeID) -> NodeHandlers?
  ) {
    store.removeUnjustified { identity, owner in
      // An entry restored without an owner carries no node claim to check.
      guard let viewNodeID = owner.viewNodeID else {
        return true
      }
      return record(viewNodeID)?.dropDestination.handlersByScope[identity] != nil
    }
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension DropDestinationRegistry: Sendable {}

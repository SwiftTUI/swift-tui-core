package final class TaskRegistration: Sendable {
  package typealias MainActorOperation = @MainActor @Sendable () async -> Void

  private enum Operation: Sendable {
    case mainActor(MainActorOperation)
    case session(
      onSession: @Sendable () async -> Void,
      onMainActor: MainActorOperation
    )
  }

  package let descriptor: TaskDescriptor
  private let operationClosure: Operation

  package init(
    descriptor: TaskDescriptor,
    operation: @escaping MainActorOperation
  ) {
    self.descriptor = descriptor
    operationClosure = .mainActor {
      // Re-check cancellation on the main actor's turn so a task cancelled
      // before its first turn never enters user code.
      guard !Task.isCancelled else { return }
      await operation()
    }
  }

  private init(
    descriptor: TaskDescriptor,
    _operation: Operation
  ) {
    self.descriptor = descriptor
    operationClosure = _operation
  }

  /// Creates a task registration that runs on the owning session's isolation
  /// when the session has a non-`MainActor` actor, and on `MainActor`
  /// otherwise (including direct synchronous `@MainActor` test harnesses with
  /// no `withTaskScope`).
  package static func session(
    descriptor: TaskDescriptor,
    operation: @escaping @Sendable () async -> Void,
    mainActorFallback: MainActorOperation? = nil
  ) -> TaskRegistration {
    TaskRegistration(
      descriptor: descriptor,
      _operation: .session(
        onSession: {
          guard !Task.isCancelled else { return }
          await operation()
        },
        onMainActor: {
          guard !Task.isCancelled else { return }
          if let mainActorFallback {
            await mainActorFallback()
          } else {
            await operation()
          }
        }
      )
    )
  }

  package func run(on isolation: isolated (any Actor)? = #isolation) async {
    switch operationClosure {
    case .mainActor(let operation):
      await operation()
    case .session(let onSession, let onMainActor):
      if isolation == nil || isolation === MainActor.shared {
        await onMainActor()
      } else {
        await onSession()
      }
    }
  }
}

package final class TaskRegistry: Equatable {
  package let registryIdentityToken = RuntimeRegistryIdentityToken.issue()
  private var store = IdentityKeyedRegistryStorage<[TaskRegistration]>()

  package init() {}

  nonisolated package static func == (
    lhs: TaskRegistry,
    rhs: TaskRegistry
  ) -> Bool {
    lhs === rhs
  }

  package func register(
    identity: Identity,
    registration: TaskRegistration
  ) {
    var identityRegistrations = store[identity] ?? []
    if let index = identityRegistrations.firstIndex(where: {
      $0.descriptor.id == registration.descriptor.id
    }) {
      identityRegistrations[index] = registration
    } else {
      identityRegistrations.append(registration)
    }
    store.set(identityRegistrations, for: identity, owner: .current(identity: identity))
    ViewNodeContext.current?.recordTaskRegistration(
      identity: identity,
      registration: registration
    )
  }

  package func registration(
    for identity: Identity,
    descriptor: TaskDescriptor
  ) -> TaskRegistration? {
    store[identity]?.first {
      $0.descriptor.id == descriptor.id && $0.descriptor.priority == descriptor.priority
    }
  }

  package func registration(
    for identity: Identity
  ) -> TaskRegistration? {
    store[identity]?.first
  }

  package func reset() {
    store.reset()
  }

  package func removeSubtrees(
    rootedAt roots: [Identity]
  ) {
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
      return record(viewNodeID)?.task.registrations[identity] != nil
    }
  }

  package func snapshot() -> [Identity: [TaskRegistration]] {
    store.values
  }

  /// A flattened element can receive task registrations from multiple nodes.
  /// Publication restores one node at a time in arbitrary order. Replacing the
  /// entire identity here used to erase another node's tasks and skip their
  /// committed starts. Merge distinct descriptors and replace each site's
  /// own prior registration. A conditional now gives an enclosing task and
  /// the active branch separate owners before reaching this point.
  package func restore(
    _ snapshot: [Identity: [TaskRegistration]],
    ownersByIdentity: [Identity: RuntimeRegistrationOwnerKey] = [:]
  ) {
    guard !snapshot.isEmpty else {
      return
    }
    for (identity, restored) in snapshot {
      var merged = store[identity] ?? []
      for registration in restored {
        if let index = merged.firstIndex(where: {
          $0.descriptor.id == registration.descriptor.id
        }) {
          merged[index] = registration
        } else {
          merged.append(registration)
        }
      }
      store.set(
        merged,
        for: identity,
        owner: ownersByIdentity[identity] ?? .init(identity: identity)
      )
    }
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension TaskRegistry: Sendable {}

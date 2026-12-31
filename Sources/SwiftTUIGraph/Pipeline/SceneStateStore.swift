/// Store for the state value that one scene's run loop carries.
///
/// A change to the value requests an invalidation. The view graph holds the
/// `@State` values of the views; they are not in this store.
public final class SceneStateStore<State: Equatable & Sendable> {
  private var storage: State
  public weak var invalidator: (any Invalidating)?
  public let invalidationIdentities: Set<Identity>
  private var attachments: [ObjectIdentifier: AnyObject] = [:]

  public init(
    initialState: State,
    invalidationIdentities: Set<Identity> = [
      Identity(components: [] as [IdentityComponent])
    ]
  ) {
    storage = initialState
    self.invalidationIdentities = invalidationIdentities
  }

  public var state: State {
    storage
  }

  /// The `T` that lives as long as this store, created by `make` on first
  /// use. For non-`Sendable` scene state that outlives one run loop (the
  /// scene's `@SceneStorage` values).
  package func attachment<T: AnyObject>(_ type: T.Type, make: () -> T) -> T {
    let key = ObjectIdentifier(type)
    if let existing = attachments[key] as? T { return existing }
    let created = make()
    attachments[key] = created
    return created
  }

  @discardableResult
  public func replace(with newState: State) -> Bool {
    guard newState != storage else {
      return false
    }
    storage = newState
    requestInvalidation()
    return true
  }

  @discardableResult
  public func mutate(_ update: (inout State) -> Void) -> Bool {
    var candidate = storage
    update(&candidate)
    guard candidate != storage else {
      return false
    }
    storage = candidate
    requestInvalidation()
    return true
  }

  private func requestInvalidation() {
    let transaction = AnimationContextStorage.current
    if transaction.request != .inherit || transaction.batchID != nil
      || transaction.tracksVelocity,
      let animationAware = invalidator as? any AnimationAwareInvalidating
    {
      // A runtime container names no graph: the scope's completions go to
      // the sink in reach when the scope ends.
      AnimationContextStorage.noteSubmittedWrite(to: nil)
      animationAware.requestInvalidation(
        of: invalidationIdentities,
        animation: transaction.request,
        batchID: transaction.batchID,
        isContinuous: transaction.isContinuous,
        customValues: transaction.customValues,
        tracksVelocity: transaction.tracksVelocity
      )
    } else {
      invalidator?.requestInvalidation(of: invalidationIdentities)
    }
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension SceneStateStore: Sendable {}

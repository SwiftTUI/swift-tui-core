import SwiftTUICore

/// Live focused-values lookup for imperative callbacks, keyed by graph scope
/// (the ``LiveViewGraphRegistry`` pattern).
///
/// An ``ImperativeStateOwnerScopeSnapshot`` captures registration-time
/// focused values, but the callback fires later — after focus moved or the
/// focused subtree republished. The portal force-queue narrowing removed the
/// every-invalidation-frame root re-resolve that used to refresh such
/// registrations as a side effect, so a frozen snapshot would let
/// `@FocusedValue`/`@FocusedBinding` reads inside key commands and other
/// imperative handlers observe stale (or empty) values. The run loop
/// registers a provider for its graph scope; snapshot re-materialization
/// substitutes the live set when one is available.
package enum LiveFocusedValuesRegistry {
  /// One run loop's published focused values. The owner reference is weak so
  /// a torn-down run loop's entry is dropped at the next publish.
  private final class Entry {
    weak var owner: AnyObject?
    var values: FocusedValues

    init(owner: AnyObject, values: FocusedValues) {
      self.owner = owner
      self.values = values
    }
  }

  /// Per-graph-registry storage: focused values stay with the registry bound
  /// to the thread or graph that publishes and reads them.
  private final class Store {
    var entries: [StateGraphScopeID: Entry] = [:]
  }

  private static let overrideSlot = ThreadScopedValue<FocusedValues>()

  package static var overrideFocusedValues: FocusedValues? {
    overrideSlot.current
  }

  private static func store(in registry: LiveViewGraphRegistry) -> Store {
    registry.attachment(Store.self) { Store() }
  }

  /// Publishes `owner`'s current focused values as the live set for `scope`.
  /// The run loop calls this whenever its focused values change.
  package static func publish(
    _ values: FocusedValues,
    for scope: StateGraphScopeID,
    owner: AnyObject,
    in registry: LiveViewGraphRegistry
  ) {
    let store = store(in: registry)
    store.entries = store.entries.filter { $0.value.owner != nil }
    if let entry = store.entries[scope], entry.owner === owner {
      entry.values = values
    } else {
      store.entries[scope] = Entry(owner: owner, values: values)
    }
  }

  /// The set `graph`'s run loop last published, or `nil` when none did.
  package static func publishedFocusedValues(for graph: ViewGraph) -> FocusedValues? {
    guard let entry = store(in: graph.liveGraphs).entries[graph.stateGraphScopeID],
      entry.owner != nil
    else {
      return nil
    }
    return entry.values
  }

  /// The live focused values for `scope`, or `nil` when no run loop published
  /// any (snapshot values remain the best available). An active
  /// ``withFocusedValuesOverride(_:_:)`` scope wins over the published set.
  package static func currentFocusedValues(
    for scope: StateGraphScopeID,
    in registry: LiveViewGraphRegistry? = LiveViewGraphRegistry.current
  ) -> FocusedValues? {
    if let overrideFocusedValues = overrideSlot.current {
      return overrideFocusedValues
    }
    guard let registry,
      let entry = store(in: registry).entries[scope], entry.owner != nil
    else {
      return nil
    }
    return entry.values
  }

  /// Runs `body` with `values` substituted as the live focused values for
  /// every scope, so `@FocusedValue`/`@FocusedBinding` reads inside the
  /// dispatched callbacks observe a caller-chosen moment instead of the
  /// provider's current set. A pointer release activation dispatches under
  /// the focused values captured when its press began: the press itself
  /// moves focus (click-to-focus) before the release fires the action, so
  /// the live set at fire time can describe a re-seated focus state the
  /// user never acted on. `nil` runs `body` without substitution; the
  /// override is scoped to the synchronous call.
  package static func withFocusedValuesOverride<Result>(
    _ values: FocusedValues?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    guard let values else {
      return try body()
    }
    return try overrideSlot.withValue(values, body)
  }
}

extension ViewGraph {
  /// Publishes `values` as this graph's live focused values, standing in for a
  /// run loop. For tests that resolve a graph without one.
  package func publishFocusedValuesForTesting(_ values: FocusedValues) {
    LiveFocusedValuesRegistry.publish(values, for: stateGraphScopeID, owner: self, in: liveGraphs)
  }
}

/// Maps a ``StateGraphScopeID`` back to its live ``ViewGraph`` within one
/// isolation domain.
///
/// `@State` reads and writes that happen *outside* a resolve pass — an
/// autonomous `.task`, a gesture callback, any imperative action — carry only a
/// sendable identity snapshot (`ownerNodeID` + `stateGraphScope`); they
/// deliberately drop the `ViewNode` reference so they cannot pin a retired
/// graph. To reach the graph-backed state slot they must recover the live owner
/// node, which means recovering the live graph for the captured scope. During a
/// resolve pass `ViewNodeContext.current?.ownerGraph` supplies it; a registry
/// supplies it everywhere else.
///
/// A registry is a confined, non-`Sendable` object: it belongs to the isolation
/// domain (session) whose graphs it holds, and is reached through that
/// domain, never through a process-wide table. A scope is a plain `Sendable`
/// value, so it cannot carry the graph itself across isolation domains.
///
/// - Each graph registers with exactly one registry when it is created
///   (``ViewGraph/init(liveGraphs:)``). Graphs created on the main actor with
///   ``ViewGraph/init()`` join ``mainActor``, the main actor's registry.
/// - Entries are **weak**: a retired graph resolves to `nil`, and the
///   imperative read falls back to the per-box seed. No `deinit` cleanup is
///   required.
/// - A scope recovers only the graph that issued it, never a *different* live
///   graph, so mutations cannot leak across sessions: scope raw values are
///   process-unique and the entry is checked against the graph's own scope.
package final class LiveViewGraphRegistry {
  private struct Entry {
    weak var graph: ViewGraph?
  }

  private var entries: [UInt64: Entry] = [:]
  /// Registrations since the last sweep of retired entries.
  private var registrationsSinceSweep = 0

  /// Domain-confined objects that other layers attach to this registry's
  /// isolation domain, keyed by type; see ``attachment(_:make:)``.
  private var attachments: [ObjectIdentifier: AnyObject] = [:]

  /// Non-`Sendable` values (authored content, actions, coordinators) that
  /// `Sendable` carriers name by handle, shared by every graph of this
  /// isolation domain.
  package let confinedValues = ConfinedValueTable()

  package init() {}

  /// The `T` attached to this registry's isolation domain, created by `make`
  /// on first use. For confined caches (key-path intern tables) whose entries
  /// must agree across every graph of one domain.
  package func attachment<T: AnyObject>(_ type: T.Type, make: () -> T) -> T {
    let key = ObjectIdentifier(type)
    // Keyed by `T`'s own metatype, so a stored object is always a `T`.
    if let existing = attachments[key] as? T {
      return existing
    }
    let created = make()
    attachments[key] = created
    return created
  }

  /// Registers `graph` under its scope.
  package func register(_ graph: ViewGraph) {
    entries[graph.stateGraphScopeID.rawValue] = Entry(graph: graph)
    registrationsSinceSweep += 1
    if registrationsSinceSweep >= 64 {
      registrationsSinceSweep = 0
      entries = entries.filter { $0.value.graph != nil }
    }
  }

  /// The live graph for `scope`, or `nil` if it has been retired (or the scope
  /// was not issued by a graph in this registry).
  package func graph(for scope: StateGraphScopeID) -> ViewGraph? {
    guard let graph = entries[scope.rawValue]?.graph,
      graph.stateGraphScopeID == scope
    else {
      return nil
    }
    return graph
  }

  /// Resolves an exact callback-facing state owner without consulting authored
  /// identities.
  package func node(for handle: StateOwnerHandle) -> ViewNode? {
    graph(for: handle.graphScope)?.nodeForViewNodeID(handle.ownerNodeID)
  }
}

@available(*, unavailable)
extension LiveViewGraphRegistry: Sendable {}

// MARK: - Bound registry

// Lookups outside a resolve pass never use a process-wide table or a thread
// default. During a resolve pass the resolving graph's own registry serves.
// Elsewhere a synchronous scope binds one with ``withBound(_:_:)``, and
// authored state carries a ``LiveGraphRoute`` to the registry that bound it. Sessions on
// other actors own their registry and pass it to ``ViewGraph/init(liveGraphs:)``.
extension LiveViewGraphRegistry {
  private static let boundSlot = ThreadScopedReference<LiveViewGraphRegistry>()

  @TaskLocal private static var sessionRegistry: ExecutorConfined<LiveViewGraphRegistry>?

  /// The registry for graphs created on the main actor.
  @MainActor package static let mainActor: LiveViewGraphRegistry = {
    let registry = LiveViewGraphRegistry()
    registry.adopt(owner: MainActor.shared)
    return registry
  }()

  /// The owning actor of the current task tree's session, if bound.
  package static var currentSessionOwner: (any Actor)? {
    sessionRegistry?.ownerActor
  }

  /// The registry serving lookups here: the resolving graph's during a
  /// resolve pass, else a synchronous thread binding (`withBound`), else the
  /// owning session's `@TaskLocal` registry (which survives `await`s, child
  /// tasks, and OS thread hops).
  package static var current: LiveViewGraphRegistry? {
    ViewNodeContext.current?.ownerGraph?.liveGraphs
      ?? boundSlot.current
      ?? sessionRegistry?.get()
  }

  /// Binds `registry` to the current task tree on `owner` so child tasks
  /// (including `.task` bodies) and post-`await` callbacks recover it even
  /// when the executor moves across OS threads.
  package static func withSession<Result>(
    _ registry: LiveViewGraphRegistry,
    owner: (any Actor)?,
    _ body: () async throws -> Result
  ) async rethrows -> Result {
    guard let owner else {
      return try await body()
    }
    registry.adopt(owner: owner)
    return try await $sessionRegistry.withValue(
      ExecutorConfined(registry, owner: owner),
      operation: body
    )
  }

  /// Binds an already-wrapped ``ExecutorConfined`` session registry to the
  /// current task tree (used by `TaskRunner`'s unstructured fallback for
  /// manually driven sessions outside `RunLoop.run()`).
  package static func withSession<Result>(
    _ confined: ExecutorConfined<LiveViewGraphRegistry>,
    _ body: () async throws -> Result
  ) async rethrows -> Result {
    try await $sessionRegistry.withValue(confined, operation: body)
  }

  /// Clears any inherited session registry while running off-actor
  /// (`@concurrent`) work so background helpers never read or assert against
  /// the owning actor's `ExecutorConfined`.
  package static func withoutSession<Result>(
    _ body: () async throws -> Result
  ) async rethrows -> Result {
    guard sessionRegistry != nil else {
      return try await body()
    }
    return try await $sessionRegistry.withValue(nil, operation: body)
  }

  /// Synchronous variant of ``withoutSession(_:)`` for non-async worker
  /// entry points.
  package static func withoutSession<Result>(
    _ body: () throws -> Result
  ) rethrows -> Result {
    guard sessionRegistry != nil else {
      return try body()
    }
    return try $sessionRegistry.withValue(nil, operation: body)
  }

  /// Binds `registry` for lookups outside a resolve pass for the duration of
  /// `body` on this thread.
  package static func withBound<Result>(
    _ registry: LiveViewGraphRegistry?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try boundSlot.withValue(registry, body)
  }

  /// The live graph for `scope` in the ``current`` registry; see
  /// ``graph(for:)``.
  package static func graph(for scope: StateGraphScopeID) -> ViewGraph? {
    current?.graph(for: scope)
  }

  /// The live owner node for `handle` in the ``current`` registry; see
  /// ``node(for:)``.
  package static func node(for handle: StateOwnerHandle) -> ViewNode? {
    current?.node(for: handle)
  }
}

// MARK: - Carried route

/// A weak route to the registry of the graph that minted a piece of authored
/// state, carried by the state's own storage so an imperative access (a
/// `.task` body, a gesture callback) reaches its graph without a
/// thread-ambient lookup.
///
/// The route is non-`Sendable` like the registry it names: it stays in the
/// isolation domain of the state that holds it. When the route never saw a
/// registry (graphless construction) or the registry is gone, lookups fall
/// back to ``LiveViewGraphRegistry/current``.
package struct LiveGraphRoute {
  /// The routed registry, or `nil` once it is gone (or never bound).
  package private(set) weak var registry: LiveViewGraphRegistry?

  /// A route to `registry`; by default the one serving lookups here.
  package init(_ registry: LiveViewGraphRegistry? = LiveViewGraphRegistry.current) {
    self.registry = registry
  }

  /// Whether the route still names a live registry.
  package var isBound: Bool {
    registry != nil
  }

  /// The routed registry, else the one serving lookups here.
  package var resolved: LiveViewGraphRegistry? {
    registry ?? LiveViewGraphRegistry.current
  }

  package func graph(for scope: StateGraphScopeID) -> ViewGraph? {
    resolved?.graph(for: scope)
  }

  package func node(for handle: StateOwnerHandle) -> ViewNode? {
    resolved?.node(for: handle)
  }
}

@available(*, unavailable)
extension LiveGraphRoute: Sendable {}

/// Routes to the registries of every graph a shared storage box has been
/// bound in, keyed by graph scope.
package struct LiveGraphRouteTable {
  private var routes: [StateGraphScopeID: LiveGraphRoute] = [:]

  package init() {}

  /// Records the registry serving lookups here for `scope`, when it holds
  /// that scope's graph.
  package mutating func noteCurrent(for scope: StateGraphScopeID) {
    note(LiveViewGraphRegistry.current, for: scope)
  }

  /// Records `registry` for `scope`, when it holds that scope's graph.
  package mutating func note(_ registry: LiveViewGraphRegistry?, for scope: StateGraphScopeID) {
    guard routes[scope]?.isBound != true,
      let registry,
      registry.graph(for: scope) != nil
    else {
      return
    }
    if routes.count >= 8 {
      routes = routes.filter { $0.value.isBound }
    }
    routes[scope] = LiveGraphRoute(registry)
  }

  /// The route for `scope`; an unrecorded scope routes through
  /// ``LiveViewGraphRegistry/current``.
  package func route(for scope: StateGraphScopeID) -> LiveGraphRoute {
    routes[scope] ?? LiveGraphRoute(nil)
  }

  package func node(for handle: StateOwnerHandle) -> ViewNode? {
    route(for: handle.graphScope).node(for: handle)
  }

  package func graph(for scope: StateGraphScopeID) -> ViewGraph? {
    route(for: scope).graph(for: scope)
  }
}

@available(*, unavailable)
extension LiveGraphRouteTable: Sendable {}

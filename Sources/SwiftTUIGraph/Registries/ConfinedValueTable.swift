import Synchronization

/// Handles whose values died, waiting for their table to drop them.
///
/// A handle can die on any isolation (the last copy of a `Sendable` value
/// that carried it), so it records its token here, under a lock; the table
/// drains the queue on its own isolation.
package final class ConfinedValueRetirements: Sendable {
  private let hasPending = Atomic<Bool>(false)
  private let tokens = Mutex<[UInt64]>([])
  /// The registry whose table issued the handles, once a session owns it.
  private let home = Mutex<ExecutorConfined<HomeRegistry>?>(nil)

  package init() {}

  fileprivate func setHome(_ registry: LiveViewGraphRegistry, owner: any Actor) {
    home.withLock { home in
      guard home?.ownerActor !== owner else { return }
      home = ExecutorConfined(HomeRegistry(registry), owner: owner)
    }
  }

  /// The actor of the session that owns the issuing table, once it has one.
  fileprivate var owner: (any Actor)? { home.withLock { $0?.ownerActor } }

  /// The issuing registry, when `isolation` is the actor that owns it.
  fileprivate func homeRegistry(
    on isolation: isolated (any Actor)?
  ) -> LiveViewGraphRegistry? {
    guard let isolation, let home = home.withLock({ $0 }), home.ownerActor === isolation else {
      return nil
    }
    return home.get().registry
  }

  fileprivate func retire(_ token: UInt64) {
    tokens.withLock { pending in
      pending.append(token)
      hasPending.store(true, ordering: .releasing)
    }
  }

  @inline(__always)
  fileprivate func drain() -> [UInt64] {
    guard hasPending.load(ordering: .relaxed) else { return [] }
    guard hasPending.exchange(false, ordering: .acquiring) else { return [] }
    return tokens.withLock { pending in
      guard !pending.isEmpty else { return [] }
      defer { pending.removeAll(keepingCapacity: true) }
      return pending
    }
  }
}

/// Weak, so that a handle which outlives its session does not keep it alive.
private final class HomeRegistry {
  weak var registry: LiveViewGraphRegistry?
  init(_ registry: LiveViewGraphRegistry) { self.registry = registry }
}

/// The `Sendable` name of a value held by one ``ConfinedValueTable``.
///
/// A `Sendable` carrier (an environment value, a preference, a presentation
/// item, a resolved tree) holds the handle instead of the non-`Sendable`
/// value it names. Only the isolation that owns the table can turn the handle
/// back into the value. The entry is dropped once the last copy of the handle
/// dies.
package final class ConfinedValueHandle: Sendable {
  package let token: UInt64
  fileprivate let retirements: ConfinedValueRetirements

  fileprivate init(token: UInt64, retirements: ConfinedValueRetirements) {
    self.token = token
    self.retirements = retirements
  }

  deinit {
    retirements.retire(token)
  }
}

/// Non-`Sendable` values keyed by `Sendable` handles, confined to the
/// isolation domain (session) that owns the table.
///
/// Each ``LiveViewGraphRegistry`` owns one (``LiveViewGraphRegistry/confinedValues``),
/// so every graph of a session shares it. Code that runs outside every
/// registry (a graphless resolve, a test building content before it
/// resolves it) uses its thread's own table; see ``current``.
package final class ConfinedValueTable {
  private var values: [UInt64: Any] = [:]
  private var nextToken: UInt64 = 0
  private let retirements = ConfinedValueRetirements()
  private var attachments: [ObjectIdentifier: AnyObject] = [:]

  package init() {}

  /// The `T` attached to this table's isolation domain, created by `make`
  /// on first use. For confined caches whose entries must agree across every
  /// graph of one domain (a style reuse interner).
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

  /// The number of live entries.
  package var count: Int {
    drainRetirements()
    return values.count
  }

  /// Stores `value` and returns the handle that names it.
  package func insert(_ value: Any) -> ConfinedValueHandle {
    drainRetirements()
    nextToken += 1
    values[nextToken] = value
    return ConfinedValueHandle(token: nextToken, retirements: retirements)
  }

  /// Whether `handle` names an entry of this table.
  package func owns(_ handle: ConfinedValueHandle) -> Bool {
    handle.retirements === retirements
  }

  /// The value `handle` names, or `nil` when the handle belongs to another
  /// table.
  package func value(for handle: ConfinedValueHandle) -> Any? {
    guard owns(handle) else {
      return nil
    }
    return values[handle.token]
  }

  fileprivate func setHome(_ registry: LiveViewGraphRegistry, owner: any Actor) {
    retirements.setHome(registry, owner: owner)
  }

  private func drainRetirements() {
    for token in retirements.drain() {
      values[token] = nil
    }
  }
}

@available(*, unavailable)
extension ConfinedValueTable: Sendable {}

extension LiveViewGraphRegistry {
  /// Names the actor that owns this registry's session. Code on that actor
  /// can then use an action that the session handed out also when it runs
  /// outside the session's task tree: a kept `dismiss`, a host callback.
  package func adopt(owner: any Actor) {
    confinedValues.setHome(self, owner: owner)
  }
}

extension ConfinedValueTable {
  private static let threadTables = PerThreadInstance { ConfinedValueTable() }

  /// The table serving this scope: the current registry's during a resolve
  /// pass, bound dispatch, or active session (``LiveViewGraphRegistry/current``),
  /// else this thread's own table.
  package static var current: ConfinedValueTable {
    LiveViewGraphRegistry.current?.confinedValues ?? threadTables.instance
  }

  /// The value `handle` names in the table that issued it, searched among
  /// the tables reachable here: `preferred` (the resolving graph's
  /// registry), the current registry (including the active session's
  /// `@TaskLocal` registry across `await`s and thread hops), and this
  /// thread's table.
  package static func value(
    for handle: ConfinedValueHandle,
    preferring preferred: ConfinedValueTable? = nil
  ) -> Any? {
    if let preferred, preferred.owns(handle) {
      return preferred.value(for: handle)
    }
    if let registry = LiveViewGraphRegistry.current?.confinedValues, registry.owns(handle) {
      return registry.value(for: handle)
    }
    let thread = threadTables.instance
    if thread.owns(handle) {
      return thread.value(for: handle)
    }
    return nil
  }
}

/// A non-`Sendable` value held in a session's ``ConfinedValueTable``, named by
/// a `Sendable` handle so a `Sendable` carrier can hold it.
///
/// The value is stored in ``ConfinedValueTable/current`` when the carrier is
/// made and read back only on the isolation that owns that table.
package struct ConfinedValue<Value>: Sendable {
  private let handle: ConfinedValueHandle

  /// Stores `value` in `table` (by default the table serving this scope).
  package init(_ value: Value, in table: ConfinedValueTable = .current) {
    handle = table.insert(value)
  }

  /// The confined value, or `nil` when this isolation cannot reach the table
  /// that holds it.
  package func value(preferring table: ConfinedValueTable? = nil) -> Value? {
    ConfinedValueTable.value(for: handle, preferring: table) as? Value
  }

  /// Calls `body` with the confined value, with the session's registry bound
  /// if the caller is on the session's actor but outside its task tree.
  /// Returns `nil` where neither reaches the value.
  package func withValue<Result>(
    on isolation: isolated (any Actor)?,
    _ body: (Value) -> Result
  ) -> Result? {
    // Another actor's work can carry the session's task-local registry, whose
    // confinement check would trap here.
    if let isolation, let owner = handle.retirements.owner, owner !== isolation { return nil }
    if let value = value() { return body(value) }
    guard let registry = handle.retirements.homeRegistry(on: isolation) else { return nil }
    return LiveViewGraphRegistry.withBound(registry) { value().map(body) }
  }

  /// The actor of the session that holds the value, once it runs. Work that is
  /// not on it hops there before it reads the value.
  package var owner: (any Actor)? { handle.retirements.owner }

  /// Whether two carriers name the same stored value.
  package func isSameValue(as other: Self) -> Bool {
    handle === other.handle
  }
}

/// A plain, caller-isolated action that a `Sendable` carrier (a presentation
/// item, a preference, an environment value) holds by handle.
///
/// The closure stays in the session's ``ConfinedValueTable``; code on that
/// session recovers it with ``action(preferring:)`` and calls it
/// synchronously.
package struct ConfinedAction<Input>: Sendable {
  private let stored: ConfinedValue<(Input) -> Void>

  /// Stores `action` in `table` (by default the table serving this scope).
  package init(_ action: @escaping (Input) -> Void, in table: ConfinedValueTable = .current) {
    stored = ConfinedValue(action, in: table)
  }

  /// The stored closure, or `nil` when this isolation cannot reach the table
  /// that holds it.
  package func action(preferring table: ConfinedValueTable? = nil) -> ((Input) -> Void)? {
    stored.value(preferring: table)
  }

  /// Runs the action if this isolation can reach it.
  package func callAsFunction(_ input: Input, preferring table: ConfinedValueTable? = nil) {
    action(preferring: table)?(input)
  }

  /// Runs the action if the caller, on `isolation`, can reach it, also from
  /// outside the session's task tree; see ``ConfinedValue/withValue(on:_:)``.
  package func perform(_ input: Input, on isolation: isolated (any Actor)?) {
    _ = stored.withValue(on: isolation) { $0(input) }
  }

  /// The actor of the session that holds the action, once it runs.
  package var owner: (any Actor)? { stored.owner }

  /// Whether two carriers name the same stored action.
  package func isSameAction(as other: Self) -> Bool {
    stored.isSameValue(as: other.stored)
  }
}

extension ConfinedAction where Input == Void {
  /// Stores a no-argument `action`.
  package init(perform action: @escaping () -> Void, in table: ConfinedValueTable = .current) {
    stored = ConfinedValue({ (_: Void) in action() }, in: table)
  }

  /// The stored closure as a no-argument closure; see ``action(preferring:)``.
  package func plainAction(preferring table: ConfinedValueTable? = nil) -> (() -> Void)? {
    guard let action = action(preferring: table) else { return nil }
    return { action(()) }
  }

  /// Runs the action if this isolation can reach it.
  package func callAsFunction(preferring table: ConfinedValueTable? = nil) {
    action(preferring: table)?(())
  }
}

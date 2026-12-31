import Testing

@testable import SwiftTUIGraph

/// Covers the graph-scope globals that used to need the main actor: scope
/// identities come from an atomic counter, a scope is a plain value, and a
/// scope recovers its live graph only through the registry of the isolation
/// domain that owns the graph, never through a process-wide table.
@Suite
struct GraphScopeIsolationTests {
  /// Stands in for one session's isolation domain.
  private actor ScopeIssuer {
    func issue(count: Int) -> [UInt64] {
      (0..<count).map { _ in StateGraphScopeID.issue().rawValue }
    }
  }

  @MainActor
  private static func makeGraphScopes(count: Int) -> [UInt64] {
    let graphs = (0..<count).map { _ in ViewGraph() }
    let scopes = graphs.map(\.stateGraphScopeID)
    for (graph, scope) in zip(graphs, scopes) {
      #expect(LiveViewGraphRegistry.mainActor.graph(for: scope) === graph)
    }
    return scopes.map(\.rawValue)
  }

  @Test("scopes issued concurrently on two actors and the main actor never collide")
  func concurrentScopeIssuanceIsUnique() async {
    let perDomain = 2_000
    let first = ScopeIssuer()
    let second = ScopeIssuer()

    async let firstIDs = first.issue(count: perDomain)
    async let secondIDs = second.issue(count: perDomain)
    async let graphIDs = Self.makeGraphScopes(count: 64)
    let (a, b, g) = await (firstIDs, secondIDs, graphIDs)

    let all = a + b + g
    #expect(all.count == 2 * perDomain + 64)
    #expect(Set(all).count == all.count)
    #expect(Set(a).isDisjoint(with: b))
    #expect(Set(a).isDisjoint(with: g))
    #expect(Set(b).isDisjoint(with: g))
  }

  @MainActor
  @Test("a scope resolves only to the graph that issued it, in its own domain's registry")
  func scopeResolvesOnlyToItsIssuingGraph() {
    let a = ViewGraph()
    let b = ViewGraph()
    let scopeA = StateGraphScopeID(a)
    let scopeB = StateGraphScopeID(b)

    #expect(LiveViewGraphRegistry.mainActor.graph(for: scopeA) === a)
    #expect(LiveViewGraphRegistry.mainActor.graph(for: scopeB) === b)

    // A scope is a value: one rebuilt from the raw value names the same graph,
    // and never a different live one.
    let rebuilt = StateGraphScopeID(rawValue: scopeA.rawValue)
    #expect(rebuilt == scopeA)
    #expect(rebuilt.hashValue == scopeA.hashValue)
    #expect(LiveViewGraphRegistry.mainActor.graph(for: rebuilt) === a)

    // A raw value no graph issued resolves to nothing.
    let unissued = StateGraphScopeID.issue()
    #expect(LiveViewGraphRegistry.mainActor.graph(for: unissued) == nil)

    // Copies carried in a handle keep resolving to the issuing graph.
    let handle = StateOwnerHandle(
      graphScope: scopeA,
      ownerNodeID: ViewNodeID(rawValue: 0)
    )
    #expect(LiveViewGraphRegistry.mainActor.graph(for: handle.graphScope) === a)

    // Another domain's registry does not know main-actor graphs, and the
    // main actor's registry does not know that domain's graphs.
    let otherDomain = LiveViewGraphRegistry()
    let c = ViewGraph(liveGraphs: otherDomain)
    #expect(otherDomain.graph(for: scopeA) == nil)
    #expect(otherDomain.graph(for: c.stateGraphScopeID) === c)
    #expect(LiveViewGraphRegistry.mainActor.graph(for: c.stateGraphScopeID) == nil)
    #expect(c.liveGraphs === otherDomain)
    #expect(a.liveGraphs === LiveViewGraphRegistry.mainActor)

    // Dictionary keys compare by raw value.
    var lookup: [StateGraphScopeID: String] = [scopeA: "a", scopeB: "b"]
    lookup[rebuilt] = "a2"
    #expect(lookup.count == 2)
    #expect(lookup[scopeA] == "a2")
  }

  @Test("a retired graph's scope resolves to nil in its registry")
  func retiredGraphResolvesToNil() {
    let registry = LiveViewGraphRegistry()
    let survivor = ViewGraph(liveGraphs: registry)
    var retired: ViewGraph? = ViewGraph(liveGraphs: registry)
    let retiredScope = retired!.stateGraphScopeID
    #expect(registry.graph(for: retiredScope) === retired)

    retired = nil
    #expect(registry.graph(for: retiredScope) == nil)
    #expect(registry.graph(for: survivor.stateGraphScopeID) === survivor)
  }

  /// Stands in for framework state that embeds an owner handle, such as a
  /// TabView's dormant payload entity key.
  private struct OwnerKeyedValue: Hashable {
    var owner: StateOwnerHandle
    var label: String
  }

  // A scope is a value identity. Framework dormant persistence refuses
  // reference-bearing values, so an archived value that embeds an owner
  // handle (a nested TabView's registry, whose archived entity routes derive
  // from the outer owner) must archive, or that state restarts from its
  // authored value after dormancy.
  @MainActor
  @Test("a graph scope archives as value-only dormant state")
  func scopeArchivesAsDormantValue() throws {
    let graph = ViewGraph()
    let value = OwnerKeyedValue(
      owner: StateOwnerHandle(
        graphScope: graph.stateGraphScopeID,
        ownerNodeID: ViewNodeID(rawValue: 7)
      ),
      label: "outer"
    )

    let scopeSlot = withPersistentDormantStateSlot { AnyStateSlot(graph.stateGraphScopeID) }
    #expect(scopeSlot.archivedSlot() != nil)
    let slot = withPersistentDormantStateSlot { AnyStateSlot([value]) }
    let snapshot = try #require(slot.archivedSlot())
    let restored = AnyStateSlot(restoringDormant: snapshot).value(as: [OwnerKeyedValue].self)
    #expect(restored == [value])
    #expect(LiveViewGraphRegistry.mainActor.graph(for: restored[0].owner.graphScope) === graph)

    // The audit still refuses a genuine graph reference.
    let graphSlot = withPersistentDormantStateSlot { AnyStateSlot(graph) }
    #expect(graphSlot.archivedSlot() == nil)
  }
}

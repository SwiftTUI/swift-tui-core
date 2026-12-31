import Testing

@testable import SwiftTUICore
@testable import SwiftTUIViews

// Two `ViewGraph`s on two actors.
//
// Each actor owns its isolation domain's registry and one graph in it, and
// mutates `@State` in that graph concurrently with the other. A domain's
// registry never resolves the other domain's scope, and a state write made
// outside a resolve pass reaches its own graph through the route the state's
// capture carries, with no thread-ambient lookup. This covers the
// graph and state layers; `TwoSessionIsolationTests` covers whole sessions.

/// One declaration site, so every copy names the same graph slot.
private func makeCounterState() -> State<Int> { State(wrappedValue: 0) }

private struct DomainReport: Sendable {
  var finalCount: Int
  var freshCopyCount: Int
  var resolvesOwnScope: Bool
  var resolvesForeignScope: Bool
}

private actor GraphDomain {
  private let registry = LiveViewGraphRegistry()
  private let graph: ViewGraph
  private let label: String

  init(label: String) {
    self.label = label
    graph = ViewGraph(liveGraphs: registry)
  }

  var scope: UInt64 {
    graph.stateGraphScopeID.rawValue
  }

  func run(rounds: Int, foreignScope: UInt64) async -> DomainReport {
    let identity = Identity(components: ["TwoActor", label])
    let node = graph.prepareDynamicPropertyUpdate(identity: identity)
    let handle = node.stateOwnerHandle!
    let capture = StateCaptureBinding(
      owner: handle,
      identity: identity,
      graphScope: graph.stateGraphScopeID,
      path: .root,
      liveGraphs: registry
    )
    var state = makeCounterState()
    state.bindCapture(capture)
    for _ in 0..<rounds {
      state.wrappedValue += 1
      await Task.yield()
    }
    // A fresh box for the same declaration holds no retained value: it reads
    // the graph slot, so it sees the writes only if they reached the graph.
    var fresh = makeCounterState()
    fresh.bindCapture(capture)
    return DomainReport(
      finalCount: state.wrappedValue,
      freshCopyCount: fresh.wrappedValue,
      resolvesOwnScope: registry.graph(for: graph.stateGraphScopeID) === graph,
      resolvesForeignScope: registry.graph(for: StateGraphScopeID(rawValue: foreignScope)) != nil
    )
  }
}

@Suite("Two ViewGraphs on two actors")
struct TwoActorViewGraphTests {
  @Test("graphs on two actors take state writes concurrently without sharing entries")
  func twoActorsMutateIndependently() async {
    let first = GraphDomain(label: "A")
    let second = GraphDomain(label: "B")
    let firstScope = await first.scope
    let secondScope = await second.scope
    #expect(firstScope != secondScope)

    async let firstReport = first.run(rounds: 40, foreignScope: secondScope)
    async let secondReport = second.run(rounds: 25, foreignScope: firstScope)
    let (a, b) = await (firstReport, secondReport)

    #expect(a.resolvesOwnScope)
    #expect(b.resolvesOwnScope)
    #expect(!a.resolvesForeignScope)
    #expect(!b.resolvesForeignScope)
    #expect(a.finalCount == 40)
    #expect(b.finalCount == 25)
    #expect(a.freshCopyCount == 40)
    #expect(b.freshCopyCount == 25)
  }
}

import Testing

@testable import SwiftTUIGraph

/// Two `ViewGraph`s driven at the same time from two different actors, neither
/// of them the main actor. Each session owns its graph, registry, and
/// invalidator; the graph engine is confined by that ownership, not by an
/// actor. The sessions interleave (each step yields), but every observable
/// result depends only on the session's own inputs, so the outcome is
/// deterministic whatever the scheduling.
@Suite("ViewGraph isolation across concurrent sessions")
struct ConcurrentViewGraphIsolationTests {
  /// Records invalidation requests for one session. Confined to its session.
  private final class InvalidationRecorder: Invalidating {
    var requests: [Set<Identity>] = []

    func requestInvalidation(of identities: Set<Identity>) {
      requests.append(identities)
    }
  }

  /// Everything a session observed, as values that can leave its actor.
  struct Observation: Sendable, Equatable {
    var scope: StateGraphScopeID
    var nodeIDs: [ViewNodeID]
    var readsBack: [Int]
    var ambientNodeWasOwn: Bool
    var invalidations: [Set<Identity>]
    var resolvesOwnScope: Bool
    var resolvesOwnHandle: Bool
  }

  /// One session's isolation domain.
  private actor Session {
    let label: String
    let rootIdentity: Identity
    let childIdentity: Identity
    let registry = LiveViewGraphRegistry()
    let recorder = InvalidationRecorder()
    let graph: ViewGraph

    init(label: String) {
      self.label = label
      rootIdentity = Identity(components: [label])
      childIdentity = Identity(components: [label, "Child"])
      graph = ViewGraph(liveGraphs: registry)
    }

    var scope: StateGraphScopeID { graph.stateGraphScopeID }

    func run(writes: [Int]) async -> Observation {
      graph.setRootEvaluator(rootIdentity: rootIdentity) {}
      _ = graph.runFrame(
        applying: ResolvedNode(
          identity: rootIdentity,
          kind: .root,
          children: [ResolvedNode(identity: childIdentity, kind: .view(.init(label)))]
        ),
        invalidator: recorder
      )
      await Task.yield()

      let child = graph.node(at: childIdentity)!
      let root = graph.node(at: rootIdentity)!
      var readsBack: [Int] = []
      var ambientNodeWasOwn = true
      for value in writes {
        child.setStateSlot(ordinal: 0, value: value)
        // A yield between the write and the read lets the other session run
        // its own write in between; it must never be visible here.
        await Task.yield()
        let read = ViewNodeContext.withValue(child) {
          ambientNodeWasOwn = ambientNodeWasOwn && ViewNodeContext.current === child
          return child.stateSlot(ordinal: 0, seed: -1)
        }
        readsBack.append(read)
        ambientNodeWasOwn = ambientNodeWasOwn && ViewNodeContext.current == nil
      }

      let handle = child.stateOwnerHandle!
      return Observation(
        scope: scope,
        nodeIDs: [root.viewNodeID, child.viewNodeID],
        readsBack: readsBack,
        ambientNodeWasOwn: ambientNodeWasOwn,
        invalidations: recorder.requests,
        resolvesOwnScope: registry.graph(for: scope) === graph,
        resolvesOwnHandle: registry.node(for: handle) === child
      )
    }

    /// Whether this session's registry resolves a scope another session
    /// issued.
    func resolves(_ foreign: StateGraphScopeID) -> Bool {
      registry.graph(for: foreign) != nil
    }
  }

  @Test("two graphs on two actors keep independent state, IDs and invalidation")
  func twoGraphsOnTwoActorsStayIndependent() async {
    let first = Session(label: "First")
    let second = Session(label: "Second")
    let firstWrites = Array(1...40)
    let secondWrites = Array(1...40).map { $0 * -100 }

    async let firstRun = first.run(writes: firstWrites)
    async let secondRun = second.run(writes: secondWrites)
    let (a, b) = await (firstRun, secondRun)

    // Scopes are process-unique; node IDs are graph-local, so both graphs allocate the same sequence independently.
    #expect(a.scope != b.scope)
    #expect(a.nodeIDs == b.nodeIDs)

    // State: each session reads back exactly its own writes.
    #expect(a.readsBack == firstWrites)
    #expect(b.readsBack == secondWrites)

    // The ambient evaluating node never leaked across sessions or scopes.
    #expect(a.ambientNodeWasOwn)
    #expect(b.ambientNodeWasOwn)

    // Invalidation: one request per changed write, naming only the session's
    // own identities.
    #expect(a.invalidations.count == firstWrites.count)
    #expect(b.invalidations.count == secondWrites.count)
    let firstIdentities = a.invalidations.reduce(into: Set<Identity>()) { $0.formUnion($1) }
    let secondIdentities = b.invalidations.reduce(into: Set<Identity>()) { $0.formUnion($1) }
    #expect(!firstIdentities.isEmpty)
    #expect(firstIdentities.allSatisfy { $0.path.hasPrefix("First") })
    #expect(secondIdentities.allSatisfy { $0.path.hasPrefix("Second") })

    // Registries: each resolves its own graph and owner, never the other's.
    #expect(a.resolvesOwnScope && a.resolvesOwnHandle)
    #expect(b.resolvesOwnScope && b.resolvesOwnHandle)
    #expect(await first.resolves(b.scope) == false)
    #expect(await second.resolves(a.scope) == false)
  }
}

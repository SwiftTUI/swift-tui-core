import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Pins `.transition()` on a value-only child — the gallery Animations-tab
/// shape: the transition-marked view lives under an `.overlay { if flag {…} }`
/// branch and, before the fix, resolved without its own graph node. Its
/// registration then fell back to the enclosing evaluation host's
/// `ViewNodeID`, which never departs or arrives, so the ViewNodeID-occurrence
/// diff (`8a27677a`) could not see the conditional toggle: removals never
/// planned an exit overlay and insertions were mis-suppressed as reparents.
/// Node-backing the transition child gives the diff a real occurrence to key
/// on in both directions.
@MainActor
@Suite
struct ValueOnlyTransitionChildTests {
  private struct TransitionHost: View {
    var showsFigure: Bool
    var body: some View {
      Text("BASE")
        .overlay {
          if showsFigure {
            Text("FIG").transition(.opacity)
          }
        }
    }
  }

  @Test("conditional removal of an overlay-hosted transition child plans an exit overlay")
  func overlayHostedRemovalPlansExitOverlay() throws {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController

    AnimationRegistrationStorage.withSink(controller) {
      TransitionRegistrationStorage.withSink(controller) {
        let animation = Animation.linear(duration: .milliseconds(1200))
        controller.register(animation)
        let rootIdentity = testIdentity("value-only-transition-removal")

        _ = renderer.render(
          TransitionHost(showsFigure: true),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        var transaction = TransactionSnapshot()
        transaction.animationRequest = .animate(animation.animationBox)
        let artifacts = renderer.render(
          TransitionHost(showsFigure: false),
          context: ResolveContext(identity: rootIdentity, transaction: transaction),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        let snapshot = controller.debugStateSnapshot()
        #expect(
          snapshot.removingIdentities.count == 1,
          """
          the departed transition child must plan exactly one removal overlay, \
          got \(snapshot.removingIdentities)
          """
        )

        // The exit overlay must actually composite: applying placed overlays
        // mid-curve re-injects the departed subtree as a transient child.
        var placed = artifacts.placedTree
        controller.applyPlacedOverlays(
          to: &placed,
          at: MonotonicInstant.now().advanced(by: .milliseconds(100))
        )
        #expect(
          containsTransientNode(placed),
          "the removal overlay must be re-injected as a transient placed node"
        )
      }
    }
  }

  @Test("conditional insertion of an overlay-hosted transition child animates in")
  func overlayHostedInsertionStartsInsertionAnimation() throws {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController

    AnimationRegistrationStorage.withSink(controller) {
      TransitionRegistrationStorage.withSink(controller) {
        let animation = Animation.linear(duration: .milliseconds(1200))
        controller.register(animation)
        let rootIdentity = testIdentity("value-only-transition-insertion")

        _ = renderer.render(
          TransitionHost(showsFigure: false),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        var transaction = TransactionSnapshot()
        transaction.animationRequest = .animate(animation.animationBox)
        _ = renderer.render(
          TransitionHost(showsFigure: true),
          context: ResolveContext(identity: rootIdentity, transaction: transaction),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        #expect(
          controller.activeAnimationCount > 0,
          "the inserted transition child must start its insertion animation"
        )
      }
    }
  }

  @Test("a removal with no animation intent completes on the next placed sample")
  func unanimatedRemovalDoesNotStrandItsEntry() throws {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController

    AnimationRegistrationStorage.withSink(controller) {
      TransitionRegistrationStorage.withSink(controller) {
        let rootIdentity = testIdentity("value-only-transition-unanimated")

        _ = renderer.render(
          TransitionHost(showsFigure: true),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )
        let artifacts = renderer.render(
          TransitionHost(showsFigure: false),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        // Without an animation box there is nothing to interpolate: the
        // sample pass must complete the removal instead of skipping it
        // forever (a stranded entry keeps the frame pump armed for the
        // rest of the session).
        var placed = artifacts.placedTree
        controller.applyPlacedOverlays(
          to: &placed,
          at: MonotonicInstant.now()
        )
        #expect(
          controller.debugStateSnapshot().removingIdentities.isEmpty,
          "an unanimated removal must not strand a removal entry"
        )
      }
    }
  }

  // A bare composite branch child (the node-backed conditional shape) hosts
  // its transition registration on its own mint, and single-child flattening
  // aliases that mint's stamp onto the absorbing chain level — the
  // controller's re-home pass must move the registration onto the committed
  // stamp or neither removal channel can see the branch flip.
  private struct CompositeTransitionHost: View {
    var showsFigure: Bool
    var body: some View {
      Text("BASE")
        .overlay {
          if showsFigure {
            TransitionFigure()
          }
        }
    }
  }

  private struct TransitionFigure: View {
    @State private var progress = 0.0
    var body: some View {
      Text("FIG \(progress)").transition(.opacity)
    }
  }

  @Test("conditional removal of a composite-hosted transition child plans an exit overlay")
  func compositeHostedRemovalPlansExitOverlay() throws {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController

    AnimationRegistrationStorage.withSink(controller) {
      TransitionRegistrationStorage.withSink(controller) {
        let animation = Animation.linear(duration: .milliseconds(1200))
        controller.register(animation)
        let rootIdentity = testIdentity("composite-transition-removal")

        _ = renderer.render(
          CompositeTransitionHost(showsFigure: true),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        var transaction = TransactionSnapshot()
        transaction.animationRequest = .animate(animation.animationBox)
        _ = renderer.render(
          CompositeTransitionHost(showsFigure: false),
          context: ResolveContext(identity: rootIdentity, transaction: transaction),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        let snapshot = controller.debugStateSnapshot()
        #expect(
          snapshot.removingIdentities.count == 1,
          """
          the departed composite transition child must plan exactly one removal \
          overlay, got \(snapshot.removingIdentities)
          """
        )
      }
    }
  }

  @Test("conditional insertion of a composite-hosted transition child animates in")
  func compositeHostedInsertionStartsInsertionAnimation() throws {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController

    AnimationRegistrationStorage.withSink(controller) {
      TransitionRegistrationStorage.withSink(controller) {
        let animation = Animation.linear(duration: .milliseconds(1200))
        controller.register(animation)
        let rootIdentity = testIdentity("composite-transition-insertion")

        _ = renderer.render(
          CompositeTransitionHost(showsFigure: false),
          context: ResolveContext(identity: rootIdentity),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        var transaction = TransactionSnapshot()
        transaction.animationRequest = .animate(animation.animationBox)
        _ = renderer.render(
          CompositeTransitionHost(showsFigure: true),
          context: ResolveContext(identity: rootIdentity, transaction: transaction),
          proposal: ProposedSize(width: .finite(20), height: .finite(4))
        )

        #expect(
          controller.activeAnimationCount > 0,
          "the inserted composite transition child must start its insertion animation"
        )
      }
    }
  }

  @MainActor
  private final class EvaluationLog {
    var wrapper: [ViewNodeID] = []
    var child: [ViewNodeID] = []

    func record(_ path: ReferenceWritableKeyPath<EvaluationLog, [ViewNodeID]>) {
      if let node = ViewNodeContext.current { self[keyPath: path].append(node.viewNodeID) }
    }
  }

  @MainActor
  private struct ReuseWrapper: @MainActor View {
    let step: Int
    let flattened: Bool
    let log: EvaluationLog

    var body: some View {
      let _ = log.record(\.wrapper)
      if flattened {
        if step > 0 { ReuseFigure(distance: step > 2 ? 4 : 8, log: log) }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          if step > 0 { ReuseFigure(distance: step > 2 ? 4 : 8, log: log) }
        }
      }
    }
  }

  @MainActor
  private struct ReuseFigure: @MainActor View, @MainActor Equatable {
    @State private var progress = 0
    let distance: Int
    let log: EvaluationLog

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.distance == rhs.distance && lhs.log === rhs.log
    }

    var body: some View {
      let _ = log.record(\.child)
      Text("FIG\(progress)").transition(.offset(x: distance, y: 0))
    }
  }

  @Test(
    "a wrapper update keeps the child's current removal exactly once",
    arguments: [false, true], [false, true])
  func wrapperUpdate(flattened: Bool, replace: Bool) throws {
    let log = EvaluationLog()
    let probe = try AnimatableValueProbe(
      named: "wrapper-\(flattened)-\(replace)", initial: 1, showsSibling: false
    ) { value, _ in
      ReuseWrapper(step: Int(value), flattened: flattened, log: log)
    }
    defer { probe.shutdown() }
    try probe.run { _ in
      let wrapper = try #require(log.wrapper.first)
      let child = try #require(log.child.first)
      let state = probe.controller.debugStateSnapshot()
      let registered = state.transitionNodeIDs
      #expect(registered == [flattened ? wrapper : child])
      let graph = probe.harness.runLoop.renderer.viewGraph
      let identity = try #require(state.transitionIdentities.first)
      // In the flattened case the child still owns its state, but reuse
      // looks up the wrapper by the emitted identity. That node is already
      // being evaluated and cannot serve its previous output. With a stack
      // in between, the child has a distinct index entry and can be reused.
      #expect(graph.node(at: identity)?.viewNodeID == (flattened ? wrapper : child))
      if flattened {
        #expect(graph.flattenedAuthoredOwnerNode(for: identity)?.viewNodeID == child)
      }
      let frame = try probe.set(2, animation: nil)
      #expect(frame.line(0) == "FIG0")
      let ran = graph.evaluatedNodeIDsThisFrame
      #expect(log.wrapper == [wrapper, wrapper])
      #expect(ran.contains(wrapper))
      if animatableProbeEvaluatesSelectively {
        #expect(log.child == (flattened ? [child, child] : [child]))
        #expect(ran.contains(child) == flattened)
      }
      #expect(probe.controller.debugStateSnapshot().transitionNodeIDs == registered)
      if replace { try probe.set(3, animation: nil) }
      let first = try probe.set(0, animation: .linear(duration: .milliseconds(200)))
      #expect(first.line(0) == "FIG0")
      #expect(probe.controller.debugStateSnapshot().removingNodeIDs.count == 1)
      let midway = try probe.advance(toMilliseconds: 100)
      #expect(midway.line(0) == (replace ? "  FIG0" : "    FIG0"))
      _ = try probe.runToEnd()
      #expect(!probe.frame.contains("FIG"))
      #expect(probe.log.completions == 1)
      let end = probe.controller.debugStateSnapshot()
      #expect(end.removingNodeIDs.isEmpty && end.transitionNodeIDs.isEmpty)
    }
  }

  private func containsTransientNode(_ node: PlacedNode) -> Bool {
    if node.isTransient { return true }
    return node.children.contains { containsTransientNode($0) }
  }
}

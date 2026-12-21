@_spi(Testing) import SwiftTUICore
import SwiftTUIViews

/// The part of a custom transition that needs a placed rectangle. It uses
/// one ordinary property clock at the transition root. Both sides of a
/// structural change read that sample, even for a stateful custom curve.
/// The source is drawing only. Nothing enters the live graph or its layout.
struct TransitionBodyDrawing: Animatable, Equatable, Sendable {
  private final class Plan: Sendable {
    let source: ResolvedNode?
    let frozen: PlacedNode?
    let outgoing: [Identity]
    let incoming: [Identity]
    let effects: [Identity: TransitionModifiers]
    let removing: Bool

    init(
      source: ResolvedNode, frozen: PlacedNode?, outgoing: [Identity],
      incoming: [Identity], effects: [Identity: TransitionModifiers]
    ) {
      self.source = outgoing.isEmpty || frozen != nil ? nil : source
      self.frozen = outgoing.isEmpty ? nil : frozen
      self.outgoing = outgoing
      self.incoming = incoming
      self.effects = effects
      self.removing = frozen != nil
    }
  }

  private let plan: Plan
  var animatableData: Double

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.plan === rhs.plan && lhs.animatableData == rhs.animatableData
  }

  /// Stop at the transition's own content. Live content and the scratch
  /// stand-in are the same placement, even though their subtrees differ.
  static func change(
    from source: ResolvedNode, to destination: ResolvedNode, frozen: PlacedNode?,
    boundaries: Set<Identity>
  ) -> AnimationTransitionBodyInsertion.SlotChange? {
    guard source.identity == destination.identity else { return nil }
    var effects: [Identity: TransitionModifiers] = [:]
    var outgoing: [Identity] = []
    var incoming: [Identity] = []
    var pairs = [(source, destination)]
    while let (old, new) = pairs.popLast() {
      let active = frozen == nil ? old : new
      if let effect = active.layoutMetadata.layoutValue(
        for: ObjectIdentifier(TransitionPhaseEffectModifier.self), as: TransitionModifiers.self)
      {
        effects[active.identity] = effect
      }
      // Layout materializes these children only on the live side. Their
      // absence from a scratch resolve says nothing about phase membership.
      if old.layoutRealizedContent != nil || new.layoutRealizedContent != nil
        || old.indexedChildSource != nil || new.indexedChildSource != nil
      {
        continue
      }
      if boundaries.contains(old.identity) || old.kind == .view(.transitionContentStandIn)
        || new.kind == .view(.transitionContentStandIn)
      {
        continue
      }
      if old.children.count == new.children.count,
        zip(old.children, new.children).allSatisfy({ $0.identity == $1.identity })
      {
        pairs.append(contentsOf: zip(old.children, new.children))
        continue
      }
      var remaining = Dictionary(
        new.children.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
      for child in old.children {
        if let next = remaining.removeValue(forKey: child.identity) {
          pairs.append((child, next))
        } else if !containsContent(child, boundaries: boundaries) {
          outgoing.append(child.identity)
        }
      }
      for child in new.children where remaining[child.identity] != nil {
        if !containsContent(child, boundaries: boundaries) {
          incoming.append(child.identity)
        }
      }
    }
    guard !outgoing.isEmpty || !incoming.isEmpty || !effects.isEmpty else { return nil }
    let plan = Plan(
      source: source, frozen: frozen, outgoing: outgoing, incoming: incoming, effects: effects)
    func snapshot(_ progress: Double) -> AnimatableSnapshot {
      .init(values: [
        .transitionBodyDrawing: AnyAnimatable(Self(plan: plan, animatableData: progress))
      ])
    }
    return .init(
      identity: source.identity, viewNodeID: nil, previous: snapshot(0), current: snapshot(1))
  }

  private static func containsContent(_ root: ResolvedNode, boundaries: Set<Identity>) -> Bool {
    var stack = [root]
    while let node = stack.popLast() {
      if node.kind == .view(.transitionContentStandIn) || boundaries.contains(node.identity) {
        return true
      }
      stack.append(contentsOf: node.children)
    }
    return false
  }

  @MainActor
  func decorate(_ root: PlacedNode, in overlay: inout PlacedAnimationOverlaySnapshot) {
    let fraction = min(1, max(0, animatableData))
    for identity in plan.incoming {
      guard let node = AnimationTreeQueries.findPlacedSubtree(in: root, identity: identity) else {
        continue
      }
      overlay.opacities[identity] = (node.drawMetadata.baseStyle.explicitOpacity ?? 1) * fraction
    }
    for (identity, effect) in plan.effects {
      guard let bounds = AnimationTreeQueries.findBounds(in: root, identity: identity) else {
        continue
      }
      let progress = plan.removing ? animatableData : 1 - animatableData
      let modifiers = AnimationTransitionOverlay.interpolatedRemovalModifiers(
        from: 1, to: effect, progress: progress, edgeBasis: bounds.size)
      if effect.hasOffsetEffect {
        overlay.insertionOffsets.append(
          .init(
            identity: identity, dx: modifiers.offsetX ?? 0, dy: modifiers.offsetY ?? 0))
      }
      if let scale = modifiers.scale {
        overlay.insertionScales.append(
          .init(
            identity: identity, scale: scale.scale, anchor: scale.anchor))
      }
    }
    guard fraction < 1, !plan.outgoing.isEmpty, let source = placedSource(in: root) else { return }
    for identity in plan.outgoing {
      guard let node = AnimationTreeQueries.findPlacedSubtree(in: source, identity: identity) else {
        continue
      }
      overlay.removalOverlays.append(
        .init(
          parentIdentity: root.identity, childIndex: Int.max, snapshot: node,
          modifiers: .init(opacity: 1 - fraction)))
    }
  }

  /// A removal already has the last placed body. On entry, measure only
  /// the scratch body. Give its content stand-ins their current placed sizes
  /// so an outgoing label beside the content starts in the right column.
  @MainActor
  private func placedSource(in root: PlacedNode) -> PlacedNode? {
    if let frozen = plan.frozen { return frozen }
    guard let source = plan.source else { return nil }
    var sizes: [Identity: CellSize] = [:]
    var stack = [source]
    while let node = stack.popLast() {
      if node.kind == .view(.transitionContentStandIn) {
        sizes[node.identity] =
          AnimationTreeQueries.findBounds(in: root, identity: node.identity)?.size
      } else {
        stack.append(contentsOf: node.children)
      }
    }
    let sized = AnimationTransitionBodyRemoval.resizingStandIns(in: source, to: sizes)
    return AnimatableValueStorage.withSink(nil) {
      let engine = LayoutEngine()
      let measured = engine.measure(sized, proposal: .unspecified)
      return engine.place(sized, measured: measured, origin: root.bounds.origin)
    }
  }
}

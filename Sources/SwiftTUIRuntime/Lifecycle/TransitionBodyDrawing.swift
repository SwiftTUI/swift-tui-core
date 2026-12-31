@_spi(Testing) import SwiftTUICore
import SwiftTUIViews
import Synchronization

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
    let readers: [ResolvedNode]
    /// Like other insertion origins, capture the starting paint just once.
    /// The realizers of the scratch body's `GeometryReader` contents. They
    /// evaluate authored closures, so they stay in the session's table.
    let contentTable: ConfinedValue<LayoutDependentContentTable>?
    let readerOrigins = Mutex<[Identity: [Identity: Double]]>([:])

    init(
      source: ResolvedNode,
      frozen: PlacedNode?,
      outgoing: [Identity],
      incoming: [Identity],
      effects: [Identity: TransitionModifiers],
      readers: [ResolvedNode],
      contentTable: LayoutDependentContentTable?
    ) {
      self.contentTable = contentTable.map { ConfinedValue($0) }
      self.source = outgoing.isEmpty || frozen != nil ? nil : source
      self.frozen = outgoing.isEmpty && readers.isEmpty ? nil : frozen
      self.readers = readers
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
    from source: ResolvedNode,
    to destination: ResolvedNode,
    frozen: PlacedNode?,
    boundaries: Set<Identity>,
    contentTable: LayoutDependentContentTable?
  ) -> AnimationTransitionBodyInsertion.SlotChange? {
    guard source.identity == destination.identity else { return nil }
    var effects: [Identity: TransitionModifiers] = [:]
    var readers: [ResolvedNode] = []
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
      // On insertion a known boundary makes this reader a decoration.
      // On removal a full-tree resolve can already know the reader's own
      // boundary, so compare it against the actual frozen placement.
      if old.kind == .view(.geometryReader), old.kind == new.kind,
        frozen.map({ readerChangesOpacity(active, in: $0, contentTable: contentTable) })
          ?? boundaries.isEmpty
      {
        readers.append(active)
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
    guard !outgoing.isEmpty || !incoming.isEmpty || !effects.isEmpty || !readers.isEmpty else {
      return nil
    }
    let plan = Plan(
      source: source,
      frozen: frozen,
      outgoing: outgoing,
      incoming: incoming,
      effects: effects,
      readers: readers,
      contentTable: contentTable
    )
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

  /// Returns false if placement revealed that no drawing needs this clock.
  @discardableResult
  func decorate(
    _ root: PlacedNode,
    in overlay: inout PlacedAnimationOverlaySnapshot,
    confinedValues: ConfinedValueTable?
  ) -> Bool {
    let contentTable = plan.contentTable?.value(preferring: confinedValues)
    var usesClock = !plan.incoming.isEmpty || !plan.outgoing.isEmpty || !plan.effects.isEmpty
    let fraction = min(1, max(0, animatableData))
    for reader in plan.readers {
      guard let target = AnimationTreeQueries.findPlacedSubtree(in: root, identity: reader.identity)
      else { continue }
      let end = Self.contentOpacities(in: target)
      guard !end.isEmpty else { continue }
      let start = readerOrigin(reader, at: target.bounds, contentTable: contentTable)
      for (identity, to) in end {
        guard
          let from = start[identity]
            ?? (start.count == 1 && end.count == 1 ? start.values.first : nil),
          from != to
        else { continue }
        usesClock = true
        overlay.opacities[identity] = from + (to - from) * fraction
      }
    }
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
    guard fraction < 1, !plan.outgoing.isEmpty,
      let source = placedSource(in: root, contentTable: contentTable)
    else {
      return usesClock
    }
    for identity in plan.outgoing {
      guard let node = AnimationTreeQueries.findPlacedSubtree(in: source, identity: identity) else {
        continue
      }
      overlay.removalOverlays.append(
        .init(
          parentIdentity: root.identity, childIndex: Int.max, snapshot: node,
          modifiers: .init(opacity: 1 - fraction)))
    }
    return usesClock
  }

  /// Opacity on `content` is stamped on its boundary. Stop there, before
  /// the live content or the frozen subtree pasted into its stand-in.
  private static func contentOpacities(in reader: PlacedNode) -> [Identity: Double] {
    var result: [Identity: Double] = [:]
    var stack = reader.children
    while let node = stack.popLast() {
      if node.kind == .view(.transitionContent) {
        result[node.identity] = node.drawMetadata.baseStyle.explicitOpacity ?? 1
      } else {
        stack.append(contentsOf: node.children)
      }
    }
    return result
  }

  /// Only the root effect needs a clock when a reader merely forwards
  /// content. Compare both phases, since an exit may add the only opacity.
  private static func readerChangesOpacity(
    _ phase: ResolvedNode,
    in frozen: PlacedNode,
    contentTable: LayoutDependentContentTable?
  ) -> Bool {
    guard let reader = AnimationTreeQueries.findPlacedSubtree(in: frozen, identity: phase.identity)
    else { return false }
    let start = contentOpacities(in: reader)
    guard !start.isEmpty else { return false }
    let end = contentOpacities(
      in: placedReader(phase, at: reader.bounds, contentTable: contentTable))
    if start.count == 1 && end.count == 1 { return start.values.first != end.values.first }
    return end.contains { identity, to in start[identity].map { $0 != to } ?? false }
  }

  private static func placedReader(
    _ reader: ResolvedNode,
    at bounds: CellRect,
    contentTable: LayoutDependentContentTable?
  ) -> PlacedNode {
    TransitionPhaseScratchScope.evaluate {
      LayoutEngine().measureAndPlaceRealizing(
        reader,
        proposal: .init(width: bounds.size.width, height: bounds.size.height),
        origin: bounds.origin,
        contentTable: contentTable
      ).placed
    }
  }

  private func readerOrigin(
    _ reader: ResolvedNode,
    at bounds: CellRect,
    contentTable: LayoutDependentContentTable?
  ) -> [Identity: Double] {
    if let cached = plan.readerOrigins.withLock({ $0[reader.identity] }) { return cached }
    let source: PlacedNode?
    if let frozen = plan.frozen {
      source = AnimationTreeQueries.findPlacedSubtree(in: frozen, identity: reader.identity)
    } else {
      // The reader's proposal is unavailable when the phase is registered.
      // Evaluate only its detached willAppear tree at the first live bounds.
      source = Self.placedReader(reader, at: bounds, contentTable: contentTable)
    }
    let origins = source.map(Self.contentOpacities(in:)) ?? [:]
    plan.readerOrigins.withLock { $0[reader.identity] = origins }
    return origins
  }

  /// A removal already has the last placed body. On entry, measure only
  /// the scratch body. Give its content stand-ins their current placed sizes
  /// so an outgoing label beside the content starts in the right column.
  private func placedSource(
    in root: PlacedNode,
    contentTable: LayoutDependentContentTable?
  ) -> PlacedNode? {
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
      LayoutEngine().measureAndPlaceRealizing(
        sized,
        proposal: .unspecified,
        origin: root.bounds.origin,
        contentTable: contentTable
      ).placed
    }
  }
}

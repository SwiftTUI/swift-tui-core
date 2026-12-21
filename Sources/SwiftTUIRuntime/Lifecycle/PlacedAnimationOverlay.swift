@_spi(Testing) package import SwiftTUICore
package import SwiftTUIViews

struct CellPlacementParent {
  let identity: Identity
  let nodeID: ViewNodeID?
  let origin: CellPoint
}

struct CellPlacementValue: Animatable, Equatable, Sendable {
  let parent: Identity?
  let parentID: ViewNodeID?
  let site: ViewNodeID?
  let viewport: CellSize
  let current: CellRect
  var previous: CellRect? = nil
  var animatableData = 1.0

  func sharesSpace(with other: Self) -> Bool {
    parent == other.parent && parentID == other.parentID && site == other.site
      && viewport == other.viewport
  }
}

package struct PlacedAnimationOverlaySnapshot: Sendable {
  package var removalOverlays: [PlacedRemovalOverlaySnapshot]
  package var insertionOffsets: [PlacedAnimationOverlayOffset]
  package var insertionScales: [PlacedAnimationOverlayScale]
  package var matchedGeometryOffsets: [PlacedAnimationOverlayOffset]
  /// Co-present matched-geometry adoption: the deltas that render each
  /// `isSource: false` instance at its source's rect (plan 2026-08-25-003
  /// Stage A). Unlike the four channels above this one is steady-state —
  /// a deterministic function of the layout, not an animation sample — so
  /// it is applied first and does not count as transient decoration.
  package var adoptionOffsets: [PlacedAnimationOverlayOffset]
  /// Current text samples, including at-rest values that clear a cached roll.
  package var textRolls: [Identity: TextRollValue]
  package var placements: [Identity: CellPlacementContext] = [:]
  package var opacities: [Identity: Double] = [:]
  package var rowOffsets: [Identity: PlacedAnimationOverlayOffset] = [:]
  package var foregroundStyles: [Identity: AnyShapeStyle] = [:]
  package var tintStyles: [Identity: AnyShapeStyle]

  package init(
    removalOverlays: [PlacedRemovalOverlaySnapshot] = [],
    insertionOffsets: [PlacedAnimationOverlayOffset] = [],
    insertionScales: [PlacedAnimationOverlayScale] = [],
    matchedGeometryOffsets: [PlacedAnimationOverlayOffset] = [],
    adoptionOffsets: [PlacedAnimationOverlayOffset] = [],
    textRolls: [Identity: TextRollValue] = [:],
    tintStyles: [Identity: AnyShapeStyle] = [:]
  ) {
    self.removalOverlays = removalOverlays
    self.insertionOffsets = insertionOffsets
    self.insertionScales = insertionScales
    self.matchedGeometryOffsets = matchedGeometryOffsets
    self.adoptionOffsets = adoptionOffsets
    self.textRolls = textRolls
    self.tintStyles = tintStyles
  }

  /// Whether an animation *sample* decorates the tree this frame: an exit
  /// overlay, an insertion offset or scale, or a matched-geometry offset.
  /// These are the channels the retained-products and incremental-raster
  /// gates must barrier on; an adoption-only snapshot decorates the tree the
  /// same way on every frame with the same layout and takes the incremental
  /// path.
  package var hasTransientDecoration: Bool {
    !removalOverlays.isEmpty || !placements.isEmpty
      || !insertionOffsets.isEmpty
      || !insertionScales.isEmpty
      || !matchedGeometryOffsets.isEmpty
      || textRolls.values.contains(where: \.isRolling)
      || !foregroundStyles.isEmpty || !tintStyles.isEmpty || !opacities.isEmpty
      || !rowOffsets.isEmpty
  }
}

package struct PlacedRemovalOverlaySnapshot: Sendable {
  package var parentIdentity: Identity
  package var childIndex: Int
  package var snapshot: PlacedNode
  package var stationarySurface: Boxed<PlacedNode>?
  package var modifiers: TransitionModifiers
  /// The matched-geometry travel applied inside the overlay: the departing
  /// matched node's delta (and interpolated size) from its frozen rect
  /// toward its live counterpart's, or `nil` to fade in place.
  package var matchedGeometryOffset: PlacedAnimationOverlayOffset?

  package init(
    parentIdentity: Identity,
    childIndex: Int,
    snapshot: PlacedNode,
    stationarySurface: Boxed<PlacedNode>? = nil,
    modifiers: TransitionModifiers,
    matchedGeometryOffset: PlacedAnimationOverlayOffset? = nil
  ) {
    self.parentIdentity = parentIdentity
    self.childIndex = childIndex
    self.snapshot = snapshot
    self.stationarySurface = stationarySurface
    self.modifiers = modifiers
    self.matchedGeometryOffset = matchedGeometryOffset
  }
}

package struct PlacedAnimationOverlayOffset: Sendable {
  package var identity: Identity
  package var dx: Int
  package var dy: Int
  /// The interpolated size a matched-geometry node renders at, or `nil`
  /// to keep its natural size (a translation only).
  package var size: CellSize?

  package init(
    identity: Identity,
    dx: Int,
    dy: Int,
    size: CellSize? = nil
  ) {
    self.identity = identity
    self.dx = dx
    self.dy = dy
    self.size = size
  }
}

package struct PlacedAnimationOverlayScale: Sendable {
  package var identity: Identity
  package var scale: Double
  package var anchor: UnitPoint

  package init(
    identity: Identity,
    scale: Double,
    anchor: UnitPoint
  ) {
    self.identity = identity
    self.scale = scale
    self.anchor = anchor
  }
}

/// Rebuild on the heap so frame-tail workers use constant call-stack space.
/// A nil child context keeps the entire subtree. Write children back together
/// so PlacedNode recomputes its subtree aggregates only once per parent.
private func editPlacedTree<State>(
  _ root: inout PlacedNode, state: State,
  enter: (inout PlacedNode, State) -> State?,
  leave: (inout PlacedNode) -> Void = { _ in }
) {
  // Drain each old child array on descent. An edited subtree can be the
  // last owner of a deep chain, and releasing the array all at once would
  // recurse even though the walk itself uses a worklist.
  var parents: [(node: PlacedNode, state: State, remaining: [PlacedNode], edited: [PlacedNode])] =
    []
  var current = root
  root.children = []
  var inherited = state
  while true {
    if let childState = enter(&current, inherited), !current.children.isEmpty {
      var remaining = Array(current.children.reversed())
      var edited: [PlacedNode] = []
      edited.reserveCapacity(remaining.count)
      current.children = []
      let next = remaining.removeLast()
      parents.append((current, childState, remaining, edited))
      current = next
      inherited = childState
      continue
    }
    leave(&current)
    while let index = parents.indices.last {
      parents[index].edited.append(current)
      if let next = parents[index].remaining.popLast() {
        current = next
        inherited = parents[index].state
        break
      }
      let parent = parents.removeLast()
      current = parent.node
      current.children = parent.edited
      leave(&current)
    }
    if parents.isEmpty {
      root = current
      return
    }
  }
}

package func applyPlacedAnimationOverlaySnapshot(
  _ snapshot: PlacedAnimationOverlaySnapshot,
  to tree: inout PlacedNode
) {
  if !snapshot.rowOffsets.isEmpty {
    translatePlacedNodes(tree: &tree, offsets: snapshot.rowOffsets, movesHostedRows: true)
  }
  if !snapshot.textRolls.isEmpty || !snapshot.tintStyles.isEmpty || !snapshot.placements.isEmpty
    || !snapshot.foregroundStyles.isEmpty || !snapshot.opacities.isEmpty
  {
    editPlacedTree(&tree, state: ()) { node, _ in
      if let placement = snapshot.placements[node.identity], node.drawEffects.hasPlacement {
        node.drawEffects.ordered = node.drawEffects.ordered.map { effect in
          guard case .cellLayer(let pass) = effect, case .placement(let make) = pass.shader.program
          else { return effect }
          return .cellLayer(.init(make(placement), offset: pass.offset))
        }
      }
      if let opacity = snapshot.opacities[node.identity] {
        node.drawMetadata.baseStyle.explicitOpacity = opacity
      }
      if let roll = snapshot.textRolls[node.identity] {
        node.drawMetadata.textRoll = roll
      }
      if let foreground = snapshot.foregroundStyles[node.identity] {
        node.drawMetadata.baseStyle.foregroundStyle = foreground
      }
      if let tint = snapshot.tintStyles[node.identity] {
        node.environmentSnapshot.style.tintStyle = tint
      }
      return ()
    }
  }
  // Adoption first: every later channel's offset is a delta relative to a
  // node's own rect, so a traveling exit overlay or a live insertion offset
  // on an adopted node composes on top of the adopted rect additively.
  let adoptionOffsets = overlayOffsetMap(snapshot.adoptionOffsets)
  if !adoptionOffsets.isEmpty {
    translatePlacedNodes(
      tree: &tree,
      offsets: adoptionOffsets
    )
  }

  if !snapshot.removalOverlays.isEmpty {
    var injections: [Identity: [(childIndex: Int, snapshot: PlacedNode)]] = [:]
    for removal in snapshot.removalOverlays {
      var clone = removal.snapshot
      let modifiers = removal.modifiers.resolvingEdgeOffset(
        edgeBasis: removal.snapshot.bounds.size
      )
      applyPlacedOverlayModifiers(
        // Sampling already resolved the edge against the overlay's own size;
        // this only catches a snapshot that still carries a raw `moveEdge`,
        // and it resolves it on the same basis rather than the surface.
        modifiers,
        to: &clone
      )
      if let travel = removal.matchedGeometryOffset {
        // The departing matched node follows the same placed-level path as
        // the live counterpart (translate, then bounds-and-clip resize), so
        // the two rects coincide at every progress while they cross-fade.
        translatePlacedNodes(
          tree: &clone,
          offsets: [travel.identity: travel]
        )
      }
      if let scale = modifiers.scale {
        applyScale(scale, to: &clone)
      }
      if var surface = removal.stationarySurface?.value {
        markTransient(&surface, replacingContentWith: clone)
        clone = surface
      }
      injections[removal.parentIdentity, default: []].append(
        (childIndex: removal.childIndex, snapshot: clone)
      )
    }
    injectPlacedOverlays(tree: &tree, injections: injections)
  }

  let insertionOffsets = overlayOffsetMap(snapshot.insertionOffsets)
  if !insertionOffsets.isEmpty {
    translatePlacedNodes(
      tree: &tree,
      offsets: insertionOffsets
    )
  }

  let matchedGeometryOffsets = overlayOffsetMap(snapshot.matchedGeometryOffsets)
  if !matchedGeometryOffsets.isEmpty {
    translatePlacedNodes(
      tree: &tree,
      offsets: matchedGeometryOffsets,
      offsetsAreAbsolute: true
    )
  }

  if !snapshot.insertionScales.isEmpty {
    scalePlacedNodesByIdentity(
      tree: &tree,
      scales: snapshot.insertionScales
    )
  }
}

private func overlayOffsetMap(
  _ offsets: [PlacedAnimationOverlayOffset]
) -> [Identity: PlacedAnimationOverlayOffset] {
  var result: [Identity: PlacedAnimationOverlayOffset] = [:]
  for offset in offsets {
    result[offset.identity] = offset
  }
  return result
}

/// Translates (and, when the offset carries a `size`, resizes by bounds and
/// clip) matching nodes, composing descendants' own offsets. Repeated absorbed
/// identities on one ancestor route receive the effect only once.
/// Absolute offsets are used for a frozen subtree whose ancestors are absent.
package func translatePlacedNodesByIdentity(
  tree: PlacedNode,
  offsets: [Identity: PlacedAnimationOverlayOffset],
  offsetsAreAbsolute: Bool = false
) -> PlacedNode {
  var result = tree
  translatePlacedNodes(tree: &result, offsets: offsets, offsetsAreAbsolute: offsetsAreAbsolute)
  return result
}

private func translatePlacedNodes(
  tree: inout PlacedNode,
  offsets: [Identity: PlacedAnimationOverlayOffset],
  offsetsAreAbsolute: Bool = false,
  movesHostedRows: Bool = false
) {
  var offsets = offsets
  editPlacedTree(&tree, state: (0, 0, Set<Identity>())) { node, state in
    let (dx, dy, ancestors) = state
    if movesHostedRows, node.semanticMetadata.hostedCollectionContainer != nil {
      node.presentReorderedRows(offsets: &offsets)
    }
    var applied = ancestors
    var inheritedDX = dx
    var inheritedDY = dy
    if let delta = offsets[node.identity], applied.insert(node.identity).inserted {
      let localDX = SaturatingConversion.subtracting(delta.dx, offsetsAreAbsolute ? dx : 0)
      let localDY = SaturatingConversion.subtracting(delta.dy, offsetsAreAbsolute ? dy : 0)
      translateBounds(&node, dx: localDX, dy: localDY)
      inheritedDX = SaturatingConversion.adding(inheritedDX, localDX)
      inheritedDY = SaturatingConversion.adding(inheritedDY, localDY)
      if let size = delta.size {
        resizeBounds(&node, to: size)
      }
    }
    return (inheritedDX, inheritedDY, applied)
  }
}

/// Resizes a matched-geometry node to its interpolated size at the placed
/// level (plan 2026-08-25-002 §3.2, bounds-and-clip rather than re-layout):
///
/// - the node's `bounds` and `contentBounds` take the new size;
/// - `drawMetadata.clipsToBounds` is set, which is what actually clips at
///   draw time (`DrawExtractor` derives the draw clip from it; the placed
///   `clipBounds` is never read by draw), and the placed `clipBounds` is
///   narrowed to the new rect so semantics hit-test what is painted;
/// - every descendant whose bounds coincided with the node's original
///   bounds (a `.background` fill, an overlay, full-frame chrome) resizes to
///   the same rect, so decoration follows the box while smaller content
///   descendants keep their layout and are clipped or unmasked.
private func resizeBounds(
  _ node: inout PlacedNode,
  to size: CellSize
) {
  let original = node.bounds
  let target = CellRect(origin: original.origin, size: size)
  resizeCoextensive(&node, from: original, to: target)
}

private func scalePlacedNodesByIdentity(
  tree: inout PlacedNode,
  scales: [PlacedAnimationOverlayScale]
) {
  for scale in scales {
    editPlacedTree(&tree, state: ()) { candidate, _ in
      guard candidate.identity == scale.identity else { return () }
      applyScale(
        TransitionScaleEffect(scale: scale.scale, anchor: scale.anchor),
        to: &candidate
      )
      return nil
    }
  }
}

private func applyScale(
  _ scale: TransitionScaleEffect,
  to node: inout PlacedNode
) {
  let target = scaledTransitionRect(node.bounds, scale: scale.scale, anchor: scale.anchor)
  translateBounds(
    &node,
    dx: SaturatingConversion.subtracting(target.origin.x, node.bounds.origin.x),
    dy: SaturatingConversion.subtracting(target.origin.y, node.bounds.origin.y)
  )
  resizeBounds(&node, to: target.size)
}

/// `rect` scaled by `scale` about `anchor` (STUI-790). A non-finite scale or
/// anchor leaves the rect unchanged; the scaled extent and origin saturate
/// through `SaturatingConversion.int(_:rounding:)`, which equals
/// `Int(value.rounded())` inside its bound, and the origin is computed from
/// the saturated extent, so the anchor point stays fixed.
package func scaledTransitionRect(
  _ rect: CellRect,
  scale: Double,
  anchor: UnitPoint
) -> CellRect {
  guard scale.isFinite, anchor.x.isFinite, anchor.y.isFinite else { return rect }
  func rounded(_ value: Double) -> Int {
    SaturatingConversion.int(value, rounding: .toNearestOrAwayFromZero)
  }
  let magnitude = abs(scale)
  let width = max(rounded(Double(rect.size.width) * magnitude), 0)
  let height = max(rounded(Double(rect.size.height) * magnitude), 0)
  let anchorX = Double(rect.origin.x) + anchor.x * Double(rect.size.width)
  let anchorY = Double(rect.origin.y) + anchor.y * Double(rect.size.height)
  return CellRect(
    origin: CellPoint(
      x: rounded(anchorX - anchor.x * Double(width)),
      y: rounded(anchorY - anchor.y * Double(height))
    ),
    size: CellSize(width: width, height: height)
  )
}

private func resizeCoextensive(
  _ node: inout PlacedNode,
  from original: CellRect,
  to target: CellRect
) {
  editPlacedTree(&node, state: ()) { node, _ in
    guard node.bounds == original else { return nil }
    node.bounds = target
    let widthDelta = SaturatingConversion.subtracting(target.size.width, original.size.width)
    let heightDelta = SaturatingConversion.subtracting(target.size.height, original.size.height)
    node.contentBounds = CellRect(
      origin: node.contentBounds.origin,
      size: CellSize(
        width: max(SaturatingConversion.adding(node.contentBounds.size.width, widthDelta), 0),
        height: max(SaturatingConversion.adding(node.contentBounds.size.height, heightDelta), 0)
      )
    )
    node.drawMetadata.clipsToBounds = true
    if let clip = node.clipBounds {
      node.clipBounds = clip.intersection(target) ?? CellRect(origin: target.origin, size: .zero)
    } else {
      node.clipBounds = target
    }
    return ()
  }
}

private func applyPlacedOverlayModifiers(
  _ modifiers: TransitionModifiers,
  to node: inout PlacedNode
) {
  markTransient(&node)

  if let opacity = modifiers.opacity {
    applyOpacityAtOverlayRoot(&node, opacity: opacity)
  }

  let dx = modifiers.offsetX ?? 0
  let dy = modifiers.offsetY ?? 0
  if dx != 0 || dy != 0 {
    translateBounds(&node, dx: dx, dy: dy)
  }
}

private func markTransient(
  _ node: inout PlacedNode, replacingContentWith content: PlacedNode? = nil
) {
  editPlacedTree(&node, state: ()) { node, _ in
    if let content, node.identity == content.identity {
      // The sampled content was marked by applyPlacedOverlayModifiers.
      node = content
      return nil
    }
    node.isTransient = true
    return ()
  }
}

/// Applies the overlay fade at the subtree root only: draw extraction
/// multiplies every ancestor's factor into descendant commands (the
/// multiplicative opacity cascade), so a recursive write here would square
/// the fade.
private func applyOpacityAtOverlayRoot(
  _ node: inout PlacedNode,
  opacity: Double
) {
  var drawMetadata = node.drawMetadata
  let base = drawMetadata.baseStyle.explicitOpacity ?? 1.0
  drawMetadata.baseStyle.explicitOpacity = base * opacity
  node.drawMetadata = drawMetadata
}

/// Moves a placed subtree by a delta. Also used to put frozen content at the
/// origin of its stand-in in a removal's transition body
/// (`AnimationTransitionBodyRemoval`).
func translateBounds(
  _ node: inout PlacedNode,
  dx: Int,
  dy: Int
) {
  let delta = CellPoint(x: dx, y: dy)
  func translated(_ point: CellPoint) -> CellPoint {
    CellPoint(
      x: SaturatingConversion.adding(point.x, delta.x),
      y: SaturatingConversion.adding(point.y, delta.y))
  }
  editPlacedTree(&node, state: ()) { node, _ in
    node.bounds = CellRect(origin: translated(node.bounds.origin), size: node.bounds.size)
    node.contentBounds = CellRect(
      origin: translated(node.contentBounds.origin), size: node.contentBounds.size)
    if let clip = node.clipBounds {
      node.clipBounds = CellRect(origin: translated(clip.origin), size: clip.size)
    }
    return ()
  }
}

private func injectPlacedOverlays(
  tree: inout PlacedNode,
  injections: [Identity: [(childIndex: Int, snapshot: PlacedNode)]]
) {
  editPlacedTree(&tree, state: (), enter: { _, _ in () }) { node in
    guard let injectionsForNode = injections[node.identity] else { return }
    var children = node.children
    let sorted = injectionsForNode.sorted { $0.childIndex < $1.childIndex }
    for injection in sorted {
      let insertIndex = min(injection.childIndex, children.count)
      children.insert(injection.snapshot, at: insertIndex)
    }
    node.children = children
  }
}

@_spi(Testing) import SwiftTUIPrimitives

package enum RetainedPhaseExtractionProof: Equatable, Sendable {
  case none
  case wholeTreeIdentical
  case subtreesIdentical(Set<Identity>)

  package func canReuseSubtree(rootedAt identity: Identity) -> Bool {
    switch self {
    case .none:
      return false
    case .wholeTreeIdentical:
      return true
    case .subtreesIdentical(let identities):
      return identities.contains(identity)
    }
  }
}

package struct RetainedPhaseExtractionSignature: Equatable, Sendable {
  private struct NodeSignature: Equatable, Sendable {
    var identity: Identity
    var kind: NodeKind
    var environmentSnapshot: EnvironmentSnapshot
    var bounds: CellRect
    var contentBounds: CellRect
    var clipBounds: CellRect?
    var childCount: Int
    var semanticRole: SemanticRole
    var layoutMetadata: LayoutMetadata
    var drawMetadata: DrawMetadataSignature
    var drawEffects: DrawEffects
    var surfaceComposition: SurfaceCompositionMetadata
    var semanticMetadata: SemanticMetadata
    var lifecycleMetadata: LifecycleMetadata
    var drawPayload: DrawPayload
    var layoutBehavior: LayoutBehavior
    var isTransient: Bool
    var matchedGeometry: MatchedGeometryConfig?
    var placementMetadata: PlacedNodePlacementMetadata
  }

  private struct DrawMetadataSignature: Equatable, Sendable {
    var heavyFields: DrawMetadata.HeavyFields
    var clipsToBounds: Bool
    var clipIdentifier: String?
    var compositingHint: String?
    var imagePreference: String?
    var leafStackAxis: Axis?

    init(_ metadata: DrawMetadata) {
      heavyFields = metadata.heavyFields.value
      clipsToBounds = metadata.clipsToBounds
      clipIdentifier = metadata.clipIdentifier
      compositingHint = metadata.compositingHint
      imagePreference = metadata.imagePreference
      leafStackAxis = metadata.leafStackAxis
    }
  }

  private var nodes: [NodeSignature]

  private static func signature(of node: PlacedNode) -> NodeSignature? {
    guard node.supportsRetainedPhaseExtraction else { return nil }
    return NodeSignature(
      identity: node.identity,
      kind: node.kind,
      environmentSnapshot: node.environmentSnapshot,
      bounds: node.bounds,
      contentBounds: node.contentBounds,
      clipBounds: node.clipBounds,
      childCount: node.children.count,
      semanticRole: node.semanticRole,
      layoutMetadata: node.layoutMetadata,
      drawMetadata: .init(node.drawMetadata),
      drawEffects: node.drawEffects,
      surfaceComposition: node.surfaceComposition,
      semanticMetadata: node.semanticMetadata,
      lifecycleMetadata: node.lifecycleMetadata,
      drawPayload: node.drawPayload,
      layoutBehavior: node.layoutBehavior,
      isTransient: node.isTransient,
      matchedGeometry: node.matchedGeometry,
      placementMetadata: node.placementMetadata
    )
  }

  package static func make(from placed: PlacedNode) -> Self? {
    var nodes: [NodeSignature] = []
    nodes.reserveCapacity(placed.subtreeNodeCount)
    placed.walkPreorder { node, _ in
      guard let local = signature(of: node) else { return .stop }
      nodes.append(local)
      return .descend
    }
    return nodes.count == placed.subtreeNodeCount ? Self(nodes: nodes) : nil
  }

  /// Compare against the committed effective tree without allocating another
  /// signature array. A change near the root stops this fast path immediately.
  package func matches(_ placed: PlacedNode) -> Bool {
    guard nodes.count == placed.subtreeNodeCount else { return false }
    var index = 0
    placed.walkPreorder { node, _ in
      guard let local = Self.signature(of: node), nodes[index] == local else { return .stop }
      index += 1
      return .descend
    }
    return index == nodes.count
  }

  /// Each open pair holds just the unvisited previous siblings and the
  /// products of the opacity factors down to its children. A mismatch in
  /// any descendant rules out this root but leaves clean siblings eligible.
  private struct Pair {
    let identity: Identity
    var previousChildren: ArraySlice<PlacedNode>
    let currentChildOpacity: Double
    let previousChildOpacity: Double
    let opacityMatches: Bool
    var equal: Bool
    let firstCandidate: Int
  }

  /// Compare each node locally once and fold equality up the worker's heap
  /// stack (STUI-1494, STUI-751). A supported equal parent replaces its
  /// candidate descendants, so only maximal reusable roots reach extraction.
  package static func collectReusablePhaseSubtrees(
    _ placed: PlacedNode,
    against previous: RetainedFrameIndex,
    invalidation: RetainedInvalidationSummary
  ) -> (roots: Set<Identity>, visits: Int) {
    var ancestors: [Pair] = []
    var candidates: [Identity] = []
    var visits = 0
    var seen: Set<Identity> = []
    var ambiguous: Set<Identity> = []
    var previousOpacity: [Identity: Double]?

    // Reparented or reordered nodes need a lookup outside the paired walk.
    // Build it at most once, deriving opacity from real placed edges.
    // If an identity occurs twice, a proof keyed by identity cannot safely
    // name either occurrence. Positional comparison can still prove a parent.
    func indexPreviousOpacity() {
      var opacity: [Identity: Double] = [:]
      var path: [Double] = []
      previous.placedRoot.walkPreorder { node, depth in
        visits += 1
        path.removeLast(path.count - depth)
        let inherited = path.last ?? 1
        if opacity.updateValue(inherited, forKey: node.identity) != nil {
          ambiguous.insert(node.identity)
        }
        path.append(inherited * (node.drawMetadata.explicitOpacity ?? 1))
        return .descend
      }
      previousOpacity = opacity
    }
    if previous.placedStructuralIndex.count != previous.placedFrameEntryCount {
      indexPreviousOpacity()
    }

    func closeSubtrees(to depth: Int) {
      while ancestors.count > depth {
        let pair = ancestors.removeLast()
        if !pair.equal {
          if !ancestors.isEmpty { ancestors[ancestors.count - 1].equal = false }
        } else if pair.opacityMatches, !ambiguous.contains(pair.identity),
          !invalidation.intersectsSubtree(at: pair.identity)
        {
          candidates.removeSubrange(pair.firstCandidate...)
          candidates.append(pair.identity)
        }
      }
    }

    placed.walkPreorder { node, depth in
      visits += 1
      closeSubtrees(to: depth)
      if !seen.insert(node.identity).inserted { ambiguous.insert(node.identity) }
      let inherited = ancestors.last?.currentChildOpacity ?? 1
      var oldInherited = ancestors.last?.previousChildOpacity ?? 1
      var old: PlacedNode?
      if depth == 0 {
        old = previous.placedRoot
      } else if !ancestors[depth - 1].previousChildren.isEmpty {
        old = ancestors[depth - 1].previousChildren.removeFirst()
      }
      if old?.identity != node.identity {
        // A moved child may still match its own old subtree, but its parent
        // cannot be equal if the ordered sequence of children changed.
        if depth > 0 { ancestors[depth - 1].equal = false }
        old = previous.placedNode(for: node.identity)
        if old != nil {
          if previousOpacity == nil { indexPreviousOpacity() }
          if let opacity = previousOpacity?[node.identity] {
            oldInherited = opacity
          } else {
            old = nil
          }
        }
      }
      let equal: Bool
      // A reflow can move every node. Reject shifted pairs before copying
      // their larger metadata fields into temporary signatures.
      if let old, node.bounds == old.bounds,
        let current = signature(of: node), let prior = signature(of: old)
      {
        equal = current == prior
      } else {
        equal = false
      }
      ancestors.append(
        Pair(
          identity: node.identity,
          previousChildren: old?.children[...] ?? [],
          currentChildOpacity: inherited * (node.drawMetadata.explicitOpacity ?? 1),
          previousChildOpacity: oldInherited * (old?.drawMetadata.explicitOpacity ?? 1),
          opacityMatches: inherited == oldInherited,
          equal: equal,
          firstCandidate: candidates.count
        ))
      return .descend
    }
    closeSubtrees(to: 0)
    return (Set(candidates).subtracting(ambiguous), visits)
  }
}

package struct RetainedSemanticExtractionInput: Sendable {
  package var previousSnapshot: SemanticSnapshot
  package var proof: RetainedPhaseExtractionProof

  package init(
    previousSnapshot: SemanticSnapshot,
    proof: RetainedPhaseExtractionProof
  ) {
    self.previousSnapshot = previousSnapshot
    self.proof = proof
  }
}

package struct RetainedDrawExtractionInput: Sendable {
  package var previousDraw: DrawNode
  package var previousDrawByNodeID: [ViewNodeID: DrawNode]
  package var proof: RetainedPhaseExtractionProof

  package init(
    previousDraw: DrawNode,
    previousDrawByNodeID: [ViewNodeID: DrawNode] = [:],
    proof: RetainedPhaseExtractionProof
  ) {
    self.previousDraw = previousDraw
    self.previousDrawByNodeID = previousDrawByNodeID
    self.proof = proof
  }

  /// The previous frame's draw node for `node`, or `nil` when no candidate can
  /// be established *unambiguously*.
  ///
  /// Every arm below is confirmed against `identity` before the candidate is
  /// served. `ViewNodeID` alone is not a sound key: two siblings under one
  /// `.id(_:)` share an entity home and report the same `ViewNodeID`, so a
  /// lookup that trusts it can hand a node its *sibling's* previous draw —
  /// which rendered one sibling's content twice and dropped the other's.
  ///
  /// Returning `nil` is always safe: the extractor falls through to a fresh
  /// extraction, which is the oracle retained reuse is measured against.
  /// Serving a wrong node is not recoverable downstream — the mispaired tree
  /// is content-wrong before damage is even computed.
  package func previousDrawNode(for node: PlacedNode) -> DrawNode? {
    guard let candidate = unverifiedPreviousDrawNode(for: node) else {
      return nil
    }
    guard candidate.identity == node.identity else {
      return nil
    }
    return candidate
  }

  private func unverifiedPreviousDrawNode(for node: PlacedNode) -> DrawNode? {
    if let viewNodeID = node.viewNodeID,
      previousDraw.viewNodeID == viewNodeID
    {
      return previousDraw
    }
    if previousDraw.identity == node.identity {
      return previousDraw
    }
    if let viewNodeID = node.viewNodeID {
      return previousDrawByNodeID[viewNodeID]
    }
    return nil
  }
}

extension SemanticSnapshot {
  package var retainedExtractionProduct: Self {
    var snapshot = self
    snapshot.accessibilityAnnouncements = []
    return snapshot
  }
}

extension PlacedNode {
  fileprivate var supportsRetainedPhaseExtraction: Bool {
    drawPayload.supportsRetainedPhaseExtraction
      && layoutBehavior.supportsRetainedPhaseExtraction
  }
}

extension DrawPayload {
  fileprivate var supportsRetainedPhaseExtraction: Bool {
    switch self {
    case .canvas, .foreignSurface:
      return false
    default:
      return true
    }
  }
}

extension LayoutBehavior {
  fileprivate var supportsRetainedPhaseExtraction: Bool {
    if case .custom = self {
      return false
    }
    return true
  }
}

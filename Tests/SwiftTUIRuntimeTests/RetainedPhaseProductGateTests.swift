import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime

/// Regression for the retained phase-product gate (P1/P2).
///
/// `storeCommittedFrame` retains the committed frame's draw/semantic products so
/// the next frame can reuse them. It used to build a whole-tree extraction
/// signature for *both* the effective and baseline placed trees and keep the
/// products only when the two signatures matched — discarding them entirely when
/// the tree contained any node that does not support retained phase extraction
/// (a `.canvas`/custom layout), which starved the per-subtree partial-reuse path
/// tree-wide. It now compares the trees directly (the overlay-empty proxy, no
/// signature allocation) and stores the products with an *optional* signature, so
/// a canvas tree still feeds partial reuse while only the whole-tree fast path is
/// disabled.
@Suite("Retained phase-product gate")
struct RetainedPhaseProductGateTests {
  private struct Dots: CanvasDrawing, Equatable {
    func draw(into context: inout CanvasContext) {
      context.setSample(GridSample(x: 0, y: 0))
    }
  }

  private func artifacts(placed: PlacedNode, draw: DrawNode) -> FrameArtifacts {
    FrameArtifacts(
      resolvedTree: ResolvedNode(identity: placed.identity, kind: .root),
      measuredTree: MeasuredNode(
        identity: placed.identity,
        proposal: .unspecified,
        measuredSize: .zero
      ),
      placedTree: placed,
      semanticSnapshot: .init(),
      drawTree: draw,
      rasterSurface: .init(),
      commitEffects: CommitEffects(
        transaction: .init(),
        semanticSnapshot: .init(),
        lifecycle: [],
        handlerInstallations: []
      )
    )
  }

  private func compare(
    _ current: PlacedNode, against previous: PlacedNode,
    invalidated: Set<Identity> = []
  ) -> (roots: Set<Identity>, visits: Int) {
    let index = RetainedFrameIndex(
      frame: artifacts(
        placed: previous, draw: DrawNode(identity: previous.identity, bounds: previous.bounds)))
    return RetainedPhaseExtractionSignature.collectReusablePhaseSubtrees(
      current, against: index,
      invalidation: .init(invalidatedIdentities: invalidated, previousFrameIndex: index))
  }

  @Test("a one-row reflow visits each pair once even on a deep chain", arguments: [128, 256, 512])
  func reflowIsLinear(depth: Int) throws {
    func chain(row: Int) -> PlacedNode {
      let bounds = CellRect(origin: .init(x: 0, y: row), size: .init(width: 4, height: 1))
      var node = PlacedNode(
        identity: testIdentity("leaf"), bounds: bounds, drawPayload: .text("hi"))
      for level in 1..<depth {
        node = PlacedNode(
          identity: testIdentity("level-\(level)"), bounds: bounds, children: [node])
      }
      return node
    }
    let before = chain(row: 0)
    let after = chain(row: 1)
    let stored = try #require(RetainedPhaseExtractionSignature.make(from: before))
    #expect(stored.matches(before))
    #expect(!stored.matches(after))
    let result = compare(after, against: before)
    #expect(result.roots.isEmpty)
    #expect(result.visits == depth)
  }

  @Test("reordered children retain only maximal roots at the same inherited opacity")
  func movedSubtreesRespectOpacity() {
    let bounds = CellRect(origin: .zero, size: .init(width: 4, height: 1))
    func group(_ name: String, _ children: [PlacedNode] = [], opacity: Double = 1) -> PlacedNode {
      PlacedNode(
        identity: testIdentity(name), bounds: bounds, children: children,
        drawMetadata: .init(opacity: opacity))
    }
    let first = group("first", [group("leaf")])
    let second = group("second")
    let third = group("third")
    let previous = group(
      "root",
      [
        group("left", [first, second], opacity: 0.5),
        group("right", [third], opacity: 0.25),
      ])
    let reordered = group(
      "root",
      [
        group("left", [second, first], opacity: 0.5),
        group("right", [third], opacity: 0.5),
      ])
    let result = compare(reordered, against: previous)
    #expect(result.roots == [first.identity, second.identity])
    // Two moves share one previous-opacity index. The changed fade makes
    // the third child ineligible even though its local signature matches.
    #expect(result.visits == previous.subtreeNodeCount + reordered.subtreeNodeCount)
    let moved = group(
      "root",
      [
        group("left", [third], opacity: 0.25),
        group("right", [first, second], opacity: 0.5),
      ])
    #expect(
      compare(moved, against: previous).roots == [first.identity, second.identity, third.identity])
    #expect(
      compare(moved, against: previous, invalidated: [second.identity]).roots == [
        first.identity, third.identity,
      ])
  }

  @Test("an unsupported leaf rejects ancestors and keeps their clean sibling")
  func unsupportedDescendant() throws {
    let bounds = CellRect(origin: .zero, size: .init(width: 4, height: 1))
    let clean = PlacedNode(identity: testIdentity("clean"), bounds: bounds)
    let canvas = PlacedNode(
      identity: testIdentity("child"), bounds: bounds, drawPayload: .canvas(.init(drawing: Dots())))
    let root = PlacedNode(
      identity: testIdentity("root"), bounds: bounds,
      children: [
        PlacedNode(identity: testIdentity("branch"), bounds: bounds, children: [canvas]), clean,
      ])
    var supported = root
    supported.children[0].children[0].drawPayload = .text("hi")
    let signature = try #require(RetainedPhaseExtractionSignature.make(from: supported))
    #expect(!signature.matches(root))
    #expect(compare(root, against: root).roots == [clean.identity])
    #expect(compare(root, against: supported).roots == [clean.identity])
    #expect(compare(supported, against: root).roots == [clean.identity])
  }

  @Test("duplicate identities cannot prove a changed parent or enter a partial proof")
  func duplicateIdentitiesDoNotMispair() {
    let bounds = CellRect(origin: .zero, size: .init(width: 4, height: 1))
    let duplicate = testIdentity("duplicate")
    let a = PlacedNode(identity: duplicate, bounds: bounds, drawPayload: .text("a"))
    let b = PlacedNode(identity: duplicate, bounds: bounds, drawPayload: .text("b"))
    let clean = PlacedNode(identity: testIdentity("clean"), bounds: bounds)
    let previous = PlacedNode(
      identity: testIdentity("root"), bounds: bounds, children: [a, b, clean])
    var current = previous
    current.children[0] = b
    #expect(compare(current, against: previous).roots == [clean.identity])
    var unique = previous
    unique.children.removeFirst()
    #expect(compare(current, against: unique).roots == [clean.identity])
  }

  @Test("retained raster bytes describe the cell grid independently of the frame index")
  func rasterOccupancy() {
    let state = FrameTailRetainedState()
    #expect(state.rasterMemoryMetricSnapshot.count == 0)
    #expect(state.rasterMemoryMetricSnapshot.approxBytes == 0)
    let size = CellSize(width: 17, height: 3)
    let root = PlacedNode(identity: testIdentity("root"), bounds: .init(origin: .zero, size: size))
    var frame = artifacts(placed: root, draw: .init(identity: root.identity, bounds: root.bounds))
    frame.rasterSurface = .init(size: size, lines: ["hello"])
    state.storeCommittedFrame(frame, baselinePlacedTree: root, proposal: .unspecified)

    let raster = state.rasterMemoryMetricSnapshot
    #expect(raster.name == "RasterSurface.cells")
    #expect(raster.count == 51)
    #expect(raster.approxBytes == 51 * MemoryLayout<RasterCell>.stride)
    let index = state.memoryMetricSnapshot
    #expect(index.name == "RetainedFrameIndex.placedByNodeID")
    #expect(index.approxBytes == nil)
  }

  @Test("a canvas-containing tree still retains phase products for partial reuse")
  func canvasTreeRetainsProducts() {
    let rootID = testIdentity("root")
    let text = PlacedNode(
      identity: testIdentity("root", "text"),
      bounds: .init(origin: .zero, size: .init(width: 4, height: 1)),
      drawPayload: .text("hi")
    )
    let canvas = PlacedNode(
      identity: testIdentity("root", "canvas"),
      bounds: .init(origin: .init(x: 0, y: 1), size: .init(width: 4, height: 1)),
      drawPayload: .canvas(.init(drawing: Dots()))
    )
    let placed = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .zero, size: .init(width: 4, height: 2)),
      children: [text, canvas]
    )
    let draw = DrawNode(identity: rootID, bounds: placed.bounds)

    let state = FrameTailRetainedState()
    // No overlay: the caller passes the same tree as baseline.
    state.storeCommittedFrame(
      artifacts(placed: placed, draw: draw),
      baselinePlacedTree: placed,
      proposal: .unspecified
    )

    let products = state.input(invalidatedIdentities: []).previousPhaseProducts
    // P1: the canvas no longer discards the whole frame's products; they are kept
    // so the per-subtree partial-reuse path can still reuse the text subtree.
    #expect(products != nil)
    // The whole-tree signature is nil because the tree has an unsupported node —
    // that only disables the wholeTreeIdentical fast path, not partial reuse.
    #expect(products?.signature == nil)
  }

  @Test("a fully supported tree retains products with a non-nil whole-tree signature")
  func supportedTreeRetainsSignedProducts() {
    let rootID = testIdentity("root")
    let placed = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .zero, size: .init(width: 4, height: 1)),
      drawPayload: .text("hi")
    )
    let draw = DrawNode(identity: rootID, bounds: placed.bounds)

    let state = FrameTailRetainedState()
    state.storeCommittedFrame(
      artifacts(placed: placed, draw: draw),
      baselinePlacedTree: placed,
      proposal: .unspecified
    )

    let products = state.input(invalidatedIdentities: []).previousPhaseProducts
    #expect(products != nil)
    #expect(products?.signature != nil)
  }

  @Test("an overlay-decorated frame retains no phase products")
  func overlayFrameRetainsNoProducts() {
    let rootID = testIdentity("root")
    let effective = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .zero, size: .init(width: 4, height: 1)),
      drawPayload: .text("effective")
    )
    let baseline = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .zero, size: .init(width: 4, height: 1)),
      drawPayload: .text("baseline")
    )
    let draw = DrawNode(identity: rootID, bounds: effective.bounds)

    let state = FrameTailRetainedState()
    // effective != baseline stands in for an animation overlay decorating the
    // committed tree; such products must not be retained for baseline reuse.
    state.storeCommittedFrame(
      artifacts(placed: effective, draw: draw),
      baselinePlacedTree: baseline,
      proposal: .unspecified
    )

    #expect(state.input(invalidatedIdentities: []).previousPhaseProducts == nil)
  }

  @Test("an adoption-only decorated frame retains its phase products")
  func adoptionOnlyFrameRetainsProducts() {
    // Co-present matched-geometry adoption (plan 2026-08-25-003 A3) moves a
    // non-source onto its source every frame with the same layout, so the
    // effective tree never byte-matches the baseline while the pair is on
    // screen. The tail reports whether a *transient* channel decorated the
    // frame; adoption alone keeps the products reusable.
    let rootID = testIdentity("root")
    let effective = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .init(x: 2, y: 0), size: .init(width: 4, height: 1)),
      drawPayload: .text("badge")
    )
    let baseline = PlacedNode(
      identity: rootID,
      bounds: .init(origin: .init(x: 0, y: 3), size: .init(width: 4, height: 1)),
      drawPayload: .text("badge")
    )
    let draw = DrawNode(identity: rootID, bounds: effective.bounds)

    let state = FrameTailRetainedState()
    state.storeCommittedFrame(
      artifacts(placed: effective, draw: draw),
      baselinePlacedTree: baseline,
      overlayHasTransientDecoration: false,
      proposal: .unspecified
    )
    #expect(state.input(invalidatedIdentities: []).previousPhaseProducts != nil)

    // The same trees under a transient decoration are withheld.
    let transient = FrameTailRetainedState()
    transient.storeCommittedFrame(
      artifacts(placed: effective, draw: draw),
      baselinePlacedTree: baseline,
      overlayHasTransientDecoration: true,
      proposal: .unspecified
    )
    #expect(transient.input(invalidatedIdentities: []).previousPhaseProducts == nil)
  }
}

import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph

@Suite("Scroll indicator support")
struct ScrollIndicatorSupportTests {
  @Test(
    "both thumb ends and the grab point share the same eighth boundaries",
    arguments: [ScrollIndicatorAxis.vertical, .horizontal])
  func fractionalThumb(axis: ScrollIndicatorAxis) throws {
    let vertical = axis == .vertical
    let track = CellRect(
      origin: .zero, size: .init(width: vertical ? 1 : 5, height: vertical ? 5 : 1))
    let metrics = ScrollIndicatorMetrics(
      axis: axis, rect: track,
      maxOffset: 10, viewportLength: 5, contentLength: 15)
    let thumb = try #require(metrics.thumb(for: 1, fractional: true))
    #expect(thumb.cells == 0..<3)
    let start = thumb.fill(at: 0, axis: axis)
    let end = thumb.fill(at: 2, axis: axis)
    #expect(start.eighths == 6)
    #expect(start.reverse == !vertical)
    #expect(end.eighths == 2)
    #expect(end.reverse == vertical)
    func hits(_ coordinate: Double) -> Bool {
      let point = Point(x: vertical ? 0.5 : coordinate, y: vertical ? coordinate : 0.5)
      return metrics.containsThumb(precisePointer(at: point), offset: 1, fractional: true)
    }
    #expect(!hits(0.24) && hits(0.25))
    #expect(hits(2.24) && !hits(2.25))
    #expect(metrics.draggedOffset(from: 1, by: 0, fractional: true) == 1)
    #expect(metrics.draggedOffset(from: 1, by: 1.5, fractional: true) == 6)
    #expect(metrics.draggedOffset(from: 1, by: 5, fractional: true) == 10)
    #expect(metrics.thumbRange(for: 1) == 0..<2)
  }

  @Test(
    "a maximal track reaches its last cell without overflowing the position",
    arguments: [ScrollIndicatorAxis.vertical, .horizontal])
  func maximalTrack(axis: ScrollIndicatorAxis) throws {
    let track = CellRect(origin: .zero, size: .init(width: .max, height: .max))
    let metrics = ScrollIndicatorMetrics(
      axis: axis, rect: track,
      maxOffset: .max, viewportLength: 1, contentLength: .max)
    for fractional in [false, true] {
      let thumb = try #require(metrics.thumb(for: .max, fractional: fractional))
      #expect(thumb.cells == (Int.max - 2)..<Int.max)
      #expect(
        metrics.thumb(for: Int.max - 1, fractional: fractional)?.cells.upperBound == Int.max - 1)
    }
  }

  @Test(
    "decorative overflow does not change the painted scroll thumb",
    arguments: [Axis.vertical, .horizontal])
  func decorativeOverflow(axis: Axis) throws {
    let vertical = axis == .vertical
    let viewport = CellRect(origin: .zero, size: .init(width: 10, height: 10))
    let bounds = CellRect(
      origin: .init(x: vertical ? 0 : -10, y: vertical ? -10 : 0),
      size: .init(width: vertical ? 9 : 20, height: vertical ? 20 : 9))
    var content = PlacedNode(identity: testIdentity("content"), bounds: bounds)
    var metadata = DrawMetadata()
    metadata.scrollIndicatorAxes = vertical ? .vertical : .horizontal
    let extractor = DrawExtractor()
    let clean = extractor.scrollIndicatorCommands(
      bounds: viewport, drawMetadata: metadata, children: [content])
    #expect(!clean.isEmpty)
    content.contentBounds.size = .init(width: vertical ? 9 : 23, height: vertical ? 23 : 9)
    let overflow = extractor.scrollIndicatorCommands(
      bounds: viewport, drawMetadata: metadata, children: [content])
    #expect(overflow == clean)
    let metrics = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: viewport, contentBounds: bounds,
        axes: vertical ? .vertical : .horizontal, axis: vertical ? .vertical : .horizontal))
    #expect(metrics.thumbRange(for: metrics.maxOffset)?.upperBound == 10)
  }

  @Test("a converged layout viewport wins over a cold indicator fixed point")
  func convergedViewport() throws {
    let bounds = CellRect(origin: .zero, size: .init(width: 8, height: 6))
    let viewport = CellRect(origin: .zero, size: .init(width: 7, height: 5))
    #expect(
      resolvedScrollIndicatorMetrics(
        viewportRect: bounds, contentBounds: bounds, axes: [.horizontal, .vertical],
        axis: .vertical) == nil)
    let vertical = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: bounds, contentBounds: bounds, axes: [.horizontal, .vertical],
        axis: .vertical, contentViewportRect: viewport))
    let horizontal = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: bounds, contentBounds: bounds, axes: [.horizontal, .vertical],
        axis: .horizontal, contentViewportRect: viewport))
    #expect(vertical.viewportLength == 5)
    #expect(horizontal.viewportLength == 7)
    #expect(vertical.maxOffset == 1)
    #expect(horizontal.maxOffset == 1)
  }

  @Test("overlay tracks share no corner cell and retain the full scroll range")
  func overlayCorner() throws {
    let viewport = CellRect(origin: .init(x: 3, y: 2), size: .init(width: 8, height: 6))
    let content = CellRect(origin: .zero, size: .init(width: 24, height: 18))
    let vertical = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: viewport, contentBounds: content, axes: [.horizontal, .vertical],
        axis: .vertical, reservesSpace: false))
    let horizontal = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: viewport, contentBounds: content, axes: [.horizontal, .vertical],
        axis: .horizontal, reservesSpace: false))
    #expect(horizontal.rect.size.width == 7)
    #expect(vertical.rect.size.height == 6)
    #expect(horizontal.rect.origin.x + horizontal.rect.size.width == vertical.rect.origin.x)
    #expect(horizontal.viewportLength == 8)
    #expect(horizontal.maxOffset == 16)
    #expect(vertical.maxOffset == 12)
    #expect(
      horizontal.targetOffset(
        for: .cellFallback(.init(x: 9, y: 7)), currentOffset: 0) == 16)
    #expect(
      vertical.targetOffset(
        for: .cellFallback(.init(x: 10, y: 7)), currentOffset: 0) == 12)
  }

  @Test("vertical target offsets use fractional pointer coordinates")
  func verticalTargetOffsetsUseFractionalPointerCoordinates() throws {
    let metrics = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: .init(origin: .init(x: 20, y: 10), size: .init(width: 8, height: 8)),
        contentBounds: .init(origin: .zero, size: .init(width: 7, height: 24)),
        axes: .vertical,
        axis: .vertical
      )
    )

    #expect(
      metrics.targetOffset(
        for: precisePointer(at: .init(x: 27.5, y: 14.5)),
        currentOffset: 0
      ) == 10
    )
  }

  @Test("cell fallback target offsets keep whole-cell scroll behavior")
  func cellFallbackTargetOffsetsKeepWholeCellScrollBehavior() throws {
    let metrics = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: .init(origin: .zero, size: .init(width: 8, height: 8)),
        contentBounds: .init(origin: .zero, size: .init(width: 7, height: 24)),
        axes: .vertical,
        axis: .vertical
      )
    )

    #expect(
      metrics.targetOffset(
        for: .cellFallback(.init(x: 7, y: 4)),
        currentOffset: 0
      ) == 9
    )
  }

  @Test("target offsets clamp out-of-track pointer coordinates")
  func targetOffsetsClampOutOfTrackPointerCoordinates() throws {
    let metrics = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: .init(origin: .zero, size: .init(width: 8, height: 8)),
        contentBounds: .init(origin: .zero, size: .init(width: 7, height: 24)),
        axes: .vertical,
        axis: .vertical
      )
    )

    #expect(
      metrics.targetOffset(
        for: precisePointer(at: .init(x: 7.5, y: -10)),
        currentOffset: 8
      ) == 0
    )
    #expect(
      metrics.targetOffset(
        for: precisePointer(at: .init(x: 7.5, y: 40)),
        currentOffset: 8
      ) == 16
    )
  }

  @Test("horizontal target offsets use fractional pointer coordinates")
  func horizontalTargetOffsetsUseFractionalPointerCoordinates() throws {
    let metrics = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: .init(origin: .init(x: 10, y: 4), size: .init(width: 8, height: 6)),
        contentBounds: .init(origin: .zero, size: .init(width: 24, height: 5)),
        axes: .horizontal,
        axis: .horizontal
      )
    )

    #expect(
      metrics.targetOffset(
        for: precisePointer(at: .init(x: 14.5, y: 9.5)),
        currentOffset: 0
      ) == 10
    )
  }

  /// FW-E's unswept `ScrollIndicatorSupport` conversions: an `Int.max` scroll
  /// range or viewport saturates instead of trapping, and the track's far edge
  /// cannot overflow.
  @Test("extreme scroll ranges keep the thumb on its track")
  func extremeTrackArithmeticSaturates() {
    let track = CellRect(origin: .zero, size: .init(width: 1, height: 10))
    let range = ScrollIndicatorMetrics(
      axis: .vertical, rect: track, maxOffset: Int.max, viewportLength: 10,
      contentLength: Int.max)
    #expect(range.targetOffset(for: .cellFallback(.init(x: 0, y: 9)), currentOffset: 0) == Int.max)
    #expect(range.targetOffset(for: .cellFallback(.init(x: 0, y: 0)), currentOffset: 7) == 0)
    let viewport = ScrollIndicatorMetrics(
      axis: .vertical, rect: track, maxOffset: 1, viewportLength: Int.max, contentLength: 1)
    #expect(viewport.thumbRange(for: 0) == 0..<10)
    let far = ScrollIndicatorMetrics(
      axis: .horizontal,
      rect: CellRect(origin: .init(x: Int.max - 2, y: 0), size: .init(width: 10, height: 1)),
      maxOffset: 4, viewportLength: 4, contentLength: 8)
    #expect(far.thumbRange(for: 0)?.lowerBound == Int.max - 2)
  }
}

private func precisePointer(
  at location: Point
) -> PointerLocation {
  .subCell(
    location: location,
    source: .webPixels,
    metrics: .init(width: 10, height: 20, source: .reported)
  )
}

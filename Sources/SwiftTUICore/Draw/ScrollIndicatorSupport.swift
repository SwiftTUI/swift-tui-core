@_spi(Testing) import SwiftTUIPrimitives

package enum ScrollIndicatorAxis: Equatable, Sendable {
  case horizontal
  case vertical
}

package struct ScrollIndicatorInsets: Equatable, Sendable {
  package var trailing: Int
  package var bottom: Int

  package init(trailing: Int = 0, bottom: Int = 0) {
    self.trailing = trailing
    self.bottom = bottom
  }
}

package struct ScrollIndicatorMetrics: Equatable, Sendable {
  package var axis: ScrollIndicatorAxis
  package var rect: CellRect
  package var maxOffset: Int
  package var viewportLength: Int
  package var contentLength: Int

  package init(
    axis: ScrollIndicatorAxis,
    rect: CellRect,
    maxOffset: Int,
    viewportLength: Int,
    contentLength: Int
  ) {
    self.axis = axis
    self.rect = rect
    self.maxOffset = max(0, maxOffset)
    self.viewportLength = max(0, viewportLength)
    self.contentLength = max(0, contentLength)
  }

  package func thumbRange(for offset: Int) -> Range<Int>? {
    thumb(for: offset, fractional: false)?.cells
  }

  /// Both the pointer route and painter use these quantized endpoints. Work in
  /// eighths relative to the track. For an Int.max-sized track, even an endpoint
  /// one cell short of the end cannot round up past the largest integer.
  package func thumb(for offset: Int, fractional: Bool) -> ScrollThumb? {
    let track = thumbTrackRange
    guard maxOffset > 0, !track.isEmpty else { return nil }
    let count = Int128(track.count)
    let units: Int128 = fractional ? 8 : 1
    let length: Int128
    if contentLength > 0 && viewportLength > 0 {
      let numerator = count * Int128(min(viewportLength, contentLength))
      let denominator = Int128(contentLength)
      // Divide before scaling to fit the product of two full-width inputs.
      let rounded =
        (numerator % denominator * units + (fractional ? denominator / 2 : denominator - 1))
        / denominator
      length = min(
        count * units, max((count > 3 ? 2 : 1) * units, numerator / denominator * units + rounded))
    } else {
      length = units
    }
    let travel = count * units - length
    let position = Int128(min(max(0, offset), maxOffset))
    let maximum = Int128(maxOffset)
    let start =
      (travel / maximum) * position
      + (travel % maximum * position + maximum / 2) / maximum
    let scale = 8 / units
    return ScrollThumb(
      origin: track.lowerBound, start: start * scale,
      end: (start + length) * scale, travel: travel * scale)
  }

  /// A press inside the thumb keeps its grab point. A track click keeps the
  /// existing absolute mapping, including when the track has only one cell.
  package func containsThumb(_ location: PointerLocation, offset: Int, fractional: Bool) -> Bool {
    guard let thumb = thumb(for: offset, fractional: fractional) else { return false }
    if !location.precision.isSubCell {
      return thumb.cells.contains(axis == .vertical ? location.cell.y : location.cell.x)
    }
    let position = (axisCoordinate(for: location) - Double(thumb.origin)) * 8
    return position >= Double(thumb.start) && position < Double(thumb.end)
  }

  package func draggedOffset(from offset: Int, by delta: Double, fractional: Bool) -> Int {
    guard let thumb = thumb(for: offset, fractional: fractional), thumb.travel > 0,
      delta.isFinite, delta != 0
    else { return offset }
    let target = (Double(offset) + delta * 8 / Double(thumb.travel) * Double(maxOffset)).rounded()
    if target <= 0 { return 0 }
    return target >= Double(maxOffset) ? maxOffset : Int(target)
  }

  package func targetOffset(
    for location: PointerLocation,
    currentOffset: Int
  ) -> Int {
    guard maxOffset > 0 else {
      return 0
    }

    let trackRange = thumbTrackRange
    let trackLength = trackRange.upperBound - trackRange.lowerBound
    guard trackLength > 1 else {
      return min(max(0, currentOffset), maxOffset)
    }

    let coordinate = axisCoordinate(for: location)
    let clampedCoordinate = min(
      max(coordinate, Double(trackRange.lowerBound)),
      Double(trackRange.upperBound - 1)
    )
    let progress =
      (clampedCoordinate - Double(trackRange.lowerBound)) / Double(trackLength - 1)
    // `Double(maxOffset)` rounds up to 2^63 for the largest offsets, past
    // `Int.max`; such a target is the end of the range.
    let target = (progress * Double(maxOffset)).rounded()
    return target < Double(Int.max) ? Int(target) : maxOffset
  }

  private var axisOrigin: Int {
    switch axis {
    case .horizontal:
      rect.origin.x
    case .vertical:
      rect.origin.y
    }
  }

  private var axisLength: Int {
    switch axis {
    case .horizontal:
      rect.size.width
    case .vertical:
      rect.size.height
    }
  }

  private func axisCoordinate(
    for location: PointerLocation
  ) -> Double {
    let fallback: Int
    let coordinate: Double
    switch axis {
    case .horizontal:
      fallback = location.cell.x
      coordinate = location.precision.isSubCell ? location.location.x : Double(location.cell.x)
    case .vertical:
      fallback = location.cell.y
      coordinate = location.precision.isSubCell ? location.location.y : Double(location.cell.y)
    }
    return coordinate.isFinite ? coordinate : Double(fallback)
  }

  private var thumbTrackRange: Range<Int> {
    let start = axisOrigin
    let end = SaturatingConversion.adding(axisOrigin, axisLength)
    return start..<max(start, end)
  }

}

package struct ScrollThumb: Equatable, Sendable {
  let origin: Int
  let start: Int128
  let end: Int128
  let travel: Int128

  var cells: Range<Int> {
    (origin + Int(start / 8))..<(origin + Int((end + 7) / 8))
  }

  func fill(at cell: Int, axis: ScrollIndicatorAxis) -> SubcellFill.Cell {
    let edge = Int128(cell - origin) * 8
    let occupied = min(end, edge + 8) - max(start, edge)
    let anchor: Edge =
      axis == .vertical
      ? (edge < start ? .bottom : .top) : (edge < start ? .trailing : .leading)
    return SubcellFill(length: Double(occupied) / 8, anchor: anchor)[0]
  }
}

package func resolvedScrollIndicatorInsets(
  viewportRect: CellRect,
  contentBounds: CellRect,
  axes: AxisSet,
  reservesSpace: Bool = true
) -> ScrollIndicatorInsets {
  guard reservesSpace else { return .init() }
  var trailing = 0
  var bottom = 0

  for _ in 0..<3 {
    let viewportWidth = max(0, viewportRect.size.width - trailing)
    let viewportHeight = max(0, viewportRect.size.height - bottom)
    let nextTrailing =
      axes.contains(.vertical) && viewportRect.size.width > 1
        && contentBounds.size.height > viewportHeight ? 1 : 0
    let nextBottom =
      axes.contains(.horizontal) && viewportRect.size.height > 1
        && contentBounds.size.width > viewportWidth ? 1 : 0
    if nextTrailing == trailing, nextBottom == bottom {
      return .init(trailing: trailing, bottom: bottom)
    }
    trailing = nextTrailing
    bottom = nextBottom
  }

  return .init(trailing: trailing, bottom: bottom)
}

package func resolvedScrollIndicatorMetrics(
  viewportRect: CellRect,
  contentBounds: CellRect,
  axes: AxisSet,
  axis: ScrollIndicatorAxis,
  reservesSpace: Bool = true,
  contentViewportRect: CellRect? = nil
) -> ScrollIndicatorMetrics? {
  let insets =
    contentViewportRect.map { content in
      ScrollIndicatorInsets(
        trailing: max(0, viewportRect.size.width - content.size.width),
        bottom: max(0, viewportRect.size.height - content.size.height))
    }
    ?? resolvedScrollIndicatorInsets(
      viewportRect: viewportRect,
      contentBounds: contentBounds,
      axes: axes,
      reservesSpace: reservesSpace
    )

  switch axis {
  case .vertical:
    guard axes.contains(.vertical), viewportRect.size.width > (reservesSpace ? 1 : 0),
      viewportRect.size.height > 0
    else {
      return nil
    }

    let viewportHeight = max(0, viewportRect.size.height - insets.bottom)
    let maxOffset = max(0, contentBounds.size.height - viewportHeight)
    guard maxOffset > 0 else {
      return nil
    }

    return .init(
      axis: .vertical,
      rect: .init(
        origin: .init(
          x: viewportRect.maxX - 1, y: viewportRect.origin.y),
        size: .init(width: 1, height: viewportRect.size.height)
      ),
      maxOffset: maxOffset,
      viewportLength: viewportHeight,
      contentLength: contentBounds.size.height
    )
  case .horizontal:
    let viewportWidth = max(0, viewportRect.size.width - insets.trailing)
    // Overlay indicators do not shrink the content viewport, but the corner
    // cell still belongs exclusively to the vertical track.
    let hasVerticalTrack =
      axes.contains(.vertical)
      && contentBounds.size.height > max(0, viewportRect.size.height - insets.bottom)
    let trackWidth = max(0, viewportWidth - (!reservesSpace && hasVerticalTrack ? 1 : 0))
    guard axes.contains(.horizontal), trackWidth > 0,
      viewportRect.size.height > (reservesSpace ? 1 : 0)
    else {
      return nil
    }

    let maxOffset = max(0, contentBounds.size.width - viewportWidth)
    guard maxOffset > 0 else {
      return nil
    }

    return .init(
      axis: .horizontal,
      rect: .init(
        origin: .init(
          x: viewportRect.origin.x, y: viewportRect.maxY - 1),
        size: .init(width: trackWidth, height: 1)
      ),
      maxOffset: maxOffset,
      viewportLength: viewportWidth,
      contentLength: contentBounds.size.width
    )
  }
}

/// The same placed geometry supplies both the border gap and its pointer route.
struct CollectionBorderIndicator {
  let metrics: ScrollIndicatorMetrics
  let offset: Int
  let glyph: Character
  let frame: CellRect

  var run: BorderRun? {
    guard let thumb = metrics.thumbRange(for: offset) else { return nil }
    return .init(
      edge: .trailing,
      range: (thumb.lowerBound - frame.origin.y)..<(thumb.upperBound - frame.origin.y))
  }
}

package struct CollectionBorderIndicatorStyle: Equatable, Sendable {
  let glyph: Character

  package init(glyph: Character) { self.glyph = glyph }
}

extension PlacedNode {
  var collectionBorderIndicator: CollectionBorderIndicator? {
    guard
      let style: CollectionBorderIndicatorStyle = layoutMetadata.layoutValue(
        for: ObjectIdentifier(CollectionBorderIndicatorStyle.self))
    else { return nil }
    let frame: CellRect
    let navigation: CollectionScrollLayout
    let first: Int
    switch drawPayload {
    case .table(let table):
      guard let layout = hostedTableVisibleLayout, let scroll = layout.scrollMetadata?.navigation
      else { return nil }
      navigation = scroll
      let width = borderedTableLineWidth(widths: layout.widths, glyphs: table.style.borderGlyphs)
      guard width <= layout.contentBounds.size.width else { return nil }
      frame = .init(
        origin: layout.contentBounds.origin,
        size: .init(
          width: width, height: min(layout.contentBounds.size.height, layout.totalContentHeight)))
      first = CollectionVisibleLayout.tableChromeLineCounts(for: table).top
    case .list:
      guard let scroll = hostedListVisibleLayout?.scrollMetadata?.navigation else { return nil }
      navigation = scroll
      frame = bounds
      first = 1
    default:
      return nil
    }
    let total = navigation.geometry.displayLineCount
    let visible = navigation.visibleLines.count
    let length = frame.size.height - first - 1
    guard frame.size.width > 1, length > 0, visible > 0, total > visible else { return nil }
    let track = CellRect(
      origin: .init(x: frame.maxX - 1, y: frame.origin.y + first),
      size: .init(width: 1, height: length))
    let metrics = ScrollIndicatorMetrics(
      axis: .vertical, rect: track, maxOffset: total - visible, viewportLength: visible,
      contentLength: total)
    return CollectionBorderIndicator(
      metrics: metrics, offset: navigation.visibleLines.lowerBound,
      glyph: style.glyph, frame: frame)
  }
}

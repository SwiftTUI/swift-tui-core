/// Row extents in the collection body's display-line coordinates. Materialized
/// lists include interleaved section chrome; indexed collections estimate only
/// rows that have not been measured yet.
///
/// A windowed list with sections has items that are no rows. Its geometry
/// still answers in rows, and ``items`` answers for all of its items.
package struct CollectionScrollGeometry: Equatable, Sendable {
  private enum Rows: Equatable, Sendable {
    case indexed(count: Int, span: Int, measured: [MeasuredRow])
    case materialized(ranges: [Range<Int>], displayLineCount: Int)
  }

  private struct MeasuredRow: Equatable, Sendable {
    let index: Int
    let height: Int
    let precedingExtraLines: Int
    /// Lines this row adds beyond the one-line-per-row stride: the cells a
    /// taller row spans, minus its following separator line when hidden.
    let extraLines: Int
  }

  private let rows: Rows
  /// Which items are rows, when some are not. The indexed extents then are
  /// those of the items.
  private var places: CollectionItemPlaces?
  /// A movement-only projection. The prefix sums repeat the observed window's
  /// mix of hidden and visible separators without materializing distant rows.
  private struct SeparatorProjection: Equatable, Sendable {
    var pattern: [Int]
    var measured: [Int]

    func hidden(before index: Int, measuredBefore insertion: Int) -> Int {
      let length = pattern.count - 1
      let total = index / length * pattern[length] + pattern[index % length]
      return total - measured[insertion]
    }
  }
  private var projection: SeparatorProjection?

  /// `hiddenSeparators` names rows whose FOLLOWING separator line is not
  /// drawn (a table row with `listRowSeparator(.hidden)`); it applies only to
  /// strides that interleave a separator (`rowSpan > 1`) and never to the
  /// last row, which has no following separator.
  ///
  /// With `places`, heights and hidden separators go by item.
  /// `hiddenSeparators` has to name the items beside a header, a footer or a
  /// break (``ListSectionItems/itemsWithoutSeparator``).
  package init(
    rowCount: Int,
    rowSpan: Int,
    rowHeights: [Int: Int] = [:],
    hiddenSeparators: Set<Int> = [],
    places: CollectionItemPlaces? = nil
  ) {
    self.places = places
    let count = SaturatingConversion.adding(max(0, rowCount), places?.others.count ?? 0)
    let span = max(1, rowSpan)
    let hidden = span > 1 ? hiddenSeparators.filter { $0 >= 0 && $0 < count - 1 } : []
    var extraLines = 0
    let indices = Set(rowHeights.keys).union(hidden).sorted()
    let measured = indices.compactMap { index -> MeasuredRow? in
      guard index >= 0, index < count else { return nil }
      let height = max(1, rowHeights[index] ?? 1)
      let extra = (height - 1) - (hidden.contains(index) ? 1 : 0)
      guard height > 1 || extra != 0 else { return nil }
      let row = MeasuredRow(
        index: index, height: height, precedingExtraLines: extraLines, extraLines: extra)
      // A row measured at an extreme height saturates the lines after it.
      extraLines = SaturatingConversion.adding(extraLines, extra)
      return row
    }
    rows = .indexed(count: count, span: span, measured: measured)
  }

  package init(rowRanges: [Range<Int>], displayLineCount: Int) {
    rows = .materialized(ranges: rowRanges, displayLineCount: max(0, displayLineCount))
  }

  package var rowCount: Int {
    switch rows {
    case .indexed(let count, _, _): count - (places?.others.count ?? 0)
    case .materialized(let ranges, _): ranges.count
    }
  }

  /// The same lines with each item of the collection as a row.
  package var items: CollectionScrollGeometry {
    var geometry = self
    geometry.places = nil
    return geometry
  }

  /// The estimated stride of an unmeasured row. Tables and lists use one
  /// line per row, or two where the style interleaves separators. A table
  /// row whose following separator is hidden packs one line closer, so the
  /// stride is not a lower bound on a table row's lines.
  package var rowSpan: Int {
    switch rows {
    case .indexed(_, let span, _): span
    case .materialized: 1
    }
  }

  package var lastRowIndex: Int { max(0, rowCount - 1) }

  package var displayLineCount: Int {
    switch rows {
    case .indexed(let count, let span, let measured):
      guard count > 0 else { return 0 }
      let last = measured.last
      let extraLines =
        last.map { SaturatingConversion.adding($0.precedingExtraLines, $0.extraLines) } ?? 0
      return SaturatingConversion.subtracting(
        SaturatingConversion.adding(count * span - (span - 1), extraLines),
        projection?.hidden(before: count - 1, measuredBefore: measured.count) ?? 0)
    case .materialized(_, let displayLineCount):
      return displayLineCount
    }
  }

  package func line(forRow rowIndex: Int) -> Int {
    lineRange(forRow: rowIndex).lowerBound
  }

  /// The row's content cells, excluding its following separator.
  package func lineRange(forRow rowIndex: Int) -> Range<Int> {
    let row = min(max(0, rowIndex), lastRowIndex)
    switch rows {
    case .indexed(_, let span, let measured):
      guard rowCount > 0 else { return 0..<0 }
      let index = places?.itemIndex(ofRow: row) ?? row
      let insertion = firstMeasuredRow(atOrAfter: index, in: measured)
      let previous = insertion > 0 ? measured[insertion - 1] : nil
      let extraLines =
        previous.map { SaturatingConversion.adding($0.precedingExtraLines, $0.extraLines) } ?? 0
      let start = SaturatingConversion.subtracting(
        SaturatingConversion.adding(index * span, extraLines),
        projection?.hidden(before: index, measuredBefore: insertion) ?? 0)
      let height =
        insertion < measured.count && measured[insertion].index == index
        ? measured[insertion].height : 1
      return start..<SaturatingConversion.adding(start, height)
    case .materialized(let ranges, _):
      return ranges.isEmpty ? 0..<0 : ranges[row]
    }
  }

  /// Reveal rounds forward so a partially covered row does not become the anchor.
  package func row(atOrAfterLine line: Int) -> Int {
    var lower = 0
    var upper = rowCount
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if self.line(forRow: middle) < line {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return min(lower, lastRowIndex)
  }

  package func row(atOrBeforeLine line: Int) -> Int {
    let next = row(atOrAfterLine: line)
    return self.line(forRow: next) > line ? max(0, next - 1) : next
  }

  package func maxAnchorRow(viewportLineCount: Int) -> Int {
    guard viewportLineCount > 0 else { return lastRowIndex }
    return row(atOrBeforeLine: max(0, displayLineCount - viewportLineCount))
  }

  package func positionedOffset(for anchor: CollectionScrollAnchor?, capacity: Int) -> Int? {
    let maximum = max(0, displayLineCount - capacity)
    switch anchor {
    case .end: return maximum
    case .position(let row, let offset):
      return min(max(0, SaturatingConversion.adding(line(forRow: row), offset)), maximum)
    default: return nil
    }
  }

  /// Keep declared row heights and hidden separators exact. Where a lazy
  /// source has supplied no metadata yet, repeat the measured mix. A window
  /// ending partway through a repeating pattern keeps its phase across pages.
  package func projectingSeparators(
    from visible: ClosedRange<Int>
  ) -> CollectionScrollGeometry? {
    guard case .indexed(let count, let span, let measured) = rows, span == 2,
      visible.lowerBound >= 0, visible.upperBound < count - 1
    else { return nil }
    let sample = visible.map { line(forRow: $0 + 1) == lineRange(forRow: $0).upperBound }
    guard sample.contains(true) else { return nil }
    // The longest prefix that is also a suffix gives the shortest period.
    var prefix = Array(repeating: 0, count: sample.count)
    for index in 1..<sample.count {
      var matched = prefix[index - 1]
      while matched > 0 && sample[index] != sample[matched] { matched = prefix[matched - 1] }
      if sample[index] == sample[matched] { matched += 1 }
      prefix[index] = matched
    }
    let repeatCount = sample.count - prefix[sample.count - 1]
    let period = repeatCount <= sample.count / 2 ? repeatCount : sample.count
    let phase = visible.lowerBound % period
    func hidden(_ index: Int) -> Int {
      sample[(index % period + period - phase) % period] ? 1 : 0
    }
    var pattern = [0]
    for index in 0..<period { pattern.append(pattern[index] + hidden(index)) }
    var known = [0]
    for (index, row) in measured.enumerated() {
      known.append(known[index] + (row.index < count - 1 ? hidden(row.index) : 0))
    }
    var geometry = self
    geometry.projection = .init(pattern: pattern, measured: known)
    return geometry
  }

  private func firstMeasuredRow(atOrAfter index: Int, in measured: [MeasuredRow]) -> Int {
    var lower = 0
    var upper = measured.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if measured[middle].index < index {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return lower
  }
}

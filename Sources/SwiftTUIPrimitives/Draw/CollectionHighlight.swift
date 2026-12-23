/// The amount of highlight at each row. The selected and departing rows are
/// the only ones with a component. Skipping all other indices keeps the
/// interpolation independent of the length of the list or table.
package struct CollectionHighlight: VectorArithmetic {
  private struct Row: Hashable {
    var index: Int
    var identity: Identity
  }
  private var weights: [Row: Double] = [:]

  package init() {}

  package init(indices: Set<Int>, identity: (Int) -> Identity) {
    for index in indices {
      weights[Row(index: index, identity: identity(index))] = 1
    }
  }

  package static var zero: Self { .init() }

  package static func + (lhs: Self, rhs: Self) -> Self {
    var result = lhs
    for (index, value) in rhs.weights {
      let weight = result.weights[index, default: 0] + value
      result.weights[index] = weight == 0 ? nil : weight
    }
    return result
  }

  package static func - (lhs: Self, rhs: Self) -> Self {
    var negative = rhs
    negative.scale(by: -1)
    return lhs + negative
  }

  package mutating func scale(by rhs: Double) {
    guard rhs != 0 else {
      weights.removeAll()
      return
    }
    weights = weights.compactMapValues {
      let weight = $0 * rhs
      return weight == 0 ? nil : weight
    }
  }

  package var magnitudeSquared: Double { weights.values.reduce(0) { $0 + $1 * $1 } }

  /// A reorder or removal can put a new row at an old index. Snap to
  /// the live selection in that case instead of tinting the new occupant.
  /// Only the sparse sample's indices need an identity lookup.
  package func amounts(identity: (Int) -> Identity?) -> [Int: Double]? {
    var amounts: [Int: Double] = [:]
    for (row, weight) in weights {
      guard identity(row.index) == row.identity else { return nil }
      amounts[row.index] = min(1, max(0, weight))
    }
    return amounts
  }
}

/// Selection, semantics and the keyboard marker follow the live indices.
/// Only text and fill read a presentation sample, and only while in flight.
package protocol HighlightedRows {
  var selectedRowIndex: Int? { get }
  var selectedRowIndices: Set<Int>? { get }
  var selectedRowBackgroundStyle: AnyShapeStyle? { get set }
  var sampledHighlight: [Int: Double]? { get set }
}

extension ListPayload: HighlightedRows {}
extension TablePayload: HighlightedRows {}

extension HighlightedRows {
  package func isRowSelected(_ index: Int) -> Bool {
    selectedRowIndices?.contains(index) ?? (selectedRowIndex == index)
  }

  package func highlightAmount(at index: Int) -> Double {
    if let sampledHighlight { return sampledHighlight[index, default: 0] }
    return isRowSelected(index) ? 1 : 0
  }

  package func rowBackground(at index: Int, over base: AnyShapeStyle?) -> AnyShapeStyle? {
    guard let fill = selectedRowBackgroundStyle else { return base }
    let amount = highlightAmount(at: index)
    if amount <= 0 { return base }
    if amount >= 1 { return fill }
    if case .color(let from) = base, case .color(let to) = fill {
      return .color(from.interpolated(to: to, progress: amount))
    }
    // A native row has no base fill of its own. Compositing over the actual
    // surface keeps plain lists transparent and preserves spatial paints.
    return fill.opacity(amount)
  }
}

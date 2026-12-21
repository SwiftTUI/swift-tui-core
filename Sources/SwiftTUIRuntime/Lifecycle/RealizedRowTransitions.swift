import SwiftTUICore
import SwiftTUIViews

extension PlacedNode {
  /// Move a row's marker and highlight with its content. In a single-column
  /// terminal two labels cannot occupy the same cell. Reserve the moving
  /// rows' slots, then fill the remaining slots in layout order. A stationary
  /// row displaced by a passing neighbour keeps both its identity and its
  /// order relative to other stationary rows.
  /// Work is bounded by the placed window, independent of the source size.
  mutating func presentReorderedRows(offsets: inout [Identity: PlacedAnimationOverlayOffset]) {
    guard children.contains(where: { offsets[$0.identity] != nil }) else { return }
    let rows = children.filter { $0.semanticMetadata.hostedCollectionItem?.rowIndex != nil }
    var slots: [Int: Int] = [:]
    for row in rows { slots[row.bounds.origin.y] = row.bounds.size.height }
    var positions: [Identity: Int] = [:]
    var reserved: Set<Int> = []
    var beyondEdge: [Identity: Int] = [:]
    for row in rows {
      guard let offset = offsets[row.identity] else { continue }
      var y = SaturatingConversion.adding(row.bounds.origin.y, offset.dy)
      if slots[y] == nil {
        // Snap past a one-cell separator toward the destination. When
        // auto-reveal changed the viewport, the old position can also
        // lie beyond the first or last slot in this placement.
        let adjacent = SaturatingConversion.subtracting(y, offset.dy.signum())
        if slots[adjacent] == row.bounds.size.height {
          y = adjacent
        } else if let first = rows.first, let last = rows.last,
          y < first.bounds.origin.y || y >= last.bounds.maxY
        {
          beyondEdge[row.identity] = y
        }
      }
      guard slots[y] == row.bounds.size.height else { continue }
      if reserved.insert(y).inserted { positions[row.identity] = y }
    }
    var free: [Int: [Int]] = [:]
    for row in rows.reversed() where !reserved.contains(row.bounds.origin.y) {
      free[row.bounds.size.height, default: []].append(row.bounds.origin.y)
    }
    for row in rows where positions[row.identity] == nil {
      let next = free[row.bounds.size.height]?.popLast()
      positions[row.identity] = beyondEdge[row.identity] ?? next
    }
    var shifts: [Int: Int] = [:]
    for row in rows {
      let origin = row.bounds.origin.y
      guard let y = positions[row.identity] else { continue }
      guard y != origin else {
        offsets.removeValue(forKey: row.identity)
        continue
      }
      let dy = SaturatingConversion.subtracting(y, origin)
      shifts[origin] = dy
      offsets[row.identity] = .init(identity: row.identity, dx: 0, dy: dy)
    }
    if var layout = hostedListVisibleLayout {
      for i in layout.lines.indices {
        let y = SaturatingConversion.adding(layout.contentBounds.origin.y, layout.lines[i].yOffset)
        if let dy = shifts[y] {
          layout.lines[i].yOffset = SaturatingConversion.adding(layout.lines[i].yOffset, dy)
        }
      }
      hostedListVisibleLayout = layout
    }
    if var layout = hostedTableVisibleLayout {
      for i in layout.lines.indices {
        let y = SaturatingConversion.adding(layout.contentBounds.origin.y, layout.lines[i].yOffset)
        if let dy = shifts[y] {
          layout.lines[i].yOffset = SaturatingConversion.adding(layout.lines[i].yOffset, dy)
        }
      }
      hostedTableVisibleLayout = layout
    }
  }
}

extension HostedCollectionItemMetadata {
  var rowIndex: Int? {
    switch role {
    case .listRow(let index), .tableRow(let index): index
    case .listHeader, .listFooter, .listSectionBreak: nil
    }
  }
}

/// The window of indexed content the last placement actually used. Measurement
/// may ask a source for more rows than it places. A declaration from such a
/// probe must neither play an insertion nor leave an image on departure.
struct RealizedRowTransitions: Sendable {
  struct Host: Sendable {
    var source: any IndexedChildSource
    var transaction: TransactionSnapshot
  }

  struct Declaration: Sendable {
    var row: IndexedRowContext
    var root: ResolvedNode
    var nodeID: ViewNodeID?
    var transition: AnyTransition
  }

  struct Entry: Sendable {
    var declaration: Declaration
    var host: Identity
    var nodeID: ViewNodeID
    var parent: Identity
  }

  struct Origin: Sendable {
    var value: AnyAnimatable
    var animation: TransitionAnimationOverride
    var transaction: TransactionSnapshot
  }

  /// The source's existing ID index answers membership without building a row.
  var hosts: [Identity: Host] = [:]
  var previousHosts: [Identity: Host] = [:]
  var placed: Set<Identity> = []
  /// The indices in the last *placed* window. A changed parent-relative
  /// position alone can also mean a scroll or a neighbour changing height.
  var indices: [Identity: Int] = [:]
  var entries: [Identity: Entry] = [:]
  var pending: [Identity: Declaration] = [:]
  var origins: [AnimationKey: Origin] = [:]

  struct Changes {
    var inserted: [Entry] = []
    var removed: [(entry: Entry, parent: Identity)] = []
    var evicted: Set<Identity> = []
  }

  /// Compare the old and new placements *and* their sources. A row can leave
  /// the screen without leaving the data. Within a row present in both
  /// placements, the presence of each conditional child is independent.
  @MainActor
  mutating func reconcile(
    placed live: Set<Identity>, entries next: [Identity: Entry]
  ) -> Changes {
    var changes = Changes()
    for (identity, entry) in next where !placed.contains(identity) {
      let row = entry.declaration.row
      guard let previous = previousHosts[entry.host],
        placed.contains(row.identity)
          || previous.source.elementIndex(forSelectionTag: row.tag) == nil
      else { continue }
      changes.inserted.append(entry)
    }
    for (identity, entry) in entries where !live.contains(identity) {
      changes.evicted.insert(identity)
      let row = entry.declaration.row
      guard let current = hosts[entry.host],
        live.contains(row.identity) || current.source.elementIndex(forSelectionTag: row.tag) == nil
      else { continue }
      let parent = live.contains(entry.parent) ? entry.parent : entry.host
      changes.removed.append((entry, parent))
    }
    placed = live
    entries = next
    previousHosts = hosts
    pending.removeAll(keepingCapacity: true)
    origins.removeAll(keepingCapacity: true)
    return changes
  }
}

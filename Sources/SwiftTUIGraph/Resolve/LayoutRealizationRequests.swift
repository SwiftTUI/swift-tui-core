import Synchronization

// Realization requests: how the frame tail asks the frame head for content
// that only the head can produce.
//
// Lazy indexed rows and layout-dependent content (`GeometryReader`) evaluate
// authored bodies against the live graph, so they are realized by the head on
// the main actor. The layout passes of the frame tail are pure over values:
// when a pass reaches an element the head has not realized yet, it records a
// request here instead of calling back into main-actor state, finishes the
// pass on placeholders, and the head fulfills the requests and runs the pass
// again. A pass that records no request is the frame's layout.

/// Produces the elements of an indexed source that only the frame head can
/// realize. The tail never calls these: it reads realized elements through
/// ``IndexedChildSource/availableChild(at:)`` and records an
/// ``IndexedChildRealizationRequest`` for the rest.
///
/// Realizing an element publishes it to the source, so a later
/// `availableChild(at:)` for the same index answers it without the head.
///
/// The realizer is the `Sendable` face a resolved tree carries. A source whose
/// elements evaluate authored content keeps that work in a
/// ``SessionIndexedChildRealizer`` confined to its session and exposes it
/// through ``ConfinedIndexedChildRealizer``; `table` is the session's
/// ``ConfinedValueTable`` when the caller holds it.
package protocol IndexedChildRealizer: Sendable {
  func realizeChild(at index: Int, preferring table: ConfinedValueTable?)
    -> ResolvedNode
  func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
}

/// The session-confined half of an indexed source: the object that evaluates
/// row content against the live graph. Not `Sendable`; a resolved tree names
/// it through ``ConfinedIndexedChildRealizer``.
///
/// `table` is the session's table, passed on to nested sources it realizes
/// through.
package protocol SessionIndexedChildRealizer: AnyObject {
  func realizeChild(at index: Int, preferring table: ConfinedValueTable?) -> ResolvedNode
  func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
}

/// A ``SessionIndexedChildRealizer`` held in its session's
/// ``ConfinedValueTable``, named by a `Sendable` handle.
package struct ConfinedIndexedChildRealizer: IndexedChildRealizer {
  private let realizer: ConfinedValue<any SessionIndexedChildRealizer>

  /// Stores `realizer` in the table serving this scope. Call it on the
  /// session, when the source is built.
  package init(_ realizer: any SessionIndexedChildRealizer) {
    self.realizer = ConfinedValue(realizer)
  }

  /// The confined realizer, or `nil` off its session.
  package func sessionRealizer(
    preferring table: ConfinedValueTable? = nil
  ) -> (any SessionIndexedChildRealizer)? {
    realizer.value(preferring: table)
  }

  package func realizeChild(at index: Int, preferring table: ConfinedValueTable?)
    -> ResolvedNode
  {
    guard let realizer = sessionRealizer(preferring: table) else {
      preconditionFailure("An indexed element was realized off its session.")
    }
    return realizer.realizeChild(at: index, preferring: table)
  }

  package func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
  {
    guard let realizer = sessionRealizer(preferring: table) else {
      preconditionFailure("An indexed element was realized off its session.")
    }
    return realizer.realizeChildElements(at: index, preferring: table)
  }
}

package enum IndexedChildRealizationKind: Hashable, Sendable {
  /// The element as one node (`IndexedChildSource.child(at:)`).
  case child
  /// The stack cells the element contributes
  /// (`IndexedChildSource.childElements(at:)`).
  case elements
}

/// One indexed element the tail needs and the head has not realized.
package struct IndexedChildRealizationRequest: Sendable {
  package var realizer: any IndexedChildRealizer
  package var sourceIdentity: Identity
  package var index: Int
  package var kind: IndexedChildRealizationKind

  package init(
    realizer: any IndexedChildRealizer,
    sourceIdentity: Identity,
    index: Int,
    kind: IndexedChildRealizationKind
  ) {
    self.realizer = realizer
    self.sourceIdentity = sourceIdentity
    self.index = index
    self.kind = kind
  }

  fileprivate var key: IndexedRequestKey {
    .init(sourceIdentity: sourceIdentity, index: index, kind: kind)
  }
}

/// Layout-dependent content the tail needs at concrete geometry.
package struct LayoutDependentContentRealizationRequest: Sendable {
  package var handle: LayoutDependentContentHandle
  package var context: LayoutRealizationContext

  package init(handle: LayoutDependentContentHandle, context: LayoutRealizationContext) {
    self.handle = handle
    self.context = context
  }
}

private struct IndexedRequestKey: Hashable {
  var sourceIdentity: Identity
  var index: Int
  var kind: IndexedChildRealizationKind
}

/// The realization requests one layout pass recorded, deduplicated and in
/// first-request order.
package struct LayoutRealizationRequests: Sendable {
  package private(set) var indexedChildren: [IndexedChildRealizationRequest] = []
  package private(set) var layoutDependentContent: [LayoutDependentContentRealizationRequest] =
    []
  private var indexedKeys: Set<IndexedRequestKey> = []
  private var layoutSignatures: [LayoutDependentContentSignature] = []

  package init() {}

  package var isEmpty: Bool {
    indexedChildren.isEmpty && layoutDependentContent.isEmpty
  }

  package var count: Int {
    indexedChildren.count + layoutDependentContent.count
  }

  /// The requested sources and boundaries, for diagnostics.
  package var summary: String {
    let indexed = indexedChildren.prefix(4).map { "\($0.sourceIdentity)[\($0.index)]" }
    let content = layoutDependentContent.prefix(4).map { "\($0.context.boundaryIdentity)" }
    return "\(count) requests: " + (indexed + content).joined(separator: ", ")
  }

  package mutating func append(_ request: IndexedChildRealizationRequest) {
    guard indexedKeys.insert(request.key).inserted else {
      return
    }
    indexedChildren.append(request)
  }

  package mutating func append(_ request: LayoutDependentContentRealizationRequest) {
    let signature = LayoutDependentContentSignature(request.context)
    guard !layoutSignatures.contains(signature) else {
      return
    }
    layoutSignatures.append(signature)
    layoutDependentContent.append(request)
  }

  /// Realizes every request on the frame head. Indexed elements publish to
  /// their sources; layout-dependent content comes back as realizations to
  /// seed into the next pass.
  package func fulfill(
    using table: LayoutDependentContentTable?,
    confinedValues: ConfinedValueTable? = nil
  ) -> [LayoutDependentContentRealization] {
    for request in indexedChildren {
      switch request.kind {
      case .child:
        _ = request.realizer.realizeChild(at: request.index, preferring: confinedValues)
      case .elements:
        _ = request.realizer.realizeChildElements(
          at: request.index,
          preferring: confinedValues
        )
      }
    }
    return layoutDependentContent.map { request in
      LayoutDependentContentRealization(
        signature: LayoutDependentContentSignature(request.context),
        children: table?.realize(request.handle, in: request.context) ?? []
      )
    }
  }
}

extension IndexedChildSource {
  /// The element as one node, realizing it first when only the head can.
  /// For session callers outside the frame tail (row interaction, worker
  /// snapshots). Pass the session's table: the session can run on any
  /// thread, so no thread-local lookup reliably finds it.
  package func realizingChild(
    at index: Int,
    preferring table: ConfinedValueTable?
  ) -> ResolvedNode {
    if let realizer = indexedChildRealizer {
      return realizer.realizeChild(at: index, preferring: table)
    }
    return child(at: index)
  }

  /// The element's stack cells, realizing them first when only the head can.
  package func realizingChildElements(
    at index: Int,
    preferring table: ConfinedValueTable?
  ) -> [ResolvedNode] {
    if let realizer = indexedChildRealizer {
      return realizer.realizeChildElements(at: index, preferring: table)
    }
    return childElements(at: index)
  }
}

/// The elements a live indexed source has realized, published for layout.
///
/// The frame head writes (it realizes elements on the main actor); layout
/// reads, possibly from the frame-tail worker. That makes this state shared
/// between two isolation domains by design, so it sits behind a `Mutex`
/// rather than the source's actor isolation. It holds values only: realized
/// nodes and the table column widths the current pass applied.
package final class IndexedElementStore: Sendable {
  private struct State {
    var children: [Int: ResolvedNode] = [:]
    var elements: [Int: [ResolvedNode]] = [:]
    /// Widths the hosted table's current measurement applied, if any.
    var tableColumnWidths: [Int]?
    /// `children` re-framed at `tableColumnWidths`, built on demand.
    var widenedChildren: [Int: ResolvedNode] = [:]
  }

  private let state = Mutex(State())

  package init() {}

  /// The realized child, re-framed at the applied table widths if any.
  package func child(at index: Int) -> ResolvedNode? {
    state.withLock { state in
      guard let child = state.children[index] else {
        return nil
      }
      guard let widths = state.tableColumnWidths else {
        return child
      }
      if let widened = state.widenedChildren[index] {
        return widened
      }
      let widened = applyingHostedTableColumnWidths(widths, to: child)
      state.widenedChildren[index] = widened
      return widened
    }
  }

  /// The realized child as realized, ignoring applied table widths.
  package func rawChild(at index: Int) -> ResolvedNode? {
    state.withLock { $0.children[index] }
  }

  package func elements(at index: Int) -> [ResolvedNode]? {
    state.withLock { $0.elements[index] }
  }

  package func publishChild(_ child: ResolvedNode, at index: Int) {
    state.withLock { $0.children[index] = child }
  }

  package func publishElements(_ elements: [ResolvedNode], at index: Int) {
    state.withLock { $0.elements[index] = elements }
  }

  /// Rows read back at their own widths until the next application.
  package func beginTableColumnDiscovery() {
    state.withLock {
      $0.tableColumnWidths = nil
      $0.widenedChildren.removeAll(keepingCapacity: true)
    }
  }

  package func applyTableColumnWidths(_ widths: [Int]) {
    state.withLock {
      $0.tableColumnWidths = widths
      $0.widenedChildren.removeAll(keepingCapacity: true)
    }
  }
}

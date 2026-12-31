import SwiftTUICore

/// The rows of a `ForEach` whose elements do not make one row each: the content
/// of each element declares `rowsPerElement` views, and each of them is a row.
///
/// An element resolves as a whole. The first of its rows that layout asks for
/// realizes the element.
struct ElementRowSource<Data, ID, Content>: IndexedChildSource
where Data: RandomAccessCollection, ID: Hashable & Sendable, Content: View {
  private let elements: ForEachIndexedChildSource<Data, ID, Content>
  private let rowsPerElement: Int
  let count: Int
  let measurementSignature: IndexedChildMeasurementSignature

  init(elements: ForEachIndexedChildSource<Data, ID, Content>, rowsPerElement: Int) {
    self.elements = elements
    self.rowsPerElement = rowsPerElement
    count = elements.count * rowsPerElement
    measurementSignature = .init(joining: [
      elements.measurementSignature, .init(elementPaths: ["\(rowsPerElement) rows"]),
    ])
  }

  var identityRoot: Identity { elements.identityRoot }
  var duplicateEntityIssues: [RuntimeIssue] { elements.duplicateEntityIssues }
  var tableColumnWidthRetention: TableColumnWidthRetention? { elements.tableColumnWidthRetention }

  private func address(_ index: Int) -> (element: Int, row: Int) {
    (index / rowsPerElement, index % rowsPerElement)
  }

  func child(at index: Int) -> ResolvedNode {
    let element = address(index).element
    return row(at: index, of: elements.childElements(at: element)) {
      elements.child(at: element)
    } ?? elements.child(at: element)
  }

  var indexedChildRealizer: (any IndexedChildRealizer)? {
    elements.indexedChildRealizer == nil ? nil : self
  }

  func availableChild(at index: Int) -> ResolvedNode? {
    let element = address(index).element
    guard let views = elements.availableChildElements(at: element) else { return nil }
    return row(at: index, of: views) { elements.availableChild(at: element) }
  }

  func availableChildElements(at index: Int) -> [ResolvedNode]? {
    availableChild(at: index).map { [$0] }
  }

  /// The row at `index` among the views of its element. `whole` gives the
  /// element as one node.
  private func row(
    at index: Int,
    of views: [ResolvedNode],
    whole: () -> ResolvedNode?
  ) -> ResolvedNode? {
    let row = address(index).row
    if views.count == rowsPerElement { return views[row] }
    // The type of the content counted views that did not resolve. The rows
    // have their places by then, so the first one takes what the element has.
    return row == 0
      ? whole()
      : ResolvedNode(identity: elementIdentity(at: index), kind: .view(.emptyView))
  }

  /// The first row stands at the identity of its element, where a scroll
  /// command to the element's ID finds it.
  func elementIdentity(at index: Int) -> Identity {
    let (element, row) = address(index)
    let identity = elements.elementIdentity(at: element)
    return row == 0 ? identity : identity.child(.indexed("ForEachElementRow", index: row))
  }

  func elementSelectionTag(at index: Int) -> SelectionTag? {
    elements.elementSelectionTag(at: address(index).element)
  }

  func elementIndex(forSelectionTag tag: SelectionTag) -> Int? {
    guard count > 0 else { return nil }
    return elements.elementIndex(forSelectionTag: tag).map { $0 * rowsPerElement }
  }
}

extension ElementRowSource: CollectionRowSource {
  var rowTagDeclaration: RowTagDeclaration { elements.rowTagDeclaration }

  func rowTags(at index: Int) -> [SelectionTag] {
    let (element, row) = address(index)
    return elements.rowTags(at: element, row: row)
  }

  func rowsOfElement(at index: Int) -> Range<Int> {
    let first = address(index).element * rowsPerElement
    return first..<(first + rowsPerElement)
  }

  func rowValueIndex<Value: Hashable & Sendable>(
    of valueType: Value.Type
  ) -> RowValueIndex<Value>? {
    elements.rowValueIndex(of: valueType)
  }
}

extension ElementRowSource: IndexedChildRealizer {
  func realizeChild(at index: Int, preferring table: ConfinedValueTable?) -> ResolvedNode {
    let element = address(index).element
    let views = elements.realizingChildElements(at: element, preferring: table)
    let whole = { elements.realizingChild(at: element, preferring: table) }
    return row(at: index, of: views, whole: whole) ?? whole()
  }

  func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
  {
    [realizeChild(at: index, preferring: table)]
  }
}

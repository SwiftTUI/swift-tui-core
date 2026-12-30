/// `Binding` projects a mutable collection as a collection of element
/// bindings, matching SwiftUI's conditional conformances.
///
/// The conformances are session-isolated — `wrappedValue` access is confined
/// to the owning session's isolation domain, so positional reads and writes
/// are too; body code and every framework closure that could iterate a binding
/// run on that session.
///
/// Positional element bindings are index-denominated, SwiftUI's exact
/// semantics including its sharp edge: a retained element binding addresses
/// whatever occupies that position later. The collection-binding `ForEach`
/// initializers remain the identity-safe idiom — their row bindings relocate
/// by ID and drop writes whose element is gone.
///
/// An element binding's source token derives from this binding's, keyed by
/// an `Int` position such as an array's; another index type leaves the
/// element binding without one.
extension Binding: Sequence where Value: MutableCollection {
  public typealias Element = Binding<Value.Element>
  public typealias Iterator = IndexingIterator<Binding<Value>>
}

extension Binding: Collection where Value: MutableCollection {
  public typealias Index = Value.Index
  public typealias Indices = Value.Indices

  public var startIndex: Value.Index {
    wrappedValue.startIndex
  }

  public var endIndex: Value.Index {
    wrappedValue.endIndex
  }

  public var indices: Value.Indices {
    wrappedValue.indices
  }

  public func index(after position: Value.Index) -> Value.Index {
    wrappedValue.index(after: position)
  }

  public subscript(position: Value.Index) -> Binding<Value.Element> {
    var projected = Binding<Value.Element>(
      mainActorGet: { wrappedValue[position] },
      set: { wrappedValue[position] = $0 }
    )
    // Mirror the member projection: the stored transaction rides the element
    // binding, and writes funnel through this binding's setter either way.
    projected.transaction = transaction
    if let offset = position as? Int {
      projected.deriveElementIdentity(from: self, key: BindingPositionKey(position: offset))
    }
    return projected
  }
}

extension Binding: BidirectionalCollection
where Value: MutableCollection & BidirectionalCollection {
  public func index(before position: Value.Index) -> Value.Index {
    wrappedValue.index(before: position)
  }
}

extension Binding: RandomAccessCollection
where Value: MutableCollection & RandomAccessCollection {}

/// The key of a positional element binding's source within its collection
/// binding's.
private struct BindingPositionKey: Hashable, Sendable {
  let position: Int
}

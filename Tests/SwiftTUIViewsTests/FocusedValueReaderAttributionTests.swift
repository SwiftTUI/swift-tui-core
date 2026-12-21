import Testing

@testable import SwiftTUICore
@testable import SwiftTUIViews

/// The graph's reverse index must identify exactly the readers affected by
/// changes to a focused value, even when the previous read returned nil.
@MainActor
struct FocusedValueReaderAttributionTests {

  @Test("focused bindings remain outside the environment reuse snapshot")
  func stableBindingSnapshot() {
    var first = EnvironmentValues()
    first.focusedValues[AttributionFocusedNumberKey.self] = .constant(42)
    var second = EnvironmentValues()
    second.focusedValues[AttributionFocusedNumberKey.self] = .constant(42)
    let left = first.applying(to: .init())
    let right = second.applying(to: .init())
    #expect(left == right)
    #expect(left.typedDiff(from: right).changedTypedKeys.isEmpty)
  }

  private func resolvedGraph<V: View>(for view: V) -> ViewGraph {
    let graph = ViewGraph()
    graph.beginFrame()
    var context = ResolveContext(
      identity: testIdentity("Root"),
      environmentValues: .init(),
      applyEnvironmentValues: true
    )
    context.viewGraph = graph
    _ = Resolver().resolve(view, in: context)
    return graph
  }

  private func focusedValuesDependents<V: View>(for view: V) -> Set<Identity> {
    var next = FocusedValues()
    next.attributionFocusedTitle = "published"
    next.attributionFocusedNumber = .constant(42)
    return resolvedGraph(for: view).environmentDependentIdentities(
      for: next.changedDependencies(from: .init()))
  }

  private func covers(_ dependents: Set<Identity>, _ root: Identity) -> Bool {
    dependents.contains { $0 == root || $0.isDescendant(of: root) }
  }

  @Test("a @FocusedValue read attributes to the reader, sparing a static sibling")
  func focusedValueReadAttributesToReaderOnly() {
    let dependents = focusedValuesDependents(for: FocusedTitleReaderProbe())

    #expect(
      covers(dependents, testIdentity("FocusedValueProbe", "Reader")),
      "the @FocusedValue reader must be recorded as a focused-values dependent"
    )
    #expect(
      !covers(dependents, testIdentity("FocusedValueProbe", "Sibling")),
      "a static sibling that never reads a focused value must not be invalidated"
    )
  }

  @Test("a @FocusedBinding read attributes to the reader, sparing a static sibling")
  func focusedBindingReadAttributesToReaderOnly() {
    let dependents = focusedValuesDependents(for: FocusedNumberReaderProbe())

    #expect(
      covers(dependents, testIdentity("FocusedBindingProbe", "Reader")),
      "the @FocusedBinding reader must be recorded as a focused-values dependent"
    )
    #expect(
      !covers(dependents, testIdentity("FocusedBindingProbe", "Sibling")),
      "a static sibling that never reads a focused binding must not be invalidated"
    )
  }

  @Test("Missing, removed and computed focused values use separate, namespaced keys")
  func attributedKeyPaths() {
    let graph = resolvedGraph(
      for: VStack {
        FocusedTitleReader().id(testIdentity("title"))
        FocusedNumberReader().id(testIdentity("number"))
        FocusedDerivedReader().id(testIdentity("both"))
        FocusedSnapshotReader().id(testIdentity("all"))
        EnvironmentTitleReader().id(testIdentity("environment"))
      }
    )
    var title = FocusedValues()
    title.attributionFocusedTitle = "new"
    var number = FocusedValues()
    number.attributionFocusedNumber = .constant(42)
    let added = title.changedDependencies(from: .init())
    let removed = FocusedValues().changedDependencies(from: number)
    let titleReaders = graph.environmentDependentIdentities(for: added)
    let numberReaders = graph.environmentDependentIdentities(for: removed)
    #expect(covers(titleReaders, testIdentity("title")))
    #expect(!covers(titleReaders, testIdentity("number")))
    #expect(covers(numberReaders, testIdentity("number")))
    #expect(!covers(numberReaders, testIdentity("title")))
    for readers in [titleReaders, numberReaders] {
      #expect(covers(readers, testIdentity("both")))
      #expect(covers(readers, testIdentity("all")))
      #expect(!covers(readers, testIdentity("environment")))
    }
    var unrelated = FocusedValues()
    unrelated.attributionOpaque = .init(value: 1)
    let others = graph.environmentDependentIdentities(
      for: unrelated.changedDependencies(from: .init()))
    #expect(covers(others, testIdentity("all")))
    #expect(!covers(others, testIdentity("both")))
    let ambient = graph.environmentDependentIdentities(
      for: ObjectIdentifier(AttributionFocusedTitleKey.self))
    #expect(covers(ambient, testIdentity("environment")))
    #expect(!covers(ambient, testIdentity("title")))
  }

  @Test("Subclass keys remain distinct when accessed through a base metatype")
  func dynamicFocusedKeys() {
    class BaseKey: FocusedValueKey { typealias Value = String }
    final class FirstKey: BaseKey {}
    final class SecondKey: BaseKey {}
    let first: BaseKey.Type = FirstKey.self
    let second: BaseKey.Type = SecondKey.self
    var values = FocusedValues()
    values[first] = "first"
    values[second] = "second"
    #expect(values[FirstKey.self] == "first")
    #expect(values[SecondKey.self] == "second")
    values[FirstKey.self] = nil
    #expect(values[first] == nil)
    #expect(values[second] == "second")
  }

  @Test("A new opaque payload at the same publisher still invalidates its readers")
  func opaquePayloadChanges() {
    let graph = resolvedGraph(for: FocusedOpaqueReader().id(testIdentity("opaque")))
    let publisher = testIdentity("publisher")
    var first = FocusedValues()
    first.attributionOpaque = .init(value: 1)
    var second = FocusedValues()
    second.attributionOpaque = .init(value: 2)
    let changed = second.attributed(to: publisher).changedDependencies(
      from: first.attributed(to: publisher))
    #expect(covers(graph.environmentDependentIdentities(for: changed), testIdentity("opaque")))
  }

  @Test("a tree with no focused-value readers records no focused-values dependents")
  func noReaderRecordsNoDependents() {
    let dependents = focusedValuesDependents(for: StaticOnlyProbe())

    #expect(
      dependents.isEmpty,
      "with no reader, the pure-value path invalidates nothing — there is nothing to update"
    )
  }
}

private enum AttributionFocusedTitleKey: FocusedValueKey, EnvironmentKey {
  typealias Value = String
  static let defaultValue = "ambient"
}

private enum AttributionFocusedNumberKey: FocusedValueKey {
  typealias Value = Binding<Int>
}

extension FocusedValues {
  fileprivate var attributionFocusedTitle: String? {
    get { self[AttributionFocusedTitleKey.self] }
    set { self[AttributionFocusedTitleKey.self] = newValue }
  }

  fileprivate var attributionFocusedNumber: Binding<Int>? {
    get { self[AttributionFocusedNumberKey.self] }
    set { self[AttributionFocusedNumberKey.self] = newValue }
  }
}

private struct FocusedTitleReaderProbe: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("static")
        .id(testIdentity("FocusedValueProbe", "Sibling"))
      FocusedTitleReader()
        .id(testIdentity("FocusedValueProbe", "Reader"))
    }
  }
}

private struct FocusedTitleReader: View {
  @FocusedValue(\.attributionFocusedTitle) private var title

  var body: some View {
    Text("title: \(title ?? "none")")
  }
}

private struct FocusedNumberReaderProbe: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("static")
        .id(testIdentity("FocusedBindingProbe", "Sibling"))
      FocusedNumberReader()
        .id(testIdentity("FocusedBindingProbe", "Reader"))
    }
  }
}

private struct FocusedNumberReader: View {
  @FocusedBinding(\.attributionFocusedNumber) private var number

  var body: some View {
    Text("number: \(number ?? -1)")
  }
}

private struct StaticOnlyProbe: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("one")
        .id(testIdentity("StaticOnlyProbe", "One"))
      Text("two")
        .id(testIdentity("StaticOnlyProbe", "Two"))
    }
  }
}

private struct AttributionOpaqueValue: Sendable {
  let value: Int
}

private enum AttributionOpaqueKey: FocusedValueKey {
  typealias Value = AttributionOpaqueValue
}

extension FocusedValues {
  fileprivate var attributionOpaque: AttributionOpaqueValue? {
    get { self[AttributionOpaqueKey.self] }
    set { self[AttributionOpaqueKey.self] = newValue }
  }

  fileprivate var attributionDerived: String? {
    let title = attributionFocusedTitle
    let number = attributionFocusedNumber
    return number == nil ? title : "number"
  }

  fileprivate var attributionSnapshot: Self? { self }
}

extension EnvironmentValues {
  fileprivate var attributionTitle: String { self[AttributionFocusedTitleKey.self] }
}

private struct EnvironmentTitleReader: View {
  @Environment(\.attributionTitle) private var title
  var body: some View { Text(title) }
}

private struct FocusedDerivedReader: View {
  @FocusedValue(\.attributionDerived) private var derived
  var body: some View { Text(derived ?? "-") }
}

private struct FocusedSnapshotReader: View {
  @FocusedValue(\.attributionSnapshot) private var snapshot
  var body: some View { Text(snapshot == nil ? "none" : "snapshot") }
}

private struct FocusedOpaqueReader: View {
  @FocusedValue(\.attributionOpaque) private var payload
  var body: some View { Text("\(payload?.value ?? 0)") }
}

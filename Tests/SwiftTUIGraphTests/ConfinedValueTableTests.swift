import Testing

@testable import SwiftTUIGraph

/// The session-confined table behind `Sendable` carriers: a handle
/// names a value only in the table that issued it, and the entry dies with
/// the last copy of the handle.
@Suite("Confined value table")
struct ConfinedValueTableTests {
  @Test("a value reads back only from the table that stored it")
  func valueReadsBackOnlyFromItsTable() {
    let owner = ConfinedValueTable()
    let other = ConfinedValueTable()
    let value = ConfinedValue([1, 2, 3], in: owner)

    #expect(value.value(preferring: owner) == [1, 2, 3])
    #expect(other.value(for: owner.insert(0)) == nil)
    #expect(!other.owns(owner.insert(0)))
  }

  @Test("an entry is dropped once its last handle dies")
  func entryDiesWithItsHandle() {
    let table = ConfinedValueTable()
    do {
      let value = ConfinedValue("kept", in: table)
      let copy = value
      #expect(table.count == 1)
      #expect(copy.isSameValue(as: value))
    }
    #expect(table.count == 0)
  }

  @Test("an action runs the stored closure on its own table")
  func actionRunsStoredClosure() {
    let table = ConfinedValueTable()
    var calls = 0
    let action = ConfinedAction(perform: { calls += 1 }, in: table)

    action(preferring: table)
    action.plainAction(preferring: table)?()
    #expect(calls == 2)
  }

  @Test("the bound registry's table serves values made outside a node evaluation")
  func boundRegistryServesCurrentTable() {
    let registry = LiveViewGraphRegistry()
    let value = LiveViewGraphRegistry.withBound(registry) {
      ConfinedValue("bound")
    }
    #expect(registry.confinedValues.count == 1)
    #expect(value.value(preferring: registry.confinedValues) == "bound")
  }
}

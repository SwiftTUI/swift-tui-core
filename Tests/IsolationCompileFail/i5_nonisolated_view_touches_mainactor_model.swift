// ITEM: 5
// ISOLATION: nonisolated
// EXPECT-ERROR: main actor-isolated property 'count' can not be mutated from a nonisolated context
// A nonisolated view's Button action does not inherit @MainActor.
import SwiftTUIRuntime

@MainActor final class CounterModel { var count = 0 }

struct Bad: View {
  let model: CounterModel
  var body: some View {
    Button("inc") { model.count += 1 }
  }
}

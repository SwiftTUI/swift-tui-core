// ITEM: 1
// ISOLATION: nonisolated
// EXPECT-ERROR: crosses into main actor-isolated code
// A @MainActor type may not conform to the nonisolated View protocol with a plain conformance.
import SwiftTUIRuntime

@MainActor final class Model { var n = 0 }

@MainActor struct Inferred: View {
  let model: Model
  var body: some View { Text("\(model.n)") }
}

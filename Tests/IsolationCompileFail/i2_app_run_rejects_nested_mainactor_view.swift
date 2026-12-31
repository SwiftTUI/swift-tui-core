// ITEM: 2
// ISOLATION: MainActor
// EXPECT-ERROR: main actor-isolated conformance of 'MainLeaf' to 'View' cannot be used in nonisolated context
// An app that can run on another executor rejects a @MainActor view, also three levels deep.
import SwiftTUIRuntime

struct MainLeaf: View {
  var body: some View { Text("main") }
}

nonisolated struct L1<C: View>: View {
  let c: C
  var body: some View { VStack { c } }
}

nonisolated struct L2<C: View>: View {
  let c: C
  var body: some View { L1(c: c) }
}

nonisolated struct BadApp: App, SendableMetatype {
  var body: some Scene {
    WindowGroup { L2(c: L1(c: MainLeaf())) }
  }
}

nonisolated func launch() async throws {
  try await BadApp.run(on: DedicatedThreadExecutor(name: "app"))
}

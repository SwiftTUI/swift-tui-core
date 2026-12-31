// ITEM: 2
// ISOLATION: MainActor
// EXPECT-ERROR: main actor-isolated conformance of 'BadApp' to 'App' cannot satisfy conformance requirement for a 'Sendable' type parameter
// An app that takes the module's MainActor isolation cannot run on another executor.
import SwiftTUIRuntime

struct MainLeaf: View {
  var body: some View { Text("main") }
}

struct BadApp: App, SendableMetatype {
  var body: some Scene {
    WindowGroup { MainLeaf() }
  }
}

nonisolated func launch() async throws {
  try await BadApp.run(on: DedicatedThreadExecutor(name: "app"))
}

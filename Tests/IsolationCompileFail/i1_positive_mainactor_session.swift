// ITEM: 1
// ISOLATION: MainActor
// EXPECT-COMPILES
// Module-default-MainActor views get isolated conformances and run under a MainActor session.
import SwiftTUIRuntime

func makeTransport() -> StreamTransport {
  StreamTransport.makeStream(
    initialSize: CellSize(width: 10, height: 2), capabilities: .previewASCII,
    write: { _ in }
  ).transport
}

struct PlainLeaf: View {
  var body: some View { Text("plain") }
}

struct MainLeaf: View {
  var body: some View { Text("main") }
}

@MainActor func runOnMain() async throws {
  let session = TerminalSession { WindowGroup { MainLeaf() } }
  _ = try await session.run(on: makeTransport())
}

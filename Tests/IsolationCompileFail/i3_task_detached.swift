// ITEM: 3
// ISOLATION: nonisolated
// EXPECT-ERROR: risks causing data races
// A session created on an actor cannot move into Task.detached.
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

actor Host {
  func go() {
    let session = TerminalSession { WindowGroup { PlainLeaf() } }
    Task.detached { _ = try? await session.run(on: makeTransport()) }
  }
}

// ITEM: 3
// ISOLATION: nonisolated
// EXPECT-ERROR: sending 'session' risks causing data races
// A session that ran on an actor cannot then be sent to another actor.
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

actor Other {
  func adopt(_ session: sending TerminalSession) {}
}

actor Host {
  func go(other: Other) async {
    let session = TerminalSession { WindowGroup { PlainLeaf() } }
    _ = try? await session.run(on: makeTransport())
    await other.adopt(session)
  }
}

// ITEM: 4
// ISOLATION: nonisolated
// EXPECT-COMPILES
// Control: a session built in a nonisolated context from nonisolated views may be moved.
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

@concurrent
func runElsewhere(_ session: sending TerminalSession) async {
  _ = try? await session.run(on: makeTransport())
}

@concurrent
func move() async {
  let session = TerminalSession { WindowGroup { PlainLeaf() } }
  await runElsewhere(session)
}

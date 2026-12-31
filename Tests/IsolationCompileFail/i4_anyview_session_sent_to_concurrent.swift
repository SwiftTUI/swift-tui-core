// ITEM: 4
// ISOLATION: MainActor
// EXPECT-ERROR: risks causing data races
// AnyView does not launder the isolated conformance.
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

@concurrent
func runElsewhere(_ session: sending TerminalSession) async {
  _ = try? await session.run(on: makeTransport())
}

func escape() async {
  let session = TerminalSession { WindowGroup { AnyView(MainLeaf()) } }
  await runElsewhere(session)
}

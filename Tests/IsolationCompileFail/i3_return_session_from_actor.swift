// ITEM: 3
// ISOLATION: nonisolated
// EXPECT-ERROR: TerminalSession
// A non-Sendable session cannot be returned out of the actor that created it.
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
  func make() -> TerminalSession {
    TerminalSession { WindowGroup { PlainLeaf() } }
  }
}

func steal(_ host: Host) async {
  let session = await host.make()
  _ = session
}

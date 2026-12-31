// ITEM: 3
// ISOLATION: nonisolated
// EXPECT-ERROR: capture of 'session' with non-Sendable type 'TerminalSession' in a '@Sendable' closure
// A session cannot be captured by a @Sendable closure.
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

func runLater(_ body: @escaping @Sendable () async -> Void) {}

actor Host {
  func go() {
    let session = TerminalSession { WindowGroup { PlainLeaf() } }
    runLater { _ = try? await session.run(on: makeTransport()) }
  }
}

// ITEM: 5
// ISOLATION: nonisolated
// EXPECT-COMPILES
// Scene builder closures inherit the caller's isolation: a session's scene
// can be declared inside a custom actor.
import SwiftTUIRuntime

struct PlainLeaf: View {
  var body: some View { Text("plain") }
}

actor Host {
  var sessions = 0

  func make() {
    let session = TerminalSession { WindowGroup { Text("hi") } }
    let other = TerminalSession {
      WindowGroup("Main") { PlainLeaf() }
    }
    _ = (session, other)
    sessions += 2
  }
}

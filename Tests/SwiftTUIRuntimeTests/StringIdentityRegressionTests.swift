import Testing

@testable import SwiftTUICore
@_spi(Host) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@Suite
struct StringIdentityRegressionTests {
  @Test("A copy takes the identity shortcut, including inline and large UTF-8 strings")
  func sharedStorage() {
    for size in [0, 1, 8, 15, 16, 4096, 1 << 20] {
      let text = String(repeating: "x", count: size)
      var copy = text
      #expect(text.hasIdenticalStorage(to: copy))
      #expect(text.hasSameEditingBytes(as: copy))
      copy.append("y")
      #expect(!text.hasIdenticalStorage(to: copy))
      #expect(!text.hasSameEditingBytes(as: copy))
    }
  }

  @Test("A miss still compares exact UTF-8, including reordered combining marks")
  func distinctStorage() {
    let source = String(repeating: "👩‍🚀", count: 512)
    let rebuilt = String(decoding: Array(source.utf8), as: UTF8.self)
    #expect(!source.hasIdenticalStorage(to: rebuilt))
    #expect(source.hasSameEditingBytes(as: rebuilt))
    let a = source + "e\u{301}\u{327}"
    let b = source + "e\u{327}\u{301}"
    #expect(a == b)
    #expect(!a.hasIdenticalStorage(to: b))
    #expect(!a.hasSameEditingBytes(as: b))
    #expect(TextInputSource(a).change(to: TextInputSource(b)) != nil)
  }

  @Test("Unchanged editor snapshots and an append after a sparse stop")
  func editorChanges() throws {
    for size in [8, 4096, 65536] {
      let text = String(repeating: "a", count: size)
      let source = TextInputSource(text)
      #expect(source.change(to: source) == nil)
      let rebuilt = String(decoding: Array(text.utf8), as: UTF8.self)
      #expect(source.change(to: TextInputSource(rebuilt)) == nil)
      let change = try #require(source.change(to: TextInputSource(text + "z")))
      #expect(change.byte == size)
      #expect(change.removed.isEmpty)
      #expect(change.inserted == "z")
    }
  }

  @Test("A short wire component can match by storage or by bytes")
  func relativePath() {
    let parts = ["App", "Window", "Layout[0]", "VStack[2]", "content", "TextField", "Body[0]", "é"]
    let parent = Identity(components: parts)
    let node = HostWireFrameModel.WireAccessibilityNode(
      AccessibilityNode(
        identity: Identity(components: parts + ["control"]), parentIdentity: parent,
        rect: .zero, role: .button), focusedIdentity: nil)
    #expect(node.suffix(relativeTo: parent) == "/control")
    #expect(node.suffix(relativeTo: Identity(components: parts)) == "/control")
    let alternative = Identity(components: parts.dropLast() + ["e\u{301}"])
    #expect(node.suffix(relativeTo: alternative) == nil)
  }
}

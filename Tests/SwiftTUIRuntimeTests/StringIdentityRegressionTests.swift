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

  // Time the actual call sites with fixtures built outside the timed region.
  // A shared string should comfortably beat a separately allocated equal one
  // in the large cases. The smaller cases are recorded for comparison only.
  @Test("Shared snapshots and wire paths skip scans of long text")
  func comparisonCosts() {
    let inputs = ["a", "b", "c", "d"]
    for size in [8, 4096, 65536] {
      let texts = inputs.map { String(repeating: $0, count: size) }
      let original = texts.map { TextInputSource($0) }
      let shared = median("unchanged-\(size)", calls: 4096) { i in
        original[i].change(to: original[i]) == nil
      }
      if size == 65536 {
        let rebuilt = texts.map { TextInputSource(String(decoding: Array($0.utf8), as: UTF8.self)) }
        let scanned = median("rebuilt-\(size)", calls: 8) { i in
          original[i].change(to: rebuilt[i]) == nil
        }
        #expect(shared * 2 < scanned)
      } else if size == 4096 {
        let edited = texts.map { TextInputSource($0 + "z") }
        _ = median("append-\(size)", calls: 32) { i in
          original[i].change(to: edited[i])?.byte == size
        }
      }
    }

    for size in [8, 65536] {
      let paths = inputs.map {
        [
          "App", "Window", "Layout[0]", "VStack[2]", "content", "TextField", "Body[0]",
          String(repeating: $0, count: size),
        ]
      }
      let parents = paths.map { Identity(components: $0) }
      func nodes(for paths: [[String]]) -> [HostWireFrameModel.WireAccessibilityNode] {
        paths.enumerated().map { i, path in
          HostWireFrameModel.WireAccessibilityNode(
            AccessibilityNode(
              identity: Identity(components: path + ["control"]), parentIdentity: parents[i],
              rect: .zero, role: .button), focusedIdentity: nil)
        }
      }
      let original = nodes(for: paths)
      let shared = median("wire-depth8-\(size)", calls: 512) { i in
        original[i].suffix(relativeTo: parents[i]) == "/control"
      }
      if size == 65536 {
        let rebuilt = nodes(
          for: paths.map { path in
            path.map { String(decoding: Array($0.utf8), as: UTF8.self) }
          })
        let scanned = median("wire-depth8-rebuilt-\(size)", calls: 8) { i in
          rebuilt[i].suffix(relativeTo: parents[i]) == "/control"
        }
        #expect(shared * 2 < scanned)
      }
    }
  }

  @inline(never)
  private func median(_ name: String, calls: Int, operation: (Int) -> Bool) -> Duration {
    let clock = ContinuousClock()
    var samples = [Duration]()
    for _ in 0..<7 {
      var hits = 0
      let elapsed = clock.measure {
        for i in 0..<calls {
          if operation(i % 4) { hits += 1 }
        }
      }
      #expect(hits == calls)
      samples.append(elapsed / calls)
    }
    let result = samples.sorted()[samples.count / 2]
    print("String identity \(name) median per call \(result)")
    return result
  }
}

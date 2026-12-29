import Foundation
import Testing

@MainActor
@Suite
struct IdentityGuardTests {
  @Test("shared and platform sources keep identity path operations typed")
  func sourcesAvoidLegacyIdentityPaths() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()

    let sourceRoots = [
      "Sources", "Platforms/CLI/Sources", "Platforms/Embedding/Sources",
      "Platforms/WASI/Sources", "Platforms/WebHost/Sources",
    ]
    for path in sourceRoots {
      let root = packageRoot.appendingPathComponent(path)
      let files = try #require(
        FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
      var scanned = 0
      for case let url as URL in files where url.pathExtension == "swift" {
        let contents = try String(contentsOf: url, encoding: .utf8)
        scanned += 1
        for pattern in forbiddenIdentityPatterns(in: contents) {
          Issue.record("\(url.path) matched \(pattern)")
        }
      }
      #expect(scanned > 0, "No Swift files found in \(path)")
    }
  }

  @Test("the guard distinguishes decoding from rebuilding a projected identity")
  func roundTripDetection() {
    for source in [
      "Identity(\n  components: node.identity.components + [name])",
      ".init(components: Array(owner.components.dropFirst(2)))",
      "Identity(components: prefix + command.identity.components)",
      "public func child(_ component: String) -> Self",
    ] {
      #expect(!forbiddenIdentityPatterns(in: source).isEmpty)
    }
    #expect(forbiddenIdentityPatterns(in: "Identity(components: source.typedComponents)").isEmpty)
    #expect(forbiddenIdentityPatterns(in: "Identity(components: decodedStrings)").isEmpty)
    #expect(forbiddenIdentityPatterns(in: "self.init(components: try decode(.components))").isEmpty)
  }
}

private func forbiddenIdentityPatterns(in source: String) -> [String] {
  [
    #"Identity\s*\(\s*path\s*:"#,
    #"extension\s+Identity\s*:\s*ExpressibleByStringLiteral"#,
    #"func\s+child\s*\(\s*_\s+\w+\s*:\s*String\s*\)\s*->\s*(?:Self|Identity)\b"#,
    #"(?:\bIdentity|\bSelf|\.init)\s*\(\s*components\s*:[^)]*\w+\.components\b"#,
  ].filter { source.range(of: $0, options: .regularExpression) != nil }
}

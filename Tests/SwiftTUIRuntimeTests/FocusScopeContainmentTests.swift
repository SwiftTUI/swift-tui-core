import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct FocusScopeContainmentTests {
  @Test("child advances structural path and replacing identity preserves it")
  func replacingIdentityPreservesStructuralPath() {
    let root = ResolveContext(identity: testIdentity("Root"))
    let child = root.indexedChild(kind: .init(rawValue: "VStack"), index: 0)
    let replaced = child.replacingIdentity(with: testIdentity("custom"))

    #expect(child.identity == testIdentity("Root", "VStack[0]"))
    #expect(child.structuralPath.description == "Root/VStack[0]")
    #expect(replaced.identity == testIdentity("custom"))
    #expect(replaced.structuralPath == child.structuralPath)
  }

  @Test(".id changes runtime identity without moving structural path")
  func idModifierLeavesStructuralPathInPlace() {
    let context = ResolveContext(identity: testIdentity("Root"))
      .indexedChild(kind: .init(rawValue: "VStack"), index: 0)

    let resolved = resolveNode(Text("row").id("domain-id"), in: context)

    #expect(resolved.identity != context.identity)
    #expect(resolved.structuralPath == context.structuralPath)
    #expect(resolved.structuralPath.description == "Root/VStack[0]")
  }

  @Test(".id duplicate siblings get entity occurrences without identity-path churn")
  func duplicateIDModifierSiblingsGetEntityOccurrences() throws {
    let resolved = Resolver().resolve(
      VStack {
        Text("first").id("dup")
        Text("second").id("dup")
      },
      in: ResolveContext(identity: testIdentity("Root"))
    )

    #expect(resolved.children.map(\.entityIdentity?.occurrence) == [0, 1])
    #expect(
      resolved.children.map(\.identity) == [
        testIdentity("Root", "VStack[0]", "ID[\"dup\"]"),
        testIdentity("Root", "VStack[1]", "ID[\"dup\"]"),
      ])

    let issues = resolved.duplicateEntityIdentityRuntimeIssues()
    try #require(issues.count == 1)
    #expect(issues[0].typedCode == .Identity.duplicateEntity)
    #expect(issues[0].identity == testIdentity("Root", "VStack[1]", "ID[\"dup\"]"))
  }

  @Test("ForEach duplicate ids get deterministic entity occurrences")
  func duplicateForEachIDsGetEntityOccurrences() throws {
    let rows = ["dup", "dup"]
    let resolved = Resolver().resolve(
      VStack {
        ForEach(rows, id: \.self) { row in
          Text(row)
        }
      },
      in: ResolveContext(identity: testIdentity("Root"))
    )

    #expect(resolved.children.map(\.entityIdentity?.occurrence) == [0, 1])
    // Occurrence-qualified element identity: the second duplicate resolves
    // under a distinct identity so its subtree's nodes, registrations, and
    // state slots stay an independent lifetime (occurrence 0 is unchanged).
    #expect(
      resolved.children.map(\.identity) == [
        testIdentity("Root", "VStack[0]", "ID[\"dup\"]"),
        testIdentity("Root", "VStack[0]", "ID[\"dup\"#1]"),
      ])

    let issues = resolved.duplicateEntityIdentityRuntimeIssues()
    try #require(issues.count == 1)
    #expect(issues[0].typedCode == .Identity.duplicateEntity)
  }

  @Test("An open scope groups leaves without adding a focus stop")
  func openScope() throws {
    let bare = Text("inner").focusScope()
    #expect(extractFocusRegionsForTest(bare).isEmpty)
    let leaf = Text("inner").focusable().focusScope(containment: .open)
    let regions = extractFocusRegionsForTest(leaf)
    try #require(regions.count == 1)
    #expect(regions[0].scopePath.contains(testIdentity("scope-root")))
  }

  @Test("Sealing suppresses a focusable leaf and adds no focus stop")
  func sealedLeaf() {
    let leaf = Text("inner").focusable().focusScope(containment: .sealed)
    #expect(extractFocusRegionsForTest(leaf).isEmpty)
  }

  @Test("Sealing suppresses rich-text link regions")
  func sealedLink() {
    let text = Text("see \(Link("docs", destination: "https://example.com")) now")
      .focusScope(containment: .sealed)
    #expect(extractFocusRegionsForTest(text).isEmpty)
  }

  @Test("Sealing suppresses list rows")
  func sealedList() {
    let list = List(selection: .constant(0)) {
      Text("row 0").focusable(true).tag(0)
      Text("row 1").focusable(true).tag(1)
    }
    .focusScope(containment: .sealed)
    #expect(extractFocusRegionsForTest(list).isEmpty)
  }
}

@MainActor
private func extractFocusRegionsForTest<V: View>(_ view: V) -> [FocusRegion] {
  let artifacts = DefaultRenderer().render(
    view,
    context: .init(identity: testIdentity("scope-root")),
    proposal: .init(width: 20, height: 5)
  )
  return artifacts.semanticSnapshot.focusRegions
}

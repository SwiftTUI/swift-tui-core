import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite("Placement and navigation ownership", .serialized)
struct LateNavigationTests {
  private enum Order: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) {
      value += nextValue()
    }
  }

  private enum Sum: PreferenceKey {
    static let defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
  }

  private struct Item: Identifiable, Sendable { let id: Int }

  enum Form: CaseIterable, Sendable { case boolean, item, path }
  enum Placement: CaseIterable, Sendable { case eager, source, detail }

  private func stack(_ form: Form, _ placement: Placement, title: Bool = true) -> some View {
    NavigationStack(path: Binding<[Int]>.constant(form == .path ? [2] : [])) {
      if placement == .source {
        GeometryReader { _ in source(form, placement, title: title) }
      } else {
        source(form, placement, title: title)
      }
    }
  }

  private func source(_ form: Form, _ placement: Placement, title: Bool) -> some View {
    Text("Home").navigationTitle("Home title")
      .preference(key: Sum.self, value: 1)
      .preference(key: Order.self, value: ["root"])
      .navigationDestination(isPresented: .constant(form == .boolean)) {
        detail(placement, value: 2, title: title)
      }
      .navigationDestination(item: .constant(form == .item ? Item(id: 2) : nil)) { item in
        detail(placement, value: item.id, title: title)
      }
      .navigationDestination(for: Int.self) { value in
        detail(placement, value: value, title: title)
      }
  }

  @ViewBuilder
  private func detail(_ placement: Placement, value: Int, title: Bool) -> some View {
    if placement == .detail {
      GeometryReader { _ in detailBody(value, title: title) }
    } else {
      detailBody(value, title: title)
    }
  }

  private func detailBody(_ value: Int, title: Bool) -> some View {
    VStack {
      if title { Text("Info").navigationTitle("Inner") }
      Text("Detail \(value)")
        .preference(key: Sum.self, value: value)
        .preference(key: Order.self, value: ["detail"])
    }
  }

  @Test(
    "The first frame and resize agree across all three destination forms",
    arguments: Form.allCases, Placement.allCases)
  func visibleSurface(form: Form, placement: Placement) async throws {
    let renderer = DefaultRenderer()
    for (width, title) in [(40, true), (31, true), (32, false)] {
      let frame = await renderer.renderArtifactsAsync(
        stack(form, placement, title: title), context: .init(identity: testIdentity("LateStack")),
        proposal: .init(width: width, height: 10))
      let text = frame.rasterSurface.lines.joined()
      #expect(text.contains("Detail 2") && !text.contains("Home"))
      let values = frame.resolvedTree.preferenceValues
      #expect(values[Sum.self] == 3)
      #expect(values[Order.self] == ["root", "detail"])
      #expect(values[NavigationTitlePreferenceKey.self] == nil)
      #expect(values[NavigationDestinationDeclarationPreferenceKey.self].declarations.isEmpty)
      #expect(values[NavigationValueDestinationPreferenceKey.self].declarations.isEmpty)
      #expect(values[NavigationDestinationPopPreferenceKey.self].entries.count == 1)
      #expect(values[ToolbarItemsPreferenceKey.self].map(\.title) == (title ? ["Inner"] : []))
      #expect(values[ToolbarItemsPreferenceKey.self].allSatisfy { !$0.isEnabled })
      let region = try #require(
        frame.semanticSnapshot.accessibilityNodes.first { $0.role == .region })
      #expect(region.label == (title ? "Inner" : "Navigation"))
      #expect(region.control?.customActions == ["Back"])
      #expect(
        !frame.diagnostics.runtime.issues.contains {
          $0.typedCode == .Navigation.missingValueDestination
            || $0.typedCode == .LatePreference.reconciliationLimitExceeded
        })
    }
  }

  @Test(
    "First typed builder wins across eager and realized siblings and chains",
    arguments: [0, 1, 2])
  func firstBuilder(_ placement: Int) {
    let frame = DefaultRenderer().render(
      NavigationStack(path: .constant([1, 2])) {
        VStack {
          if placement == 0 {
            Text("Root").navigationDestination(for: Int.self) { Text("First \($0)") }
              .navigationDestination(for: Int.self) { Text("Second \($0)") }
          } else if placement == 1 {
            GeometryReader { _ in
              Text("A").navigationDestination(for: Int.self) { Text("First \($0)") }
            }
            Text("B").navigationDestination(for: Int.self) { Text("Second \($0)") }
          } else {
            Text("A").navigationDestination(for: Int.self) { Text("First \($0)") }
            GeometryReader { _ in
              Text("B").navigationDestination(for: Int.self) { Text("Second \($0)") }
            }
          }
        }
      }, proposal: .init(width: 40, height: 10))
    #expect(frame.rasterSurface.lines.joined().contains("First 2"))
  }

  @Test("The nearest stack consumes late declarations and titles, even under a sibling toolbar")
  func nestedAndSiblingHosts() {
    let frame = DefaultRenderer().renderArtifacts(
      HStack {
        ToolbarView {
          NavigationStack {
            stack(.boolean, .source).navigationTitle("Outer")
          }
        }
        ToolbarView { stack(.path, .detail) }
      }, proposal: .init(width: 72, height: 12))
    let values = frame.resolvedTree.preferenceValues
    #expect(values[NavigationDestinationPopPreferenceKey.self].entries.count == 2)
    #expect(values[NavigationDestinationDeclarationPreferenceKey.self].declarations.isEmpty)
    #expect(values[NavigationValueDestinationPreferenceKey.self].declarations.isEmpty)
    #expect(values[ToolbarItemsPreferenceKey.self].isEmpty)
    #expect(values[Order.self] == ["root", "detail", "root", "detail"])
    let labels = frame.semanticSnapshot.accessibilityNodes.filter { $0.role == .region }.map(
      \.label)
    #expect(labels.contains("Outer"))
    #expect(labels.count { $0 == "Inner" } == 2)
    let text = frame.rasterSurface.lines.joined(separator: "\n")
    #expect(text.contains("Outer") && text.contains("Inner"), "\(text)")
  }

  @MainActor private final class Log {
    var observations: [[String]] = []
    var path = [2]
    var secondPath = [2]
  }

  @MainActor
  private struct LiveStack: @MainActor View {
    let log: Log
    @State private var path: [Int] = []
    @State private var revision = 0
    var body: some View {
      ToolbarView {
        NavigationStack(path: $path) {
          GeometryReader { _ in
            Button("Open") { path.append(1) }.navigationTitle("Home")
              .focusedSceneValue(\.lateNavigationLevel, 0)
              .preference(key: Order.self, value: ["root"])
              .navigationDestination(for: Int.self) { value in
                GeometryReader { _ in
                  VStack {
                    Button("Next \(value)") { path.append(value + 1) }
                    Button("Revise \(revision)") { revision += 1 }
                    EnvironmentReader(\.testNavigationTone) { Text($0) }
                    EnvironmentReader(\.testNavigationTone) { Text($0) }
                      .environment(\.testNavigationTone, "local")
                  }
                  .navigationTitle("Inner \(value)")
                  .focusedSceneValue(\.lateNavigationLevel, value)
                  .preference(key: Order.self, value: ["\(value)"])
                }
              }
              .environment(\.testNavigationTone, "registration")
          }
        }
        .environment(\.testNavigationTone, "stack")
        .onPreferenceChange(Order.self) { log.observations.append($0) }
      }
    }
  }

  @Test("Only the accepted late surface handles Back and Escape and publishes its title")
  func liveNavigation() throws {
    let log = Log()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("LiveLateStack"), size: .init(width: 60, height: 16)
    ) { LiveStack(log: log) }
    defer { h.shutdown() }
    try #require(h.frame.contains("Open"), "\(h.frame)")
    #expect(h.runLoop.currentFocusedValues.lateNavigationLevel == 0)
    try h.clickText("Open")
    try #require(h.frame.contains("Next 1"), "\(h.frame)")
    #expect(h.runLoop.currentFocusedValues.lateNavigationLevel == 1)
    #expect(h.frame.contains("Inner 1") && h.frame.contains("stack") && h.frame.contains("local"))
    #expect(!h.frame.contains("registration"))
    try h.clickText("Revise 0")
    #expect(h.frame.contains("Revise 1"))
    try h.clickText("Next 1")
    try #require(h.frame.contains("Next 2"), "\(h.frame)")
    #expect(h.runLoop.currentFocusedValues.lateNavigationLevel == 2)
    var remaining = 0
    try h.runLoop.renderPendingFramesSync(acquiredFrames: &remaining)
    #expect(remaining == 0)
    let region = try #require(
      h.runLoop.presentedSemanticSnapshot.accessibilityNodes.first {
        $0.role == .region && $0.label == "Inner 2"
      })
    let target = try #require(region.actionTarget)
    #expect(
      h.runLoop.handleAccessibilityAction(.init(target: target, action: .custom("Back")))
        == .accepted)
    try h.render()
    try #require(h.frame.contains("Next 1"), "\(h.frame)")
    #expect(h.runLoop.currentFocusedValues.lateNavigationLevel == 1)
    try h.pressKey(.init(.escape))
    #expect(h.frame.contains("Home") && h.frame.contains("Open"))
    #expect(h.runLoop.currentFocusedValues.lateNavigationLevel == 0)
    #expect(
      log.observations == [["root"], ["root", "1"], ["root", "1", "2"], ["root", "1"], ["root"]])
    #expect(h.runLoop.renderer.viewGraph.debugTeardownCoherenceViolation() == nil)
  }

  @MainActor
  private struct Removal: @MainActor View {
    let form: Form
    let late: Bool
    let log: Log
    @State private var declared = true
    @State private var flag = true
    @State private var item: Item? = Item(id: 2)
    @State private var path = [2]
    var body: some View {
      VStack {
        Button(declared ? "Remove" : "Restore") { declared.toggle() }
        Text("flag \(flag) item \(item?.id ?? -1) path \(path.count)")
        NavigationStack(path: form == .path ? $path : .constant([])) {
          if late {
            GeometryReader { _ in source }
          } else {
            source
          }
        }
        .onPreferenceChange(Order.self) { log.observations.append($0) }
      }
    }

    @ViewBuilder private var source: some View {
      if declared {
        let root = Text("Root").preference(key: Order.self, value: ["R"])
        switch form {
        case .boolean:
          root.navigationDestination(isPresented: $flag) { destination }
        case .item:
          root.navigationDestination(item: $item) { _ in destination }
        case .path:
          root.navigationDestination(for: Int.self) { _ in destination }
        }
      } else {
        Text("Missing").preference(key: Order.self, value: ["X"])
          .navigationDestination(isPresented: .constant(false)) { Text("Inactive") }
      }
    }

    private var destination: some View {
      Text("Detail").preference(key: Order.self, value: ["D"])
    }
  }

  @Test(
    "Removing a declaration is distinct from retiring its owner",
    arguments: Form.allCases, [false, true])
  func declarationLifetime(form: Form, late: Bool) throws {
    let log = Log()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("LateStackRemoval"), size: .init(width: 60, height: 16)
    ) { Removal(form: form, late: late, log: log) }
    defer { h.shutdown() }
    try #require(h.frame.contains("Detail"), "\(h.frame)")
    try h.clickText("Remove")
    #expect(h.frame.contains(form == .path ? "Missing" : "Detail"), "\(h.frame)")
    try h.clickText("Restore")
    #expect(h.frame.contains(form == .path ? "Detail" : "Root"), "\(h.frame)")
    switch form {
    case .boolean: #expect(h.frame.contains("flag false"))
    case .item: #expect(h.frame.contains("item -1"))
    case .path: #expect(h.frame.contains("path 1"))
    }
    let expected =
      form == .path ? [["R", "D"], ["X"], ["R", "D"]] : [["R", "D"], ["X", "D"], ["R"]]
    #expect(log.observations == expected)
  }

  @Test("Detached pop is still live and cannot pop again", arguments: [Form.boolean, Form.item])
  func detachedPop(form: Form) throws {
    let log = Log()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("DetachedPop"), size: .init(width: 60, height: 16)
    ) { Removal(form: form, late: true, log: log) }
    defer { h.shutdown() }
    try h.clickText("Remove")
    try #require(h.frame.contains("Detail"))
    let old = try #require(h.runLoop.renderer.topmostNavigationDestinationPopAction(along: []))
    try h.pressKey(.init(.escape))
    #expect(h.frame.contains("Missing"))
    #expect(h.runLoop.renderer.topmostNavigationDestinationPopAction(along: []) == nil)
    old()
    try h.clickText("Restore")
    #expect(h.frame.contains("Root"))
    #expect(log.observations == [["R", "D"], ["X", "D"], ["X"], ["R"]])
  }

  @Test("A stack inside a reader also consumes its own geometry declarations")
  func insideReader() {
    let renderer = DefaultRenderer()
    for width in [40, 56] {
      let frame = renderer.render(
        GeometryReader { proxy in
          ToolbarView {
            NavigationStack(path: .constant(Array(1...6))) {
              GeometryReader { _ in
                Text("Home").preference(key: Sum.self, value: 1)
                  .navigationDestination(for: Int.self) { value in
                    GeometryReader { _ in
                      Text("Detail \(value), width \(proxy.size.width)").navigationTitle(
                        "Page \(value)"
                      )
                      .preference(key: Sum.self, value: 1)
                    }
                  }
              }
            }
          }
        }, proposal: .init(width: width, height: 8))
      let text = frame.rasterSurface.lines.joined()
      #expect(text.contains("Detail 6, width \(width)") && text.contains("Page 6"), "\(text)")
      #expect(frame.resolvedTree.preferenceValues[Sum.self] == 7)
      #expect(
        !frame.diagnostics.runtime.issues.contains {
          $0.typedCode == .LatePreference.reconciliationLimitExceeded
        })
    }
  }

  @Test("A deep typed path through layout-dependent surfaces settles within the navigation limit")
  func deepRealizedPath() {
    let frame = DefaultRenderer().render(
      NavigationStack(path: .constant(Array(1...12))) {
        GeometryReader { _ in
          Text("Home").preference(key: Sum.self, value: 1)
            .navigationDestination(for: Int.self) { value in
              GeometryReader { _ in
                Text("Stack \(value)").preference(key: Sum.self, value: 1)
              }
            }
        }
      }, proposal: .init(width: 40, height: 10))
    #expect(frame.rasterSurface.lines.joined().contains("Stack 12"))
    #expect(frame.resolvedTree.preferenceValues[Sum.self] == 13)
    #expect(
      frame.resolvedTree.preferenceValues[NavigationDestinationPopPreferenceKey.self].entries.count
        == 12)
    #expect(
      !frame.diagnostics.runtime.issues.contains {
        $0.typedCode == .LatePreference.reconciliationLimitExceeded
      })
  }

  private struct LocalDetail: View {
    @State private var count = 0
    var body: some View {
      Button("Local \(count)") { count += 1 }
    }
  }

  private struct LocalStack: View {
    @State private var active = false
    @State private var revision = 0
    var body: some View {
      NavigationStack {
        GeometryReader { _ in
          Button("Start") { active = true }
            .navigationDestination(isPresented: $active) {
              VStack {
                LocalDetail()
                Button("Refresh \(revision)") { revision += 1 }
              }
            }
        }
      }
    }
  }

  @Test("Refreshing the late source retains state only for the same activation")
  func localState() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("LateLocalState"), size: .init(width: 60, height: 16)
    ) { LocalStack() }
    defer { h.shutdown() }
    try h.clickText("Start")
    try h.clickText("Local 0")
    try #require(h.frame.contains("Local 1"), "\(h.frame)")
    try h.clickText("Refresh 0")
    #expect(h.frame.contains("Refresh 1") && h.frame.contains("Local 1"), "\(h.frame)")
    try h.pressKey(.init(.escape))
    try h.clickText("Start")
    #expect(h.frame.contains("Local 0") && h.frame.contains("Refresh 1"), "\(h.frame)")
    #expect(h.runLoop.renderer.viewGraph.debugTeardownCoherenceViolation() == nil)
  }

  private func changingPath(_ log: Log, second: Bool, identified: Bool) -> some View {
    let binding = Binding<[Int]>(
      get: { second ? log.secondPath : log.path },
      set: { if second { log.secondPath = $0 } else { log.path = $0 } }
    )
    return NavigationStack(path: identified ? binding.withBindingSource(second) : binding) {
      GeometryReader { _ in
        Text("Home").navigationDestination(for: Int.self) { Text("Detail \($0)") }
      }
    }
  }

  @Test(
    "A dropped frame cannot replace the current pop action, and an old action cannot pop a replacement binding",
    arguments: [true, false]
  )
  func dropAndReplace(identified: Bool) async throws {
    let log = Log()
    let renderer = DefaultRenderer()
    let context = ResolveContext(identity: testIdentity("DropLatePath"))
    let proposal = ProposedSize(width: 30, height: 9)
    _ = renderer.render(
      changingPath(log, second: false, identified: identified), context: context, proposal: proposal
    )
    let old = try #require(renderer.topmostNavigationDestinationPopAction(along: []))
    let draft = renderer.prepareFrameHeadForCancellationTesting(
      changingPath(log, second: true, identified: identified), context: context, proposal: proposal)
    let discarded = await renderer.discardPreparedFrameTailForReconciliationTesting(
      draft,
      decision: .dropVisualOnly(eligibility: FrameDropEligibility(decision: .canDropVisualOnly)))
    #expect(discarded)
    old()
    #expect(log.path.isEmpty && log.secondPath == [2])
    log.path = [2]
    _ = renderer.render(
      changingPath(log, second: true, identified: identified), context: context, proposal: proposal)
    old()
    #expect(log.path == [2] && log.secondPath == [2])
    let current = try #require(renderer.topmostNavigationDestinationPopAction(along: []))
    current()
    #expect(log.secondPath.isEmpty)
  }
}

private enum TestNavigationToneKey: EnvironmentKey {
  static let defaultValue = "default"
}

extension EnvironmentValues {
  fileprivate var testNavigationTone: String {
    get { self[TestNavigationToneKey.self] }
    set { self[TestNavigationToneKey.self] = newValue }
  }
}

private enum LateNavigationLevel: FocusedValueKey { typealias Value = Int }

extension FocusedValues {
  fileprivate var lateNavigationLevel: Int? {
    get { self[LateNavigationLevel.self] }
    set { self[LateNavigationLevel.self] = newValue }
  }
}

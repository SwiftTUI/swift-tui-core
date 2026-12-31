import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresenterDefinedSurfaceTests {
  @Test func editorAndEnclosingSceneStayMountedAcrossReconfiguration() throws {
    let probe = EditorProbe()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("LivePresentation"), size: .init(width: 55, height: 18)
    ) { EditorScene(probe: probe) }
    defer { h.shutdown() }

    try h.clickText("Open file")
    try h.clickText("Edit draft")
    let focused = h.runLoop.focusTracker.currentFocusIdentity
    let initialTasks = h.activeTaskDescriptorCount
    #expect(initialTasks == 2)
    try h.clickText("Toggle paint")
    #expect(h.frame.contains("Draft 1"))
    #expect(h.runLoop.focusTracker.currentFocusIdentity != nil)
    try h.clickText("Expand")
    #expect(h.frame.contains("Draft 1"))
    #expect(!h.frame.contains("Open file"))
    #expect(h.activeTaskDescriptorCount == initialTasks)
    #expect(probe.editorAppeared == 1)
    try h.clickText("Confirm")
    #expect(h.frame.contains("Discard draft?"))
    try h.pressKey(.init(.escape))
    #expect(!h.frame.contains("Discard draft?"))
    #expect(h.frame.contains("Draft 1"))
    #expect(probe.dismissals == 0)
    try h.clickText("Shrink")
    #expect(h.frame.contains("Draft 1"))
    #expect(h.frame.contains("Opens 1"))
    #expect(probe.editorAppeared == 1)
    #expect(probe.baseAppeared == 1)
    #expect(focused != nil)
    try h.pressKey(.init(.escape))
    #expect(h.frame.contains("Opens 1"))
    #expect(!h.frame.contains("Draft 1"))
    #expect(probe.dismissals == 1)
    #expect(h.activeTaskDescriptorCount == 1)
  }

  @Test(arguments: SelectionSource.allCases)
  func replacementCannotBeDismissedByAnOutgoingEditor(_ source: SelectionSource) throws {
    let probe = EditorProbe()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("ReplaceEditor"), size: .init(width: 52, height: 16)
    ) { EditorScene(probe: probe, source: source) }
    defer { h.shutdown() }
    try h.clickText("Open file")
    try h.clickText("Edit draft")
    let change = try #require(probe.change)
    let old = try #require(probe.dismiss)
    change(.init(id: 1, name: "Renamed"))
    try h.render()
    #expect(h.frame.contains("Renamed"))
    #expect(h.frame.contains("Draft 1"))
    #expect(probe.dismissals == 0)
    change(.init(id: 2, name: "Second"))
    old()
    try h.render()
    #expect(h.frame.contains("Second"))
    #expect(h.frame.contains("Draft 0"))
    #expect(probe.dismissals == 1)
    old()
    try h.render()
    #expect(h.frame.contains("Second"))
    let current = try #require(probe.dismiss)
    current()
    try h.render()
    #expect(probe.dismissals == 2)
    #expect(!h.frame.contains("Second"))
    try h.clickText("Open file")
    old()
    try h.render()
    #expect(h.frame.contains("First Draft 0"))
    change(nil)
    try h.render()
    #expect(probe.dismissals == 3)
    try h.clickText("Open file")
    let remove = try #require(probe.remove)
    remove()
    try h.render()
    #expect(!h.frame.contains("First Draft"))
    #expect(probe.dismissals == 4)
  }

  @Test func viewportBackdropAndEmptySurfaceCellsHaveSeparatePaint() throws {
    func draw(_ backdrop: PresentationBackdrop, top: Bool = false) -> RenderResult {
      let root = Text("Lower layer")
        .frame(width: 32, height: 12, alignment: .topLeading)
        .background(Color.white)
        .presentation(
          isPresented: .constant(true),
          layout: .container(width: .cells(12), height: .cells(6)),
          backdrop: backdrop, surfaceBackground: Color.red
        ) { Text("X") }
        .presentation(
          isPresented: .constant(top),
          layout: .container(pinned: .top), backdrop: .fill(Color.blue)
        ) { Text("Y") }
      return renderer.render(
        root, context: .init(identity: testIdentity("PanelPaint"), applyEnvironmentValues: true),
        proposal: .init(width: 32, height: 12))
    }
    let renderer = DefaultRenderer()
    let plain = draw(.unchanged).rasterSurface
    try #require(plain.cells.count == 12 && plain.cells.allSatisfy { $0.count == 32 })
    #expect(plain.lines.joined().contains("Lower layer"))
    let outside = try #require(plain.cells[1][1].style?.backgroundColor)
    let inside = try #require(plain.cells[8][21].style?.backgroundColor)
    #expect(outside != inside)
    #expect(plain.cells[8][22].style?.backgroundColor == outside)
    let dimmed = draw(.dim(0.6)).rasterSurface
    #expect(dimmed.cells[1][1].style?.backgroundColor != outside)
    #expect(dimmed.cells[8][21].style?.backgroundColor == inside)
    let covered = draw(.dim(0.6), top: true).rasterSurface
    #expect(covered.cells[8][21].style?.backgroundColor != inside)
    let restored = draw(.dim(0.6)).rasterSurface
    #expect(restored.cells[1][1].style == dimmed.cells[1][1].style)
    #expect(restored.cells[8][21].style?.backgroundColor == inside)
  }
}

enum SelectionSource: CaseIterable, Sendable { case direct, projected, custom }

private struct DemoFile: Identifiable, Sendable {
  let id: Int
  let name: String
}

@MainActor private final class EditorProbe {
  var dismissals = 0
  var editorAppeared = 0
  var baseAppeared = 0
  var change: ((DemoFile?) -> Void)?
  var remove: (() -> Void)?
  var dismiss: DismissAction?
}

@MainActor
private struct EditorScene: @MainActor View {
  private struct Model { var file: DemoFile? }
  let probe: EditorProbe
  var source: SelectionSource = .direct
  @State private var file: DemoFile?
  @State private var model = Model()
  @State private var opens = 0
  @State private var expanded = false
  @State private var dimmed = false
  @State private var removed = false

  private var selection: Binding<DemoFile?> {
    switch source {
    case .direct: $file
    case .projected: $model.file
    case .custom: Binding(get: { file }, set: { file = $0 })
    }
  }

  var body: some View {
    if !removed { content }
  }

  private var content: some View {
    GeometryReader { _ in
      let binding = selection
      VStack {
        Button("Open file") {
          probe.change = { binding.wrappedValue = $0 }
          probe.remove = { removed = true }
          binding.wrappedValue = DemoFile(id: 1, name: "First")
          opens += 1
        }
        Text("Opens \(opens)")
      }
      .onAppear { probe.baseAppeared += 1 }
      .task { await waitForCancellation() }
      .presentation(
        "File", item: binding,
        layout: expanded
          ? .fill : .container(pinned: .bottom, width: .cells(38), height: .cells(10)),
        backdrop: dimmed ? .dim(0.35) : .unchanged,
        surfaceBackground: dimmed ? Color.blue : Color.red,
        onDismiss: { probe.dismissals += 1 }
      ) { selected in
        DraftEditor(probe: probe, file: selected, expanded: $expanded, dimmed: $dimmed)
      }
    }
  }
}

@MainActor
private struct DraftEditor: @MainActor View {
  let probe: EditorProbe
  let file: DemoFile
  @Binding var expanded: Bool
  @Binding var dimmed: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var count = 0
  @State private var confirming = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("\(file.name) Draft \(count)")
      Button("Edit draft") { count += 1 }
      Button("Toggle paint") { dimmed.toggle() }
      Button(expanded ? "Shrink" : "Expand") { expanded.toggle() }
      Button("Confirm") { confirming = true }
    }
    .buttonStyle(.plain)
    .onAppear {
      probe.editorAppeared += 1
      probe.dismiss = dismiss
    }
    .task { await waitForCancellation() }
    .alert("Discard draft?", isPresented: $confirming)
  }
}

private func waitForCancellation() async {
  // recovery-ok: the test cancels the suspended task by removing its owner.
  try? await Task.sleep(for: .seconds(120))
}

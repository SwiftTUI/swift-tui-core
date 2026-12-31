import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresentationInteractionTests {
  @Test("A live inspector changes focus, keyboard and assistive scope without reactivation")
  func switchInteraction() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("Inspector"), size: .init(width: 60, height: 14)
    ) { InspectorProbe(log: log) }
    defer { h.shutdown() }
    let source = try h.focusIdentity(forText: "Inspect")
    try h.clickText("Inspect")
    #expect(h.runLoop.focusTracker.currentFocusIdentity == source)
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
    let inspector = try h.focusIdentity(forText: "Change mode")
    try h.pressKey(.init(.tab))
    #expect(h.runLoop.focusTracker.currentFocusIdentity == inspector)
    try h.pressKey(.init(.tab, modifiers: .shift))
    #expect(h.runLoop.focusTracker.currentFocusIdentity == source)
    let baseTarget = try #require(
      h.runLoop.presentedSemanticSnapshot.accessibilityNodes.first { $0.label == "Inspect" }?
        .actionTarget)
    try h.pressKey(.init(.character("m")))
    let modal = h.runLoop.routingSemanticSnapshot
    #expect(modal.activeModalScopePath != nil)
    #expect(modal.focusRegions.map(\.identity) == [inspector])
    #expect(h.runLoop.focusTracker.currentFocusIdentity == inspector)
    #expect(!modal.accessibilityNodes.contains { $0.label == "Inspect" })
    #expect(
      h.runLoop.handleAccessibilityAction(.init(target: baseTarget, action: .activate)) != .accepted
    )
    try h.pressKey(.init(.character("m")))
    #expect(log.sourceKeys == 1)
    try h.clickText("Change mode")
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
    #expect(h.runLoop.routingSemanticSnapshot.focusRegions.contains { $0.identity == source })
    #expect(
      h.runLoop.presentedSemanticSnapshot.accessibilityNodes.contains { $0.label == "Inspect" })
    #expect(log.closed == 0)
    try h.clickText("Change mode")
    try h.pressKey(.init(.escape))
    #expect(log.closed == 1)
    #expect(h.runLoop.focusTracker.currentFocusIdentity == source)
  }

  @Test("An outside press dismisses exactly one surface and consumes its release")
  func outsidePress() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("Outside"), size: .init(width: 60, height: 14)
    ) { InspectorProbe(log: log, triggers: [.outsidePress]) }
    defer { h.shutdown() }
    try h.clickText("Inspect")
    try h.pressKey(.init(.escape))
    #expect(log.closed == 0)
    #expect(h.frame.contains("Change mode"))
    let background = try #require(h.point(forText: "Background"))
    try h.sendMouse(.down(.primary), at: background)
    #expect(!h.frame.contains("Change mode"))
    #expect(log.closed == 1)
    try h.sendMouse(.up(.primary), at: background)
    #expect(log.base == 0)
    try h.click(background)
    #expect(log.base == 1)
  }

  @Test("A passive notice combines its label and passes even inside presses through")
  func passiveFeedback() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PassThrough"), size: .init(width: 60, height: 14)
    ) {
      Button("Under") { log.base += 1 }
        .frame(width: 60, height: 14)
        .presentation(
          isPresented: .constant(true), layout: .fill, interaction: .passive,
          dismissOn: [.escape, .outsidePress]
        ) {
          VStack {
            Text("Saved")
            Button("Inert") { log.panel += 1 }
          }
        }
    }
    defer { h.shutdown() }
    let snapshot = h.runLoop.routingSemanticSnapshot
    #expect(snapshot.focusRegions.count == 1)
    #expect(snapshot.presentationBoundaries.isEmpty)
    #expect(h.runLoop.renderer.topmostEscapeDismissAction() == nil)
    let status = try #require(snapshot.accessibilityNodes.first { $0.role == .status })
    #expect(status.label?.contains("Saved") == true)
    #expect(status.liveRegion == .polite)
    #expect(status.control?.actions.isEmpty != false)
    #expect(!snapshot.accessibilityNodes.contains { $0.role == .button && $0.label == "Inert" })
    let region = try #require(snapshot.focusRegions.first)
    try h.click(.init(x: Double(region.rect.origin.x), y: Double(region.rect.origin.y)))
    #expect(log.base == 1)
    #expect(log.panel == 0)
  }

  @Test(
    "A modeless child joins the modal's assistive and drop domain and Escape stops at a locked modal"
  )
  func nestedPolicy() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PolicyStack"), size: .init(width: 60, height: 14)
    ) { NestedInputProbe(log: log) }
    defer { h.shutdown() }
    let base = try #require(h.point(forText: "Background"))
    try h.clickText("Open")
    try h.clickText("Lock")
    try h.clickText("Child")
    let snapshot = h.runLoop.routingSemanticSnapshot
    let scope = try #require(snapshot.activeModalScopePath)
    #expect(snapshot.focusRegions.allSatisfy { $0.modalFocusScopePath == scope })
    #expect(!snapshot.accessibilityNodes.contains { $0.label == "Background" })
    var reader = TerminalReaderModel()
    _ = reader.update(
      .init(
        sequence: 1, raster: .init(size: .init(width: 60, height: 14), lines: []),
        semantics: snapshot, focusedIdentity: nil))
    #expect(reader.chunks.contains { $0.node.label == "Child action" })
    #expect(!reader.chunks.contains { $0.node.label == "Background" })
    let control = try #require(snapshot.accessibilityNodes.first { $0.label == "Child action" })
    let target = try #require(control.actionTarget)
    #expect(
      h.runLoop.handleAccessibilityAction(.init(target: target, action: .activate)) == .accepted)
    #expect(log.panel == 1)
    try h.click(base)
    #expect(log.base == 0)
    try h.drop(paths: [.init("/tmp/input")], context: .init(location: base))
    #expect(log.drops.isEmpty)
    let child = try #require(h.point(forText: "Child action"))
    try h.drop(paths: [.init("/tmp/input")], context: .init(location: child))
    #expect(log.drops == ["child"])
    try h.pressKey(.init(.escape))
    #expect(!h.frame.contains("Child action"))
    try h.pressKey(.init(.escape))
    #expect(h.frame.contains("Unlock"))
    #expect(log.closed == 0)
    try h.clickText("Unlock")
    #expect(!h.frame.contains("Unlock"))
    #expect(h.frame.contains("Lock"))
    try h.pressKey(.init(.escape))
    #expect(log.closed == 1)
  }

  @Test("Focused commands and paste follow the editor, ignoring passive content above it")
  func editorInput() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PresentedEditor"), size: .init(width: 56, height: 14),
      keyCommands: { values in
        if let editor = values.inputEditor {
          KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
            log.commands.append(editor)
          }
        }
      },
      content: { InputEditorProbe(log: log) })
    defer { h.shutdown() }
    let base = testIdentity("BaseEditor")
    let panel = testIdentity("PanelEditor")
    let save = KeyPress(.character("s"), modifiers: .ctrl)
    try h.focus(base)
    try h.paste("start")
    try h.pressKey(save)
    try h.clickText("Edit")
    #expect(h.runLoop.focusTracker.currentFocusIdentity == panel)
    try h.paste("draft")
    try h.pressKey(save)
    #expect(log.baseText == "start")
    #expect(log.panelText == "draft")
    #expect(log.commands == ["base", "panel"])
    #expect(h.runLoop.routingSemanticSnapshot.accessibilityNodes.contains { $0.role == .status })
    try h.pressKey(.init(.escape))
    #expect(!h.frame.contains("Saved"))
    #expect(h.frame.contains("Edit"))
  }

  @Test("Blank panel cells shield background presses, wheel routes and drops")
  func modelessShield() throws {
    let log = InputLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("Shield"), size: .init(width: 48, height: 10)
    ) {
      ScrollView(.vertical) {
        VStack(spacing: 0) {
          ForEach(0..<40) { index in
            Button("Row \(index)") { log.base += 1 }.frame(width: 48)
          }
        }
      }
      .dropDestination { _ in
        log.drops.append("base")
        return true
      }
      .presentation(
        isPresented: .constant(true),
        layout: .container(width: .cells(24), height: .cells(4)), interaction: .modeless
      ) { Text("Panel") }
    }
    defer { h.shutdown() }
    let inside = Point(x: 24, y: 5)
    let outside = Point(x: 24, y: 1)
    try h.click(inside)
    #expect(log.base == 0)
    try h.drop(paths: [.init("/tmp/in")], context: .init(location: inside))
    #expect(log.drops.isEmpty)
    let before = h.frame
    try h.scrollPointer(at: inside, deltaY: 3)
    #expect(h.frame == before)
    try h.drop(paths: [.init("/tmp/out")], context: .init(location: outside))
    #expect(log.drops == ["base"])
    try h.scrollPointer(at: outside, deltaY: 3)
    #expect(h.frame != before)
  }
}

@MainActor
private final class InputLog {
  var sourceKeys = 0
  var base = 0
  var panel = 0
  var closed = 0
  var drops: [String] = []
  var commands: [String] = []
  var baseText = ""
  var panelText = ""
}

@MainActor
private struct InspectorProbe: @MainActor View {
  let log: InputLog
  var triggers: PresentationDismissalTriggers? = nil
  @State private var shown = false
  @State private var modal = false

  var body: some View {
    VStack(alignment: .leading) {
      Button("Inspect") { shown = true }
        .onKeyPress(.character("m")) { _ in
          log.sourceKeys += 1
          modal.toggle()
          return .handled
        }
        .presentation(
          "Inspector", isPresented: $shown,
          layout: .container(pinned: [.trailing, .vertical], width: .cells(20)),
          interaction: modal ? .modal : .modeless, dismissOn: triggers,
          onDismiss: { log.closed += 1 }
        ) {
          Button("Change mode") { modal.toggle() }
        }
      Button("Background") { log.base += 1 }
    }
    .frame(width: 60, height: 14, alignment: .topLeading)
  }
}

@MainActor
private struct NestedInputProbe: @MainActor View {
  let log: InputLog
  @State private var parent = false
  @State private var locked = false
  @State private var child = false

  var body: some View {
    VStack {
      Button("Open") { parent = true }
      Button("Background") { log.base += 1 }
    }
    .frame(width: 60, height: 14, alignment: .topLeading)
    .dropDestination { _ in
      log.drops.append("base")
      return true
    }
    .presentation(
      isPresented: $parent, layout: .container(pinned: .bottom),
      onDismiss: { log.closed += 1 },
      content: {
        Button("Lock") { locked = true }
          .presentation(isPresented: $locked, dismissOn: []) {
            VStack {
              UnlockButton()
              Button("Child") { child = true }
                .presentation(
                  isPresented: $child, layout: .container(pinned: .top), interaction: .modeless
                ) {
                  Button("Child action") { log.panel += 1 }
                    .dropDestination { _ in
                      log.drops.append("child")
                      return true
                    }
                }
            }
          }
      })
  }
}

private struct UnlockButton: View {
  @Environment(\.dismiss) private var dismiss
  var body: some View { Button("Unlock") { dismiss() } }
}

private enum InputEditorKey: FocusedValueKey { typealias Value = String }

extension FocusedValues {
  fileprivate var inputEditor: String? {
    get { self[InputEditorKey.self] }
    set { self[InputEditorKey.self] = newValue }
  }
}

@MainActor
private struct InputEditorProbe: @MainActor View {
  let log: InputLog
  @State private var shown = false
  var body: some View {
    VStack {
      TextField("Base", text: Binding(get: { log.baseText }, set: { log.baseText = $0 }))
        .id(testIdentity("BaseEditor"))
        .focusedValue(\.inputEditor, "base")
      Button("Edit") { shown = true }
        .presentation(isPresented: $shown, layout: .container(width: .cells(24))) {
          TextField("Draft", text: Binding(get: { log.panelText }, set: { log.panelText = $0 }))
            .id(testIdentity("PanelEditor"))
            .focusedValue(\.inputEditor, "panel")
            .presentation(
              isPresented: .constant(true), layout: .container(pinned: .bottom),
              interaction: .passive
            ) { Text("Saved") }
        }
    }
  }
}

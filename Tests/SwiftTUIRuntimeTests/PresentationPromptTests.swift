import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresentationPromptTests {
  @Test("The two prompt families promote independently and only visible heads own Escape")
  func queues() throws {
    let log = PromptLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PromptQueues"), size: .init(width: 54, height: 18)
    ) { QueuedPrompts(log: log) }
    defer { h.shutdown() }
    let source = try h.focusIdentity(forText: "Queue")
    try h.clickText("Queue")
    for title in ["Alert one", "Alert two", "Dialog one", "Dialog two"] {
      let snapshot = h.runLoop.routingSemanticSnapshot
      let prompt = try #require(
        snapshot.accessibilityNodes.first { $0.role == .alert || $0.role == .confirmationDialog },
        "\(h.frame)")
      #expect(prompt.label == title)
      #expect(
        snapshot.focusRegions.allSatisfy { $0.modalFocusScopePath == snapshot.activeModalScopePath }
      )
      #expect(!snapshot.focusRegions.contains { $0.identity == source })
      if title == "Alert one" {
        #expect(!h.frame.contains("Alert two"))
        #expect(!h.frame.contains("Dialog two"))
      }
      try h.pressKey(.init(.escape))
      #expect(log.events.last == title)
    }
    #expect(log.events == ["Alert one", "Alert two", "Dialog one", "Dialog two"])
    #expect(h.runLoop.focusTracker.currentFocusIdentity == source)
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
  }

  @Test("Small prompts keep their title, message and an assistive exit", arguments: [false, true])
  func compactPrompt(dialog: Bool) throws {
    let log = PromptLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("CompactPrompt"), size: .init(width: 18, height: 6)
    ) { EditorPrompt(log: log, dialog: dialog) }
    defer { h.shutdown() }
    let trigger = try h.focusIdentity(forText: "Review")
    try h.clickText("Review")
    let nodes = h.runLoop.presentedSemanticSnapshot.accessibilityNodes
    let prompt = try #require(nodes.first { $0.role == (dialog ? .confirmationDialog : .alert) })
    for label in ["Delete?", "Draft", "Delete file", "Cancel"] {
      #expect(h.frame.contains(label), "\(h.frame)")
    }
    #expect(prompt.label == "Delete?")
    #expect(prompt.properties?.modal == true)
    #expect(nodes.contains { $0.label == "Draft" }, "\(h.frame)")
    #expect(prompt.control?.customActions.contains("Dismiss") == true)
    let target = try #require(prompt.actionTarget)
    #expect(
      h.runLoop.handleAccessibilityAction(.init(target: target, action: .custom("Dismiss")))
        == .accepted)
    try h.render()
    #expect(log.events == ["closed"])
    #expect(h.runLoop.focusTracker.currentFocusIdentity == trigger)
    try h.pressKey(.init(.return))
    try h.focusText("Cancel")
    try h.pressKey(.init(.return))
    #expect(log.events == ["closed", "cancel true", "closed"])
    #expect(h.runLoop.focusTracker.currentFocusIdentity == trigger)
  }

  @Test(
    "Prompt actions run with the binding set and restore the editor and its paint",
    arguments: [false, true], [false, true])
  func keyboardChoices(dialog: Bool, cancel: Bool) throws {
    let log = PromptLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PromptActions"), size: .init(width: 54, height: 18)
    ) { EditorPrompt(log: log, dialog: dialog) }
    defer { h.shutdown() }
    try h.focusText("Notes")
    let editor = h.runLoop.focusTracker.currentFocusIdentity
    let before = try #require(h.runLoop.previousPresentedRasterSurface?.cells.first?.first?.style)
    try h.pressKey(.init(.return))
    let during = try #require(h.runLoop.previousPresentedRasterSurface?.cells.first?.first?.style)
    #expect(before != during)
    try h.focusText(cancel ? "Cancel" : "Delete file")
    try h.pressKey(.init(.return))
    #expect(log.events == [cancel ? "cancel true" : "delete true", "closed"])
    #expect(h.runLoop.focusTracker.currentFocusIdentity == editor)
    #expect(h.runLoop.previousPresentedRasterSurface?.cells.first?.first?.style == before)
    try h.pressKey(.init(.character("X")))
    #expect(h.frame.contains("X"))
  }

  @Test("The built-in action works from the keyboard", arguments: [false, true])
  func defaultAction(dialog: Bool) throws {
    let log = PromptLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("PromptDefault"), size: .init(width: 32, height: 10)
    ) { DefaultPrompt(log: log, dialog: dialog) }
    defer { h.shutdown() }
    try h.clickText("Open")
    try h.focusText(dialog ? "Cancel" : "Dismiss")
    try h.pressKey(.init(.return))
    #expect(log.events == ["closed"])
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
  }
}

@MainActor private final class PromptLog {
  var events: [String] = []
}

@MainActor
private struct QueuedPrompts: @MainActor View {
  let log: PromptLog
  @State private var a = false
  @State private var b = false
  @State private var c = false
  @State private var d = false

  var body: some View {
    Button("Queue") {
      a = true
      b = true
      c = true
      d = true
    }
    .alert("Alert one", isPresented: $a, onDismiss: { log.events.append("Alert one") })
    .alert("Alert two", isPresented: $b, onDismiss: { log.events.append("Alert two") })
    .confirmationDialog(
      "Dialog one", isPresented: $c, onDismiss: { log.events.append("Dialog one") }
    )
    .confirmationDialog(
      "Dialog two", isPresented: $d, onDismiss: { log.events.append("Dialog two") })
  }
}

@MainActor
private struct DefaultPrompt: @MainActor View {
  let log: PromptLog
  let dialog: Bool
  @State private var shown = false

  var body: some View {
    let open = Button("Open") { shown = true }
    if dialog {
      open.confirmationDialog(
        "Close?", isPresented: $shown, onDismiss: { log.events.append("closed") })
    } else {
      open.alert("Close?", isPresented: $shown, onDismiss: { log.events.append("closed") })
    }
  }
}

@MainActor
private struct EditorPrompt: @MainActor View {
  let log: PromptLog
  let dialog: Bool
  @State private var shown = false
  @State private var draft = ""

  @ViewBuilder var choices: some View {
    Button("Delete file", role: .destructive) { log.events.append("delete \(shown)") }
    Button("Cancel", role: .cancel) { log.events.append("cancel \(shown)") }
  }

  var body: some View {
    let editor = VStack(alignment: .leading, spacing: 0) {
      TextField("Notes", text: $draft).onSubmit { shown = true }
      Button("Review") { shown = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.white)
    Group {
      if dialog {
        editor.confirmationDialog(
          "Delete?", isPresented: $shown, onDismiss: { log.events.append("closed") }
        ) {
          choices
        } message: {
          Text("Draft")
        }
      } else {
        editor.alert("Delete?", isPresented: $shown, onDismiss: { log.events.append("closed") }) {
          choices
        } message: {
          Text("Draft")
        }
      }
    }
    .promptStyle(DimPrompt())
  }
}

private struct DimPrompt: PromptStyle, Equatable {
  func resolveStyle(for configuration: PromptStyleConfiguration) -> ResolvedPromptSurfaceStyle {
    var style = configuration.defaultResolvedStyle
    style.backdropOpacity = 0.6
    return style
  }
}

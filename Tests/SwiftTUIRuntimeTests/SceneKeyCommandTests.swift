@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@_spi(Launch) @_spi(Testing) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SceneKeyCommandTests {
  @Test("Inline and reusable declarations follow focus, including a Tab and shortcut in one batch")
  func conditionalCommandsFollowFocus() throws {
    let log = CommandLog()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("editor"), size: .init(width: 44, height: 10),
      keyCommands: { values in
        EditorCommands(log: log)
        if let editor = values.commandEditor {
          KeyCommand("Inspect", key: .character("i"), modifiers: .ctrl) {
            log.entries.append("Inspect \(editor)")
          }
        } else {
          KeyCommand("Create", key: .character("n"), modifiers: .ctrl) {
            log.entries.append("Create")
          }
        }
      }
    ) {
      VStack {
        Button("One") {}.focusedValue(\.commandEditor, "One")
        Button("Two") {}.focusedValue(\.commandEditor, "Two")
        Button("Outside") {}
      }
    }
    defer { harness.shutdown() }
    try harness.focusText("One")
    #expect(harness.keyCommandRegistrationCount == 2)
    try harness.pressKey(.init(.character("i"), modifiers: .ctrl))
    try harness.pressKey(.init(.character("s"), modifiers: .ctrl))
    _ = harness.runLoop.handleKeyPress(.init(.tab))
    _ = harness.runLoop.handleKeyPress(.init(.character("s"), modifiers: .ctrl))
    try harness.render()
    try harness.pressKey(.init(.character("i"), modifiers: .ctrl))
    try harness.focusText("Outside")
    #expect(harness.keyCommandRegistrationCount == 1)
    try harness.pressKey(.init(.character("s"), modifiers: .ctrl))
    try harness.pressKey(.init(.character("n"), modifiers: .ctrl))
    _ = harness.runLoop.focusTracker.clearFocus()
    try harness.render()
    try harness.pressKey(.init(.character("s"), modifiers: .ctrl))
    #expect(log.entries == ["Inspect One", "Save One", "Save Two", "Inspect Two", "Create"])
  }

  @Test(
    "Navigation and modal return restore editor shortcuts while the scene shortcut stays active")
  func presentationRouting() throws {
    let log = CommandLog()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("navigation"), size: .init(width: 72, height: 20),
      keyCommands: { _ in
        EditorCommands(log: log)
        KeyCommand("Help", key: .functionKey(1), modifiers: []) { log.entries.append("Help") }
      }
    ) { CommandNavigation() }
    defer { harness.shutdown() }
    let save = KeyPress(.character("s"), modifiers: .ctrl)
    try harness.pressKey(save)
    try harness.clickText("Push")
    try harness.pressKey(save)
    try harness.clickText("Open sheet")
    try #require(harness.frame.contains("No editor"))
    #expect(harness.keyCommandRegistrationCount == 1)
    try harness.pressKey(save)
    try harness.pressKey(.init(.functionKey(1)))
    try harness.pressKey(.init(.escape))
    try harness.pressKey(save)
    try harness.clickText("Pop")
    try harness.pressKey(save)
    #expect(log.entries == ["Save Root", "Save Detail", "Help", "Save Detail", "Save Root"])
  }

  @Test("Commands retain the state and environment of their scene publisher")
  func publisherOwnsState() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("state"), size: .init(width: 28, height: 5),
      keyCommands: { values in
        if let increment = values.increment {
          KeyCommand("Increment", key: .functionKey(5), modifiers: [], action: increment)
        }
      }
    ) {
      CountPublisher().environment(\.commandLabel, "Counter")
    }
    defer { harness.shutdown() }
    #expect(harness.runLoop.focusTracker.currentFocusIdentity == nil)
    for index in 1...3 {
      try harness.pressKey(.init(.functionKey(5)))
      #expect(harness.frame.contains("Counter \(index)"))
    }
  }

  @Test("A disabled first declaration consumes a normalized duplicate without firing either action")
  func disabledWinner() {
    let log = CommandLog()
    @KeyCommandsBuilder func commands(_: FocusedValues) -> KeyCommandSet {
      KeyCommand("Disabled", key: .character("s"), modifiers: .ctrl, isEnabled: false) {
        log.entries.append("disabled")
      }
    }
    @KeyCommandsBuilder func additionalCommands(_: FocusedValues) -> KeyCommandSet {
      KeyCommand("Shadowed", key: .character("S"), modifiers: .ctrl) {
        log.entries.append("shadowed")
      }
    }
    let table = ResolvedSceneKeyCommands(
      builders: [commands, additionalCommands], values: FocusedValues(), focusedIdentity: nil,
      rootIdentity: testIdentity("disabled"))
    #expect(table.bindings.count == 1)
    #expect(table.issues.map(\.typedCode) == [.KeyCommand.duplicateBinding])
    #expect(table.dispatch(.init(.character("s"), modifiers: .ctrl)))
    #expect(!table.dispatch(.init(.character("s"), modifiers: .command)))
    #expect(log.entries.isEmpty)
  }

  @Test("Bare text and navigation keys are ignored, function keys and modified shortcuts are valid")
  func shortcutDiagnostics() {
    @KeyCommandsBuilder func shortcuts() -> some KeyCommands {
      for key in [Key.character("a"), .arrowDown, .escape, .tab, .return, .space] {
        KeyCommand("Reserved", key: key, modifiers: []) {}
      }
      KeyCommand("Refresh", key: .functionKey(5), modifiers: []) {}
      KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {}
      KeyCommand("Shift", key: .character("y"), modifiers: [.shift, .ctrl]) {}
    }
    @KeyCommandsBuilder func commands(_: FocusedValues) -> KeyCommandSet {
      shortcuts()
    }
    let table = ResolvedSceneKeyCommands(
      builders: [commands], values: FocusedValues(), focusedIdentity: nil,
      rootIdentity: testIdentity("shortcuts"))
    #expect(table.bindings.count == 3)
    #expect(table.issues.count == 7)
    #expect(
      table.issues.prefix(6).allSatisfy {
        $0.typedCode == .KeyCommand.modifierlessIgnored && $0.message.contains("Reserved")
      })
    #expect(table.issues.last?.typedCode == .KeyCommand.requiresEnhancedKeyboard)
    #expect(table.dispatch(.init(.functionKey(5))))
    #expect(table.dispatch(.init(.character("s"), modifiers: .ctrl)))
    #expect(!table.dispatch(.init(.tab)))
  }

  @Test("Only invalid and conflicting declarations reach the runtime issue sink")
  func committedDiagnostics() throws {
    let harness = try RunLoopTestHarness(
      size: .init(width: 24, height: 4),
      expecting: [.KeyCommand.modifierlessIgnored, .KeyCommand.duplicateBinding],
      keyCommands: { _ in
        KeyCommand("Save", key: .character("s"), modifiers: []) {}
        KeyCommand("Save As", key: .character("s"), modifiers: .ctrl) {}
        KeyCommand("Help", key: .functionKey(1), modifiers: []) {}
        KeyCommand("Help again", key: .functionKey(1), modifiers: []) {}
      }
    ) { Text("Document") }
    defer { harness.shutdown() }
    try harness.press(.init(.functionKey(1)))
    let issues = harness.runtimeIssues
    #expect(
      issues.map(\.typedCode) == [.KeyCommand.modifierlessIgnored, .KeyCommand.duplicateBinding])
    #expect(issues.allSatisfy { $0.severity == .warning && $0.origin == .app })
    #expect(issues.first?.message.contains("Save") == true)
    #expect(issues.last?.detail?.contains("Help again") == true)
  }

  @Test("Wrapped scenes contribute to each selected window without leaking sibling declarations")
  func selectedWindowLaunch() async throws {
    let log = CommandLog()
    let scene = SceneBuilder.buildArray([
      AnyScene(
        WindowGroup(id: "first") { Text("First") }
          .keyCommands {
            KeyCommand("First", key: .functionKey(1), modifiers: []) {
              log.entries.append("First")
            }
          }),
      AnyScene(
        WindowGroup(id: "second") { Text("Second").focusedSceneValue(\.commandEditor, "Second") }
          .keyCommands { EditorCommands(log: log) }),
    ]).keyCommands { values in
      KeyCommand("Shared", key: .functionKey(2), modifiers: []) {
        log.entries.append("Shared \(values.commandEditor ?? "-")")
      }
    }

    let selections = collectWindowSceneSelections(from: scene)
    try #require(selections.count == 2)
    for selection in selections {
      let reader = InjectedTerminalInputReader()
      reader.send([
        .key(.init(.functionKey(1))), .key(.init(.character("s"), modifiers: .ctrl)),
        .key(.init(.functionKey(2))),
      ])
      reader.finish()
      let host = FrameRecordingTerminalHost(surfaceSize: .init(width: 40, height: 8))
      let result = try await selection.run(
        sessionName: "selected-window",
        resources: SceneSessionResources(host: host, terminalInputReader: reader),
        sceneStateStore: SceneStateStore(
          initialState: SceneSessionState(), invalidationIdentities: [selection.rootIdentity]),
        focusTracker: FocusTracker(invalidationIdentities: [selection.rootIdentity]))
      #expect(result.exitReason == .inputEnded)
    }
    #expect(log.entries == ["First", "Shared -", "Save Second", "Shared Second"])
  }
}

@MainActor
private final class CommandLog {
  var entries: [String] = []
}

private enum CommandEditorKey: FocusedValueKey { typealias Value = String }
private enum IncrementKey: FocusedValueKey { typealias Value = @MainActor @Sendable () -> Void }
private enum CommandLabelKey: EnvironmentKey { static let defaultValue = "missing" }

extension FocusedValues {
  fileprivate var commandEditor: String? {
    get { self[CommandEditorKey.self] }
    set { self[CommandEditorKey.self] = newValue }
  }
  fileprivate var increment: IncrementKey.Value? {
    get { self[IncrementKey.self] }
    set { self[IncrementKey.self] = newValue }
  }
}

extension EnvironmentValues {
  fileprivate var commandLabel: String {
    get { self[CommandLabelKey.self] }
    set { self[CommandLabelKey.self] = newValue }
  }
}

@MainActor
private struct EditorCommands: @MainActor KeyCommands {
  @FocusedValue(\.commandEditor) private var editor
  let log: CommandLog

  var body: some KeyCommands {
    if editor != nil {
      KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
        log.entries.append("Save \(editor ?? "-")")
      }
    }
  }
}

@MainActor
private struct CountPublisher: @MainActor View {
  @State private var count = 0
  @State private var output = ""
  @Environment(\.commandLabel) private var label

  var body: some View {
    let next = count + 1
    Text(output).focusedSceneValue(\.increment) {
      count = next
      output = "\(label) \(next)"
    }
  }
}

private struct CommandNavigation: View {
  @State private var detail = false
  @State private var sheet = false

  var body: some View {
    NavigationStack {
      Button("Push") { detail = true }
        .focusedSceneValue(\.commandEditor, "Root")
        .navigationDestination(isPresented: $detail) {
          VStack {
            Button("Open sheet") { sheet = true }
            Button("Pop") { detail = false }
          }
          .focusedSceneValue(\.commandEditor, "Detail")
          .sheet(isPresented: $sheet) { Text("No editor") }
        }
    }
  }
}

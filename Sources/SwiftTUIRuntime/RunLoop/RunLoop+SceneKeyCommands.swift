public import SwiftTUICore
import SwiftTUIViews

/// A single window's commands and their focused values travel together.
/// No view owns a shortcut table. The browser advertises the same winning
/// bindings (including disabled winners) that the run loop dispatches.
@MainActor
package struct ResolvedSceneKeyCommands {
  package private(set) var bindings: [KeyBinding: KeyCommand] = [:]
  private(set) var issues: [RuntimeIssue] = []
  private(set) var focusedIdentity: Identity?
  private var values = FocusedValues()
  private(set) var isPublished = false

  init() {}

  init(
    builders: [SceneKeyCommandBuilder], values: FocusedValues,
    focusedIdentity: Identity?, rootIdentity: Identity
  ) {
    self.values = values
    self.focusedIdentity = focusedIdentity
    isPublished = true
    withSceneCommandFocusedValues(values) {
      for builder in builders {
        for command in builder(values).commands {
          add(command, at: rootIdentity)
        }
      }
    }
  }

  private mutating func add(_ command: KeyCommand, at root: Identity) {
    let binding = KeyBinding(key: command.key, modifiers: command.modifiers)
    guard !binding.modifiers.isEmpty || KeyBinding.allowsModifierlessCommands(for: binding.key)
    else {
      issues.append(
        RuntimeIssue(
          severity: .warning, code: .KeyCommand.modifierlessIgnored, origin: .app,
          message: "The key command \"\(command.description)\" uses a reserved bare key. "
            + "Add a modifier or use a function key. SwiftTUI ignored this command.",
          identity: root))
      return
    }
    if let winner = bindings[binding] {
      issues.append(
        RuntimeIssue(
          severity: .warning, code: .KeyCommand.duplicateBinding, origin: .app,
          message: "Two scene commands use the same shortcut. The first declaration wins.",
          detail: "\(winner.description) precedes \(command.description) on \(binding)",
          identity: root))
      return
    }
    if case .character(let letter) = command.key, letter.isLetter,
      command.modifiers.contains(.shift)
        || (command.modifiers.contains(.ctrl) && letter.isUppercase)
    {
      issues.append(
        RuntimeIssue(
          severity: .warning, code: .KeyCommand.requiresEnhancedKeyboard, origin: .app,
          message:
            "The key command \"\(command.description)\" requires enhanced keyboard reporting. "
            + "Use the resulting character without Shift or a lowercase letter with Control "
            + "for a portable shortcut.",
          identity: root))
    }
    bindings[binding] = command
  }

  func dispatch(_ press: KeyPress) -> Bool {
    func lookup(_ key: KeyPress) -> KeyCommand? {
      bindings[KeyBinding(key: key.key, modifiers: key.modifiers)]
    }
    guard let command = lookup(press) ?? press.alternateShortcut.flatMap(lookup) else {
      return false
    }
    if command.isEnabled {
      withSceneCommandFocusedValues(values) { command.action() }
    }
    return true
  }
}

extension RunLoop {
  /// Supplies a scene declaration to a test run loop before its first frame.
  @_spi(Testing)
  public func installKeyCommands(
    @KeyCommandsBuilder _ content: @escaping @MainActor (FocusedValues) -> KeyCommandSet
  ) {
    sceneKeyCommandBuilders.append(content)
  }

  /// Supplies a command set that reads focused values from its own body.
  @_spi(Testing)
  public func installKeyCommands(
    @KeyCommandsBuilder _ content: @escaping @MainActor () -> KeyCommandSet
  ) {
    sceneKeyCommandBuilders.append { _ in content() }
  }

  func dispatchSceneKeyCommand(_ press: KeyPress, virtual: FocusRegion?) -> Bool {
    guard sceneKeyCommands.isPublished else { return false }
    let identity =
      virtual?.identity ?? pendingKeyFocus?.identity ?? focusTracker.currentFocusIdentity
    // Focus sync may have finished a pass of a frame that never reached
    // presentation. Keep its unpresented targets out of input dispatch.
    if identity == sceneKeyCommands.focusedIdentity
      || focusedValuesIdentity != sceneKeyCommands.focusedIdentity
    {
      return sceneKeyCommands.dispatch(press)
    }
    // Consecutive input events can move focus before a new frame is due.
    // Resolve the new target against the committed tree. The browser checks
    // its generation before reaching this point.
    let commands = ResolvedSceneKeyCommands(
      builders: sceneKeyCommandBuilders, values: effectiveFocusedValues(virtual: virtual),
      focusedIdentity: identity, rootIdentity: rootIdentity)
    reportRuntimeIssues(commands.issues)
    return commands.dispatch(press)
  }
}

/// The normalized key and modifiers claimed by a scene command.
/// A key press can also carry input metadata and a keyboard-layout alternate.
package struct KeyBinding: Equatable, Hashable, Sendable {
  package var key: Key
  package var modifiers: EventModifiers

  package init(key: Key, modifiers: EventModifiers) {
    self.key = KeyPress(key, modifiers: modifiers).shortcut.key
    self.modifiers = modifiers
  }

  /// Whether `key` may register and dispatch as a scene command with no
  /// modifiers. Function keys never produce text and are not consumed by
  /// text editing, so bare F-key commands are safe; every other key stays
  /// framework-reserved when unmodified (typing, arrow navigation, Tab,
  /// Enter, Escape).
  package static func allowsModifierlessCommands(for key: Key) -> Bool {
    if case .functionKey = key {
      return true
    }
    return false
  }
}

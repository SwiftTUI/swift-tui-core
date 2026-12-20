public import SwiftTUICore

/// A reusable group of keyboard commands for a scene.
///
/// Compose commands in source order. Read a focused value in the body to
/// include a command only while the active view publishes its target.
///
/// ```swift
/// struct EditorCommands: KeyCommands {
///   @FocusedValue(\.editor) var editor
///
///   var body: some KeyCommands {
///     if let editor {
///       KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
///         editor.save()
///       }
///     }
///   }
/// }
/// ```
@MainActor
public protocol KeyCommands {
  associatedtype Body: KeyCommands

  @KeyCommandsBuilder var body: Body { get }
}

extension Never: KeyCommands {}

extension KeyCommands where Body == Never {
  public var body: Never {
    return fatalError("A primitive key command has no composed body.")
  }
}

/// A shortcut declared in a scene's ``Scene/keyCommands(_:)`` builder.
///
/// A disabled command still claims its shortcut. Omit the declaration with
/// an `if` to let the key reach other commands or the focused control.
public struct KeyCommand: KeyCommands, Sendable {
  public typealias Body = Never

  public let description: String
  public let key: Key
  public let modifiers: EventModifiers
  public let isEnabled: Bool
  public let action: @MainActor @Sendable () -> Void

  /// Declares a command. Only function keys can be used without modifiers.
  public init(
    _ description: String,
    key: Key,
    modifiers: EventModifiers,
    isEnabled: Bool = true,
    action: @escaping @MainActor @Sendable () -> Void
  ) {
    self.description = description
    self.key = key
    self.modifiers = modifiers
    self.isEnabled = isEnabled
    self.action = action
  }
}

/// The ordered result of a ``KeyCommandsBuilder`` block.
public struct KeyCommandSet: KeyCommands, Sendable {
  public typealias Body = Never

  package let commands: [KeyCommand]
}

/// Builds an ordered set from individual shortcuts, reusable sets, conditional
/// branches and loops. The scene evaluates the block with its current focus.
@MainActor
@resultBuilder
public enum KeyCommandsBuilder {
  public static func buildExpression<Content: KeyCommands>(
    _ content: Content
  ) -> KeyCommandSet {
    if let command = content as? KeyCommand {
      return KeyCommandSet(commands: [command])
    }
    if let set = content as? KeyCommandSet {
      return set
    }
    return buildExpression(content.body)
  }

  public static func buildBlock(_ components: KeyCommandSet...) -> KeyCommandSet {
    buildArray(components)
  }

  public static func buildOptional(_ component: KeyCommandSet?) -> KeyCommandSet {
    component ?? KeyCommandSet(commands: [])
  }

  public static func buildEither(first component: KeyCommandSet) -> KeyCommandSet {
    component
  }

  public static func buildEither(second component: KeyCommandSet) -> KeyCommandSet {
    component
  }

  public static func buildArray(_ components: [KeyCommandSet]) -> KeyCommandSet {
    KeyCommandSet(commands: components.flatMap(\.commands))
  }

  public static func buildLimitedAvailability(_ component: KeyCommandSet) -> KeyCommandSet {
    component
  }
}

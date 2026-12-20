public import SwiftTUICore

package typealias SceneKeyCommandBuilder = @MainActor (FocusedValues) -> KeyCommandSet

extension Scene {
  /// Adds keyboard commands to every window in this scene.
  ///
  /// SwiftTUI supplies the active window's focused values when it evaluates
  /// these commands. If multiple commands claim a shortcut, the first
  /// declaration wins and SwiftTUI reports the duplicate.
  ///
  /// ```swift
  /// WindowGroup { Workspace() }
  ///   .keyCommands { values in
  ///     EditorCommands()
  ///     if let showPalette = values.showPalette {
  ///       KeyCommand("Palette", key: .character("k"), modifiers: .ctrl, action: showPalette)
  ///     }
  ///   }
  /// ```
  public func keyCommands(
    @KeyCommandsBuilder _ content: @escaping @MainActor (FocusedValues) -> KeyCommandSet
  ) -> some Scene {
    KeyCommandsScene(base: self, commands: content)
  }

  /// Adds keyboard commands without an explicit focused-values parameter.
  /// Reusable command sets can read `@FocusedValue` in their bodies.
  public func keyCommands(
    @KeyCommandsBuilder _ content: @escaping @MainActor () -> KeyCommandSet
  ) -> some Scene {
    KeyCommandsScene(base: self, commands: { _ in content() })
  }
}

/// Traversal encounters the outermost modifier first. Reverse that order
/// at each window, and restore the stack before visiting its siblings.
private struct KeyCommandsScene<Base: Scene>: SceneTraversalNode {
  let base: Base
  let commands: SceneKeyCommandBuilder

  var body: Base { base }

  func traverseWindowScenes<Visitor: WindowSceneVisitor>(
    visitor: inout Visitor,
    state: inout SceneTraversalState
  ) -> SceneTraversalControl {
    state.keyCommandBuilders.append(commands)
    defer { state.keyCommandBuilders.removeLast() }
    return SwiftTUIRuntime.traverseWindowScenes(base, visitor: &visitor, state: &state)
  }
}

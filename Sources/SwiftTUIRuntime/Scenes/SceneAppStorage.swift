public import SwiftTUIViews

extension Scene {
  /// Supplies the default store for `@AppStorage` in every window of this scene.
  ///
  /// A closer scene or view modifier takes precedence. An explicit store on
  /// the property always wins. This modifier leaves `@SceneStorage` alone.
  ///
  /// Pass the same store to multiple scenes to share their settings.
  public func defaultAppStorage(_ store: SettingsStore) -> some Scene {
    AppStorageScene(base: self, store: store)
  }
}

private struct AppStorageScene<Base: Scene>: SceneTraversalNode {
  let base: Base
  let store: SettingsStore

  var body: Base { base }

  func traverseWindowScenes<Visitor: WindowSceneVisitor>(
    visitor: inout Visitor,
    state: inout SceneTraversalState
  ) -> SceneTraversalControl {
    let inherited = state.appStorageStore
    state.appStorageStore = store
    defer { state.appStorageStore = inherited }
    return SwiftTUIRuntime.traverseWindowScenes(base, visitor: &visitor, state: &state)
  }
}

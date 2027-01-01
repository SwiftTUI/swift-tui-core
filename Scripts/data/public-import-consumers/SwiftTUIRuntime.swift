import SwiftTUIRuntime

#if canImport(SwiftTUICLI) || canImport(SwiftTUITerminalCLI) || canImport(SwiftTUIArguments)
  #error("SwiftTUIRuntime must build without CLI modules")
#endif

// Runtime owns scenes and rendering; the view and vocabulary types arrive via
// its re-exports. No umbrella, CLI, Core, Graph, or Primitives import is needed.
extension EnvironmentValues {
  @Entry var runtimeTitle = "Runtime-only consumer"
}

@MainActor
func scene() -> some Scene {
  WindowGroup(EnvironmentValues().runtimeTitle) {
    Text("Runtime-only consumer").foregroundStyle(Color.blue)
  }
}

func vocabulary(_ size: CellSize, metadata: SemanticMetadata, style: AnyShapeStyle) -> CellSize {
  size
}

@main
enum Consumer {
  @MainActor
  static func main() {
    _ = scene()
    _ = DefaultRenderer()
    _ = vocabulary
  }
}

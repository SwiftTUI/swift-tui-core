import SwiftTUIRuntime

#if canImport(SwiftTUICLI) || canImport(SwiftTUITerminalCLI) || canImport(SwiftTUIArguments)
  #error("SwiftTUIRuntime must build without CLI modules")
#endif

// Runtime owns scenes and rendering; the view and vocabulary types arrive via
// its re-exports. No umbrella, CLI, Core, Graph, or Primitives import is needed.
struct RuntimeView: View {
  static var seeds = 0
  static func seed() -> String {
    seeds += 1
    return "Runtime-only consumer"
  }

  @State private var title = RuntimeView.seed()
  var binding: Binding<String> { $title }
  var body: some View { Text(title).foregroundStyle(Color.blue) }
}

@MainActor
func scene() -> some Scene {
  WindowGroup("Runtime-only consumer") { RuntimeView() }
}

func vocabulary(_ size: CellSize, metadata: SemanticMetadata, style: AnyShapeStyle) -> CellSize {
  size
}

@main
enum Consumer {
  @MainActor
  static func main() {
    let view = RuntimeView()
    precondition(RuntimeView.seeds == 1)
    view.binding.wrappedValue = "Updated"
    precondition(view.binding.wrappedValue == "Updated")
    _ = scene()
    _ = DefaultRenderer()
    _ = vocabulary
  }
}

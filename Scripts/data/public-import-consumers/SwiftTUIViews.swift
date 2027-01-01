public import SwiftTUIViews

#if canImport(SwiftTUICLI) || canImport(SwiftTUITerminalCLI) || canImport(SwiftTUIArguments)
  #error("SwiftTUIViews must build without CLI modules")
#endif

extension EnvironmentValues {
  @Entry var consumerTitle = "Views-only consumer"
}

@Animatable
public struct ConsumerMeter {
  var progress: Double
  @AnimatableIgnored var label: String
}

struct ConsumerView: View {
  static var seeds = 0
  static func seed() -> Double {
    seeds += 1
    return 0
  }

  @Environment(\.consumerTitle) private var title
  @State private var progress = ConsumerView.seed()
  var binding: Binding<Double> { $progress }

  var body: some View {
    Text(title)
      .foregroundStyle(Color.red)
      .frame(width: 24, height: 3)
      .onAppear { $progress.wrappedValue = 1 }
  }
}

// Names owned by Primitives, Graph, and Core remain usable through Views.
func vocabulary(_ size: CellSize, metadata: SemanticMetadata, style: AnyShapeStyle) -> CellSize {
  size
}

// Both names describe the same cell in canvas drawings and tile patterns.
func reuseCanvasCell(_ cell: CanvasCell, in context: inout CanvasContext) -> TileStyle {
  let content: CellContent = cell
  context.setCell(content, at: .zero)
  return TileStyle(.init(cells: [[cell]]), foreground: .white)
}

@main
enum Consumer {
  @MainActor
  static func main() {
    let view = ConsumerView()
    precondition(ConsumerView.seeds == 0)
    precondition(view.binding.wrappedValue == 0 && ConsumerView.seeds == 1)
    var meter = ConsumerMeter(progress: 0, label: "status")
    meter.animatableData = 1
    precondition(meter.progress == 1 && meter.label == "status")
    _ = vocabulary
  }
}

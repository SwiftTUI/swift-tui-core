import Testing

@testable import SwiftTUICore

struct RasterHalfCellCompositionTests {
  private func fill(
    _ style: AnyShapeStyle, text: Bool = false, textStyle: TextStyle = .init(),
    size: CellSize = .init(width: 1, height: 1), geometry: ShapeGeometry = .rectangle
  ) -> RasterSurface {
    let bounds = CellRect(origin: .zero, size: size)
    var commands: [DrawCommand] = [
      .fill(bounds: bounds, geometry: geometry, insetAmount: 0, style: style, mode: .full)
    ]
    if text {
      commands.append(
        .text(
          bounds: bounds, content: "T", style: textStyle,
          lineLimit: nil, truncationMode: .tail, wrappingStrategy: .wordBoundary))
    }
    return Rasterizer().rasterize(
      DrawNode(
        identity: testIdentity("gradient-pair"),
        bounds: bounds, commands: commands))
  }

  @Test(
    "quarter-cell samples preserve the gradient axis and give text their mean",
    arguments: [false, true])
  func gradientPairs(horizontal: Bool) throws {
    let gradient = LinearGradient(
      colors: [.red, .blue],
      startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom)
    let style = AnyShapeStyle.linearGradient(gradient)
    let sample = try #require(fill(style).cells.first?.first)
    let first = Color.red.interpolated(to: .blue, progress: 0.25)
    let second = Color.red.interpolated(to: .blue, progress: 0.75)
    #expect(sample.character == (horizontal ? "▌" : "▀"))
    #expect(sample.style?.foregroundColor == first)
    #expect(sample.style?.backgroundColor == second)
    let text = try #require(fill(style, text: true).cells.first?.first)
    #expect(text.character == "T")
    let mean = try #require(text.style?.backgroundColor)
    #expect(mean.red == (first.red + second.red) / 2)
    #expect(mean.green == (first.green + second.green) / 2)
    #expect(mean.blue == (first.blue + second.blue) / 2)
  }

  @Test(
    "fractional text opacity uses the same two-color mean as its paper", arguments: [false, true])
  func gradientOpacity(horizontal: Bool) throws {
    let gradient = LinearGradient(
      colors: [.red, .blue],
      startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom)
    let surface = fill(
      .linearGradient(gradient), text: true,
      textStyle: .init(foregroundStyle: .color(.green), opacity: 0.35))
    let cell = try #require(surface.cells.first?.first)
    let paper = try #require(cell.style?.backgroundColor)
    #expect(cell.style?.foregroundColor == Color.green.mixed(with: paper, amount: 0.65))
  }

  @Test("a curved fill keeps its silhouette and samples its interior twice")
  func curvedFill() throws {
    let gradient = LinearGradient(colors: [.red, .blue], startPoint: .top, endPoint: .bottom)
    let surface = fill(
      .linearGradient(gradient), size: .init(width: 11, height: 5), geometry: .ellipse)
    let first = try #require(surface.cells.first?.first)
    #expect(first.character == " ")
    let row = try #require(surface.cells.dropFirst(2).first)
    let center = try #require(row.dropFirst(5).first)
    #expect(center.character == "▀")
    #expect(center.style?.foregroundColor == Color.red.interpolated(to: .blue, progress: 2.25 / 5))
    #expect(center.style?.backgroundColor == Color.red.interpolated(to: .blue, progress: 2.75 / 5))
  }

  @Test("radial, angular and mesh fills write two distinct inks where the colors vary")
  func nonlinearGradients() {
    let radial = RadialGradient(
      colors: [.red, .blue], center: .center, startRadius: 0, endRadius: 10)
    let angular = AngularGradient(colors: [.green, .blue, .red], center: .center)
    let mesh = MeshGradient(
      width: 2, height: 2,
      points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
      colors: [.red, .red, .blue, .blue], smoothsColors: false)
    for style in [
      AnyShapeStyle.radialGradient(radial), .angularGradient(angular), .meshGradient(mesh),
    ] {
      let cells = fill(style, size: .init(width: 9, height: 5)).cells.joined()
      #expect(
        cells.contains { cell in
          (cell.character == "▀" || cell.character == "▌") && cell.style?.foregroundColor != nil
            && cell.style?.backgroundColor != nil
            && cell.style?.foregroundColor != cell.style?.backgroundColor
        })
    }
    let flat = LinearGradient(colors: [.red, .red], startPoint: .top, endPoint: .bottom)
    let solid = fill(.linearGradient(flat)).cells.first?.first
    #expect(solid?.character == " ")
    #expect(solid?.style?.backgroundColor == .red)
  }

  @Test(arguments: [false, true])
  func oppositeHalfSurvivesWithOneAlphaComposition(reversed: Bool) throws {
    let translucent = Color.red.withAlpha(0.4)
    let underlay = RasterCell(
      character: reversed ? "▄" : "▀",
      style: .init(foregroundColor: .blue, backgroundColor: .green))
    let source = RasterCell(
      character: reversed ? "▀" : "▄",
      style: .init(foregroundColor: translucent))
    let composed = try #require(compositeHalfBlockCell(source, over: underlay))
    let mixed = Color.green.mixed(with: .red, amount: 0.4)
    #expect(composed.character == source.character)
    #expect(composed.style?.foregroundColor == mixed)
    #expect(composed.style?.backgroundColor == .blue)
  }
}

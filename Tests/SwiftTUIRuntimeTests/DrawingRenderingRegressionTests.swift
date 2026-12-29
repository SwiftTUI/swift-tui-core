import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite("Drawing rendering regressions")
struct DrawingRenderingRegressionTests {
  private struct BrailleDrawing: CanvasDrawing, Equatable {
    func draw(into context: inout CanvasContext) {
      context.setSample(GridSample(x: 0, y: 0))
      context.setSample(GridSample(x: 2, y: 1))
      context.setCell(at: .init(x: 2, y: 0), character: "⠁")
    }
  }

  @Test("ASCII preserves the outline and interior of a filled circle")
  func asciiSolidCircle() {
    let surface = DefaultRenderer().render(
      Circle().fill(Color.blue).frame(width: 10, height: 5)
    ).rasterSurface
    let output = TerminalSurfaceRenderer(capabilityProfile: .previewASCII).render(surface)
    #expect(
      output
        == [
          " +-####-+", "+########+", "##########", "+########+", " +-####-+",
        ].joined(separator: "\r\n"))
  }

  @Test("ASCII preserves braille shape coverage without treating user braille as a spinner")
  func asciiBraille() {
    let ascii = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    let surface = DefaultRenderer().render(
      Circle().fill(Color.blue).frame(width: 8, height: 4)
        .environment(\.shapeFillGlyphs, .braille),
      context: .init(identity: testIdentity("BrailleShape")),
      proposal: .init(width: 8, height: 4)
    ).rasterSurface
    let coverage = surface.lines.joined().filter { !$0.isWhitespace }.count
    #expect(coverage > 0)
    let output = ascii.render(surface)
    #expect(output.filter { $0 == "#" }.count == coverage)
    #expect(!output.contains("?"))
    #expect(ascii.render(RasterSurface(lines: ["⠋⣷"])) == "??")
    let canvas = DefaultRenderer().render(
      Canvas(BrailleDrawing()).frame(width: 3, height: 1),
      context: .init(identity: testIdentity("BrailleCanvas")),
      proposal: .init(width: 3, height: 1)
    ).rasterSurface
    #expect(canvas.lines == ["⠁⠂⠁"])
    #expect(canvas.styleRuns.map(\.length) == [2, 1])
    #expect(ascii.render(canvas) == "##?")
  }

  @Test("STUI-59: line-created surfaces emit every row on the first repaint")
  func lineSurfaceExtent() {
    for requested in [CellSize.zero, .init(width: 1, height: 1), .init(width: 8, height: 4)] {
      let surface = RasterSurface(size: requested, lines: ["Hello", "界!"])
      #expect(
        surface.size == .init(width: max(5, requested.width), height: max(2, requested.height)))
      let output = fullRepaintWriteSteps(for: surface, capabilityProfile: .previewASCII).joined()
      #expect(output.contains("Hello"))
      #expect(output.contains("!"))
    }
    #expect(RasterSurface(lines: ["界!"]).size == .init(width: 3, height: 1))
    #expect(RasterSurface(lines: ["", ""]).size == .init(width: 0, height: 2))
    #expect(RasterSurface(lines: []).size == .zero)
  }

  @Test("STUI-57: curved strokes preserve the gradient beneath each cell", arguments: [0, 1, 2, 3])
  func curvedStrokeGradient(kind: Int) throws {
    let bounds = CellRect(origin: .zero, size: .init(width: 40, height: 12))
    let geometry: ShapeGeometry
    switch kind {
    case 0: geometry = .circle
    case 1: geometry = .ellipse
    case 2: geometry = .capsule
    default:
      geometry = .path(
        .init(Path(ellipseIn: .init(origin: .zero, size: .init(width: 1, height: 1)))),
        .nonZero)
    }
    let gradient = LinearGradient(colors: [.red, .blue], startPoint: .leading, endPoint: .trailing)
    let draw = DrawNode(
      identity: testIdentity("StrokeGradient"), bounds: bounds,
      commands: [
        .fill(
          bounds: bounds, geometry: .rectangle, insetAmount: 0,
          style: AnyShapeStyle(gradient), mode: .full),
        .stroke(
          bounds: bounds, geometry: geometry, insetAmount: 0,
          style: AnyShapeStyle(Color.white), strokeStyle: .single, strokeBorder: true),
      ])
    let rasterizer = Rasterizer()
    let surface = rasterizer.rasterize(draw)
    var colors: Set<Color> = []
    for row in surface.cells {
      for cell in row where cell.character != " " {
        if let color = cell.style?.backgroundColor { colors.insert(color) }
      }
    }
    #expect(colors.count > 2)
    let replay = rasterizer.rasterizeCollectingVisibleIdentities(
      draw, minimumSize: .zero, previousSurface: surface,
      reuseHint: .init(dirtyRows: [2, 9]))
    #expect(replay.surface == surface)
  }

  @Test(
    "STUI-86: tile circles stay inside solid circles at non-square metrics",
    arguments: [
      CellPixelMetrics.estimated,
      .init(width: 10, height: 16, source: .reported),
      .init(width: 6, height: 14, source: .reported),
      .init(width: 12, height: 16, source: .reported),
    ])
  func tileCircleContainment(metrics: CellPixelMetrics) {
    for (width, height) in [(12, 6), (24, 15), (6, 16), (20, 6), (1, 1), (2, 1)] {
      let solid = DefaultRenderer().render(
        Circle().fill(Color.red).frame(width: width, height: height)
          .environment(\.cellPixelMetrics, metrics)
      ).rasterSurface
      let tiled = DefaultRenderer().render(
        Circle().fill(TileStyle(.init(rows: ["x"]), foreground: Color.red))
          .frame(width: width, height: height)
          .environment(\.cellPixelMetrics, metrics)
      ).rasterSurface
      var count = 0
      for (solidRow, tileRow) in zip(solid.cells, tiled.cells) {
        for (paint, tile) in zip(solidRow, tileRow) where tile.character == "x" {
          count += 1
          #expect(paint.character != " " && paint.character != "\u{2800}")
        }
      }
      if width >= 6 && height >= 6 { #expect(count > 0) }
    }
  }

  @Test("STUI-124: Canvas fades default, explicit, sample and direct-cell colors once")
  func canvasColorsFade() throws {
    let surface = DefaultRenderer().render(
      Canvas(OpacityDrawing()).frame(width: 4, height: 1)
        .foregroundStyle(Color.red).opacity(0.5).opacity(0.5)
    ).rasterSurface
    for x in 0..<4 {
      let style = try #require(surface.cells[0][x].style)
      #expect(style.foregroundColor?.alpha == 0.25)
      if x > 0 { #expect(style.backgroundColor?.alpha == 0.125) }
    }
  }

  @Test("STUI-592: content faded to zero opacity leaves the content beneath it untouched")
  func transparentContentPaintsNothing() {
    func cells(over overlay: some View) -> [[RasterCell]] {
      DefaultRenderer().render(
        ZStack {
          Text("AAAA\nAAAA\nAAAA").foregroundStyle(.red)
          overlay
        }
        .frame(width: 4, height: 3)
      ).rasterSurface.cells
    }
    let underlay = cells(over: EmptyView())
    let canvas = Canvas(OpacityDrawing()).frame(width: 4, height: 3)
    #expect(cells(over: canvas.opacity(0)) == underlay)
    #expect(cells(over: canvas.opacity(0.5).opacity(0)) == underlay)
    #expect(cells(over: VStack { Text("BBBB") }.opacity(0)) == underlay)
    #expect(cells(over: Rectangle().stroke(Color.blue).opacity(0)) == underlay)
    #expect(
      cells(over: Text("B").frame(width: 4, height: 3).border(Color.blue).opacity(0)) == underlay)
    #expect(cells(over: canvas.opacity(0.5)) != underlay)
  }
}

private struct OpacityDrawing: CanvasDrawing {
  func draw(into context: inout CanvasContext) {
    context.setPixel(at: .init(x: 0.25, y: 0.125), foreground: context.foreground)
    context.foreground = .green
    context.background = Color.blue.opacity(0.5)
    context.setPixel(at: .init(x: 1.25, y: 0.125))
    context.setPixel(
      at: .init(x: 2.25, y: 0.125), foreground: .red, background: Color.blue.opacity(0.5))
    context.setCell(
      at: .init(x: 3, y: 0), character: "x", foreground: .red, background: Color.blue.opacity(0.5))
  }
}

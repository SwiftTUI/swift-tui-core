import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

private struct ArcSector: InsettableShape {
  func path(in rect: Rect) -> Path {
    let center = Point(
      x: rect.origin.x + rect.size.width / 2, y: rect.origin.y + rect.size.height / 2)
    var path = Path()
    path.move(to: center)
    path.addArc(
      center: center, radius: min(rect.size.width, rect.size.height) / 2,
      startAngle: .zero, endAngle: .degrees(90), clockwise: false)
    path.closeSubpath()
    return path
  }
}

@MainActor
struct DrawingPublicContractTests {
  @Test("STUI-354: a public consumer combines layout, an inset mask and a translated view")
  func insetClipAndOffset() {
    let text = "abcdefgh\nabcdefgh\nabcdefgh\nabcdefgh\nabcdefgh\nabcdefgh"
    let plain = DefaultRenderer().render(Text(text).frame(width: 8, height: 6).offset(x: 2, y: 1))
    let clipped = DefaultRenderer().render(
      Text(text).frame(width: 8, height: 6)
        .clipShape(Rectangle().inset(by: 1)).offset(x: 2, y: 1))
    #expect(clipped.rasterSurface.size == plain.rasterSurface.size)
    var retained = 0
    for (y, row) in clipped.rasterSurface.cells.enumerated() {
      for (x, cell) in row.enumerated() {
        if (3..<9).contains(x), (2..<6).contains(y) {
          #expect(cell.character == plain.rasterSurface.cells[y][x].character)
          retained += 1
        } else {
          #expect(cell.character == " ")
        }
      }
    }
    #expect(retained == 24)
  }

  @Test("STUI-110: Text is a value-semantic Hashable key including styled and rich values")
  func hashableText() async {
    let plain = Text("same")
    let bold = Text("same").bold()
    let clear = Text("same").underline(false)
    let rich = Text("a \(bold) b")
    let values = [plain, bold, clear, rich]
    let set = Set(values)
    #expect(set.count == 4)
    for value in values { #expect(set.contains(value)) }
    #expect(plain == Text(verbatim: "same"))
    #expect(plain.hashValue == Text(verbatim: "same").hashValue)
    #expect(rich == Text("a \(Text("same").bold()) b"))
    #expect(rich.hashValue == Text("a \(Text("same").bold()) b").hashValue)
    #expect(await Task.detached { rich.hashValue }.value == rich.hashValue)
  }

  @Test("STUI-114: public angle and arc APIs render in the documented downward-y quadrant")
  func renderedArcSector() {
    let snapshot = DefaultRenderer().render(
      ArcSector().fill(Color.white).frame(width: 16, height: 8))
    var lit = 0
    for (y, row) in snapshot.rasterSurface.cells.enumerated() {
      for (x, cell) in row.enumerated() where cell.character != " " && cell.character != "⠀" {
        lit += 1
        #expect(x >= 8)
        #expect(y >= 4)
      }
    }
    #expect(lit > 8)
    #expect(abs(Angle.degrees(180).radians - .pi) < 1e-12)
    #expect(abs(Angle.radians(.pi / 2).degrees - 90) < 1e-12)
  }
}

extension DrawingPublicContractTests {
  private struct Marks: CanvasDrawing {
    var first: Color
    var second: Color

    func draw(into context: inout CanvasContext) {
      context.setCell(at: .init(x: 0, y: 0), character: "A", foreground: first)
      context.setCell(at: .init(x: 1, y: 0), character: "B", foreground: second)
      context.setCell(at: .init(x: 2, y: 0), character: "C")
    }
  }

  private struct AnimatedMarks: View, Animatable {
    var marks: Marks

    nonisolated var animatableData: AnimatablePair<Color.AnimatableData, Color.AnimatableData> {
      get { .init(marks.first.animatableData, marks.second.animatableData) }
      set {
        marks.first.animatableData = newValue.first
        marks.second.animatableData = newValue.second
      }
    }

    var body: some View {
      Canvas(marks).frame(width: 3, height: 1)
    }
  }

  private struct DrawingScene: View {
    @State private var changed = false

    var body: some View {
      let marks = Marks(first: changed ? .blue : .red, second: changed ? .green : .white)
      VStack(alignment: .leading, spacing: 0) {
        Text("toggle").focusable()
          .onKeyPress(.character("a")) { _ in
            withAnimation(.linear(duration: .milliseconds(330))) { changed.toggle() }
            return .handled
          }
          .onKeyPress(.character("s")) { _ in
            changed.toggle()
            return .handled
          }
        AnimatedMarks(marks: marks).foregroundStyle(changed ? Color.blue : .red)
        Canvas(marks).frame(width: 3, height: 1).foregroundStyle(changed ? Color.blue : .red)
      }
    }
  }

  @Test("two drawing colors can share a transaction with the inherited Canvas foreground")
  func canvasColorMotion() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 10, height: 3)) { DrawingScene() }
    defer { harness.shutdown() }

    func check(_ progress: Double, changed: Bool) throws {
      let rows = harness.frame.cells.filter { row in row.contains { $0.character == "A" } }
      try #require(rows.count == 2, "\(harness.lines)")
      let first = Color.red.interpolated(to: .blue, progress: progress)
      let second = Color.white.interpolated(to: .green, progress: progress)
      let targets: [Color] = changed ? [.blue, .green] : [.red, .white]
      for (row, expected) in zip(rows, [[first, second, first], targets + [first]]) {
        for (glyph, color) in zip("ABC", expected) {
          let actual = try #require(row.first { $0.character == glyph }?.style?.foregroundColor)
          if !changed || progress == 1 {
            #expect(actual == color)
          } else {
            // The first animated sample also passes through the OKLab round trip.
            #expect(
              actual.isApproximatelyEqual(to: color, deltaE: 1e-6),
              "\(glyph) drew \(actual), expected \(color)")
          }
        }
      }
    }

    try check(0, changed: false)
    try harness.press(KeyPress(.character("a")))
    try check(0, changed: true)
    try harness.advance(by: .milliseconds(99))
    try check(0.3, changed: true)
    try harness.advance(by: .milliseconds(66))
    try check(0.5, changed: true)
    try harness.advance(by: .milliseconds(165))
    try check(1, changed: true)
    #expect(harness.nextWake == nil)
    try harness.press(KeyPress(.character("s")))
    try check(0, changed: false)
    #expect(harness.nextWake == nil)
  }
}

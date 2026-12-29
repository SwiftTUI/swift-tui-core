import SwiftTUIViews
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime

/// Rectangle strokes and rules through the composed renderer. The track, the
/// mask and the pen have their own tests in `StrokeTrackTests`; these check
/// that the rasterizer draws through them.
@MainActor
@Suite
struct StrokeTrackRenderTests {
  private func lines<V: View>(_ view: V, width: Int, height: Int) -> [String] {
    DefaultRenderer().render(
      view.frame(width: width, height: height, alignment: .topLeading),
      context: .init(identity: testIdentity("StrokeTrackRender")),
      proposal: .init(width: width, height: height)
    ).rasterSurface.cells.map { row in String(row.map(\.character)) }
  }

  @Test("a solid rectangle stroke draws the ring it always drew")
  func solidStroke() {
    #expect(
      lines(Rectangle().stroke(style: .single), width: 5, height: 3)
        == ["┌───┐", "│   │", "└───┘"])
    #expect(
      lines(Rectangle().stroke(style: .heavy), width: 5, height: 3)
        == ["┏━━━┓", "┃   ┃", "┗━━━┛"])
    #expect(
      lines(Rectangle().stroke(style: .innerHalfBlock), width: 5, height: 3)
        == ["▗▄▄▄▖", "▐   ▌", "▝▀▀▀▘"])
  }

  @Test("An absent stroke leaves the content intact and reserves no cells")
  func absentStroke() {
    let content = Text("abc")
    #expect(lines(content.border(style: .none, placement: .outset), width: 3, height: 1) == ["abc"])
    #expect(
      lines(content.overlay { Rectangle().stroke(style: .none) }, width: 3, height: 1)
        == ["abc"])
  }

  @Test("An absent strokeBorder leaves the full background visible")
  func absentStrokePreservesBackground() {
    let content = Text("abc").background(Color.green)
    let context = ResolveContext(identity: testIdentity("AbsentStroke"))
    let plain = DefaultRenderer().render(content, context: context)
    let bordered = DefaultRenderer().render(
      content.overlay { Rectangle().strokeBorder(style: .none) }, context: context)
    #expect(plain.rasterSurface == bordered.rasterSurface)
  }

  @Test("a dashed rectangle stroke mirrors the mask on each side")
  func dashedStroke() {
    let style = StrokeStyle(borderSet: .single, dash: [2, 1])
    #expect(
      lines(Rectangle().stroke(style: style), width: 9, height: 4) == [
        "┌─ ─── ─┐",
        "╷       ╷",
        "╵       ╵",
        "└─ ─── ─┘",
      ])
  }

  @Test("stroke and strokeBorder dash the same cells")
  func strokeBorderMatchesStroke() {
    let style = StrokeStyle(borderSet: .single, dash: [2, 1])
    #expect(
      lines(Rectangle().strokeBorder(style: style), width: 9, height: 4)
        == lines(Rectangle().stroke(style: style), width: 9, height: 4))
  }

  @Test("the dash phase moves the pattern")
  func dashPhase() {
    let base = lines(
      Rectangle().stroke(style: StrokeStyle(borderSet: .single, dash: [2, 1])),
      width: 9, height: 4)
    let shifted = lines(
      Rectangle().stroke(style: StrokeStyle(borderSet: .single, dash: [2, 1], dashPhase: 1)),
      width: 9, height: 4)
    #expect(base != shifted)
    // The gaps move toward the nearest corner.
    #expect(shifted[0] == "┌ ── ── ┐")
  }

  @Test("a vertical divider one cell tall is still vertical")
  func oneCellVerticalDivider() {
    // A 1 x 1 rule is one row high and one column wide at once. Only the stack
    // axis says which way it runs. It drew `─`, which put `─` between the
    // segments of a segmented picker.
    #expect(
      lines(
        HStack(spacing: 0) {
          Text("a")
          Divider()
          Text("b")
        }, width: 3, height: 1)
        == ["a│b"])
    #expect(
      lines(
        VStack(spacing: 0) {
          Text("a")
          Divider()
          Text("b")
        }, width: 1, height: 3)
        == ["a", "─", "b"])
  }

  @Test("a rounded rectangle rounds its corners whatever the palette's own corners")
  func roundedGeometry() {
    // Audit render E1: this drew square corners, because the corner came from
    // the palette and the radius was ignored.
    #expect(
      lines(RoundedRectangle(cornerRadius: 3).stroke(style: .single), width: 5, height: 3)
        == ["╭───╮", "│   │", "╰───╯"])
    #expect(
      lines(RoundedRectangle(cornerRadius: 1).stroke(), width: 9, height: 5)
        == lines(RoundedRectangle(cornerRadius: 4).stroke(), width: 9, height: 5))
    // Unicode has no heavy arc.
    #expect(
      lines(RoundedRectangle(cornerRadius: 3).stroke(style: .heavy), width: 5, height: 3)
        == ["┏━━━┓", "┃   ┃", "┗━━━┛"])
  }

  @Test("a round join rounds the corners of a rectangle")
  func roundJoin() {
    let style = StrokeStyle(borderSet: .single, lineJoin: .round)
    #expect(
      lines(Rectangle().stroke(style: style), width: 5, height: 3)
        == ["╭───╮", "│   │", "╰───╯"])
  }

  @Test("a rounded rectangle anchors its dashes at the corners")
  func roundedRectangleDashOrigin() {
    let style = StrokeStyle(borderSet: .single, dash: [4, 2])
    let rendered = lines(
      RoundedRectangle(cornerRadius: 1).stroke(style: style), width: 14, height: 4)
    #expect(
      rendered == [
        "╭───  ──  ───╮",
        "│            │",
        "│            │",
        "╰───  ──  ───╯",
      ])
  }

  @Test("a rule dashes like any other stroke")
  func dashedRule() {
    let style = StrokeStyle(borderSet: .single, dash: [1, 1])
    #expect(
      lines(VStack { Divider(strokeStyle: style) }, width: 6, height: 1) == ["─ ─ ─ "])
    #expect(lines(VStack { Divider() }, width: 6, height: 1) == ["──────"])
  }

  @Test("an unpainted dash segment leaves the cell as it was")
  func gapsAreNotPainted() throws {
    let style = StrokeStyle(borderSet: .single, dash: [2, 1])
    let cells = DefaultRenderer().render(
      Rectangle().fill(Color.blue)
        .overlay { Rectangle().stroke(Color.white, style: style) }
        .frame(width: 9, height: 4, alignment: .topLeading),
      context: .init(identity: testIdentity("StrokeTrackRenderGaps")),
      proposal: .init(width: 9, height: 4)
    ).rasterSurface.cells
    // (2, 0) is a gap and (1, 0) is a dash. Both keep the fill's background,
    // and only the dash has the stroke's glyph.
    #expect(cells[0][2].character == " ")
    #expect(cells[0][1].character == "─")
    let gapBackground = try #require(cells[0][2].style?.backgroundColor)
    let dashBackground = try #require(cells[0][1].style?.backgroundColor)
    #expect(gapBackground == dashBackground)
  }

  // MARK: - View.border

  private func bordered(_ style: StrokeStyle, sides: Edge.Set = .all) -> some View {
    EmptyView().frame(width: 9, height: 4).border(style: style, sides: sides)
  }

  @Test(
    "a border and a rectangle stroke draw the same cells",
    arguments: [
      StrokeStyle.single, .heavy, .double, .innerHalfBlock, .ascii,
      StrokeStyle(borderSet: .single, lineJoin: .round),
      StrokeStyle(borderSet: .single, dash: [2, 1]),
      StrokeStyle(borderSet: .heavy, dash: [3, 2], dashPhase: 1.5),
      StrokeStyle(borderSet: .double, dash: [2, 1]),
    ])
  func borderMatchesStroke(style: StrokeStyle) {
    #expect(
      lines(bordered(style), width: 9, height: 4)
        == lines(Rectangle().stroke(style: style), width: 9, height: 4))
  }

  @Test("a dashed border mirrors its half-line ends")
  func dashedBorder() {
    #expect(
      lines(bordered(StrokeStyle(borderSet: .single, dash: [2, 1])), width: 9, height: 4) == [
        "┌─ ─── ─┐",
        "╷       ╷",
        "╵       ╵",
        "└─ ─── ─┘",
      ])
  }

  @Test("dashed presets keep solid corners at odd and even sizes")
  func dashedSet() {
    for (width, height) in [(2, 2), (8, 3), (9, 3), (10, 4), (13, 4), (14, 4)] {
      let view = EmptyView().frame(width: width, height: height)
      let light = String(repeating: "╌", count: width - 2)
      let heavy = String(repeating: "╍", count: width - 2)
      let space = String(repeating: " ", count: width - 2)
      let sides = Array(repeating: "╎" + space + "╎", count: height - 2)
      let heavySides = Array(repeating: "╏" + space + "╏", count: height - 2)
      let expected = ["┌" + light + "┐"] + sides + ["└" + light + "┘"]
      #expect(lines(view.border(style: .dashed), width: width, height: height) == expected)
      #expect(
        lines(
          Rectangle().stroke(style: StrokeStyle(borderSet: .dashed)),
          width: width, height: height) == expected)
      #expect(
        lines(view.border(style: .dashedHeavy), width: width, height: height)
          == ["┏" + heavy + "┓"] + heavySides + ["┗" + heavy + "┛"])
      #expect(
        lines(
          RoundedRectangle(cornerRadius: 1).stroke(style: .dashed), width: width, height: height)
          == ["╭" + light + "╮"] + sides + ["╰" + light + "╯"])
    }
  }

  @Test("dashed lines merge into a solid junction and degrade to ASCII")
  func dashedJunction() {
    let view = VStack(spacing: 0) { Divider(strokeStyle: .dashed) }
      .padding(.vertical, 1)
      .border(style: .single)
      .border(style: .dashed)
    let frame = DefaultRenderer().render(
      view, context: .init(identity: testIdentity("DashedJunction")),
      proposal: .init(width: 5, height: 3))
    #expect(frame.rasterSurface.lines == ["┌╌╌╌┐", "├╌╌╌┤", "└╌╌╌┘"])
    let terminal = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    #expect(terminal.render(frame.rasterSurface) == "+---+\r\n+---+\r\n+---+")
  }

  @Test("a trim clips corners and leaves the dashed palette between its endpoints")
  func trimmedDashGlyphs() {
    let partial = Rectangle().trim(from: 0, to: 0.25).stroke(style: .dashed)
    #expect(
      lines(partial, width: 9, height: 4)
        == ["╶╌╌╌╌╌╌╴ ", "         ", "         ", "         "])
    let empty = Rectangle().trim(from: 0.5, to: 0.5).stroke(style: StrokeStyle(dash: [4, 2]))
    #expect(lines(empty, width: 4, height: 3) == ["    ", "    ", "    "])
  }

  @Test("a named dashed curve retains its sampled pattern")
  func dashedCurve() {
    let explicit = StrokeStyle(dash: [1, 1])
    #expect(
      lines(Circle().stroke(style: .dashed), width: 12, height: 6)
        == lines(Circle().stroke(style: explicit), width: 12, height: 6))
  }

  @Test("the dash phase moves a border's pattern on all four edges")
  func borderDashPhase() {
    let base = lines(
      bordered(StrokeStyle(borderSet: .single, dash: [2, 1])), width: 9, height: 4)
    let shifted = lines(
      bordered(StrokeStyle(borderSet: .single, dash: [2, 1], dashPhase: 1)), width: 9, height: 4)
    #expect(base != shifted)
    #expect(shifted[0] == "┌ ── ── ┐")
  }

  @Test("sides is a mask on the same track")
  func borderSides() {
    #expect(
      lines(bordered(.single, sides: .top), width: 9, height: 4)
        == ["─────────", "         ", "         ", "         "])
    #expect(
      lines(bordered(.single, sides: [.top, .leading]), width: 9, height: 4)
        == ["┌────────", "│        ", "│        ", "│        "])
  }

  @Test("the default border and the default stroke have square corners, as in SwiftUI")
  func defaultsAreSquare() {
    let square = ["┌───┐", "│   │", "└───┘"]
    #expect(lines(EmptyView().frame(width: 5, height: 3).border(), width: 5, height: 3) == square)
    #expect(lines(Rectangle().stroke(), width: 5, height: 3) == square)
    #expect(lines(Rectangle().strokeBorder(), width: 5, height: 3) == square)
    #expect(StrokeStyle() == .single)
  }

  @Test("rounded corners are asked for: by the preset, the join or the geometry")
  func roundedIsExplicit() {
    let rounded = ["╭───╮", "│   │", "╰───╯"]
    #expect(
      lines(EmptyView().frame(width: 5, height: 3).border(style: .rounded), width: 5, height: 3)
        == rounded)
    #expect(
      lines(
        EmptyView().frame(width: 5, height: 3).border(style: StrokeStyle(lineJoin: .round)),
        width: 5, height: 3) == rounded)
    #expect(lines(RoundedRectangle(cornerRadius: 1).stroke(), width: 5, height: 3) == rounded)
  }

  @Test("A custom stroke and a preset preserve the authored palette")
  func customPaletteAndPreset() {
    #expect(
      lines(
        EmptyView().frame(width: 5, height: 3).border(style: StrokeStyle(borderSet: .double)),
        width: 5, height: 3)
        == ["╔═══╗", "║   ║", "╚═══╝"])
    #expect(
      lines(
        EmptyView().frame(width: 5, height: 3).border(Color.red, style: .rounded),
        width: 5, height: 3) == ["╭───╮", "│   │", "╰───╯"])
  }

  @Test("two stacked borders show the lower one through the upper one's gaps")
  func twoColorMarchingAnts() throws {
    // The dashes are complementary between the corners. Both layers paint
    // all four corners, so those cells take the upper border's colour.
    let lower = StrokeStyle(borderSet: .single, dash: [2, 2])
    let upper = StrokeStyle(borderSet: .single, dash: [2, 2], dashPhase: 2)
    let cells = DefaultRenderer().render(
      EmptyView().frame(width: 9, height: 4)
        .border(Color.white, style: lower)
        .border(Color.black, style: upper),
      context: .init(identity: testIdentity("StrokeTrackRenderTwoColor")),
      proposal: .init(width: 9, height: 4)
    ).rasterSurface.cells
    #expect(
      cells.map { row in String(row.map(\.character)) }
        == ["┌───────┐", "│       │", "│       │", "└───────┘"])
    #expect(cells[0][0].style?.foregroundColor == Color.black)
    #expect(cells[0][1].style?.foregroundColor == Color.white)
    #expect(cells[0][2].style?.foregroundColor == Color.black)
    #expect(cells[0][3].style?.foregroundColor == Color.black)
  }

  @Test(
    "a dashed Divider draws the cells a dashed one-row stroke draws",
    arguments: [
      StrokeStyle(borderSet: .single, dash: [1, 1]),
      StrokeStyle(borderSet: .heavy, dash: [1, 1]),
      StrokeStyle(borderSet: .dashed),
      StrokeStyle(borderSet: .single, dash: [3, 2], dashPhase: 1),
    ])
  func dividerMatchesStroke(style: StrokeStyle) {
    // STUI-519: a rule and a shape stroke both read only the first glyph of a
    // dashed set, so both drew solid. One walk draws them now.
    let rule = lines(VStack { Divider(strokeStyle: style) }, width: 10, height: 1)
    #expect(rule == lines(Rectangle().stroke(style: style), width: 10, height: 1))
    #expect(rule == lines(Rectangle().strokeBorder(style: style), width: 10, height: 1))
    #expect(rule != lines(VStack { Divider() }, width: 10, height: 1))
  }
}

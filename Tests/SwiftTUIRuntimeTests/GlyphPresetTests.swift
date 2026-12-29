import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@_spi(StyleFixtures) @testable import SwiftTUIViews

@MainActor
struct GlyphPresetTests {
  private func frame(_ content: some View, _ tier: GlyphTier = .standard) -> RasterSurface {
    DefaultRenderer().render(
      content.environment(\.glyphTier, tier), context: .init(identity: testIdentity("Presets"))
    ).rasterSurface
  }

  @Test func frames() {
    let examples: [(BorderSet, [String])] = [
      (.dashedDouble, ["┌╌╌┐", "╎hi╎", "└╌╌┘"]),
      (.dashedTriple, ["┌┄┄┐", "┆hi┆", "└┄┄┘"]),
      (.dashedQuadruple, ["┌┈┈┐", "┊hi┊", "└┈┈┘"]),
      (.dashedDoubleHeavy, ["┏╍╍┓", "╏hi╏", "┗╍╍┛"]),
      (.dashedTripleHeavy, ["┏┅┅┓", "┇hi┇", "┗┅┅┛"]),
      (.dashedQuadrupleHeavy, ["┏┉┉┓", "┋hi┋", "┗┉┉┛"]),
      (.thick, ["█▀▀█", "█hi█", "█▄▄█"]),
      (.reinforced, ["┏──┓", "│hi│", "┗──┛"]),
      (.hairline, [" ▁▁ ", "▕hi▏", " ▔▔ "]),
      (.hairlineOuter, [" ▔▔ ", "▏hi▕", " ▁▁ "]),
    ]
    for (set, rows) in examples {
      let view = Text("hi").border(style: .init(borderSet: set), placement: .outset)
      #expect(frame(view).lines == rows)
      #expect(frame(view, .ascii).lines == ["+--+", "|hi|", "+--+"])
    }
    let outer = Text("hi").border(style: .init(borderSet: .hairlineOuter), placement: .outset)
    #expect(frame(outer, .legacy).lines == ["🭽▔▔🭾", "▏hi▕", "🭼▁▁🭿"])
    let round = Text("hi").border(
      style: .init(borderSet: .dashedTriple, lineJoin: .round), placement: .outset)
    #expect(frame(round).lines == ["╭┄┄╮", "┆hi┆", "╰┄┄╯"])
  }

  @Test func railsAndCards() {
    for set: BorderSet in [.accentBar, .accentBarThin, .accentBarHeavy] {
      let row = Text("A").border(
        style: .init(borderSet: set), placement: .outset, sides: .leading)
      #expect(frame(row).lines == [String(set.left) + "A"])
      #expect(frame(row, .ascii).lines == [">A"])
    }
    let card = Text("hi").background(Color.blue).border(
      Color.blue, style: .init(borderSet: .cardPadding), placement: .outset,
      sides: [.top, .bottom])
    #expect(frame(card).lines == ["▄▄", "hi", "▀▀"])
    #expect(frame(card, .ascii).lines == ["  ", "hi", "  "])
    for tier in GlyphTier.allCases {
      #expect(ChromeGlyphs.standard(for: tier).focusRail == BorderSet.accentBar.forHost(tier).left)
    }
  }

  @Test func bevelSwapsEdges() {
    let button = Text("hi").padding(1).background(Color.blue)
    let raised = frame(button.bevel(.blue))
    let pressed = frame(button.bevel(.blue, state: .pressed))
    #expect(raised.lines == ["┌──┐", "│hi│", "└──┘"])
    #expect(pressed.lines == raised.lines)
    #expect(raised.cells[0][1].style?.foregroundColor != pressed.cells[0][1].style?.foregroundColor)
    #expect(raised.cells[0][1].style?.foregroundColor == pressed.cells[2][1].style?.foregroundColor)
    #expect(frame(button.bevel(.blue), .ascii).lines == ["+--+", "|hi|", "+--+"])
  }

  @Test func tiles() {
    let tiles: [(TileStyle.Pattern, String, String)] = [
      (.hatchForward, "╱╱", "//"), (.hatchBackward, "╲╲", "\\\\"),
      (.crosshatch, "╳╳", "xx"), (.diamond, "╱╲", "/\\"),
      (.horizontalLines, "──", "--"), (.verticalLines, "││", "||"), (.grid, "┼┼", "++"),
    ]
    for (pattern, unicode, ascii) in tiles {
      let view = Rectangle().fill(TileStyle(pattern, foreground: .blue)).frame(width: 2, height: 2)
      #expect(frame(view).lines.first == unicode)
      #expect(frame(view, .ascii).lines.first == ascii)
    }
  }

  @Test func guides() {
    let styles: [(AnyOutlineStyle, String, String)] = [
      (.heavy, "┣━ ", "┗━ "), (.dashed, "├╌ ", "╰╌ "), (.ascii, "|- ", "'- "),
    ]
    for (style, branch, leaf) in styles {
      var snapshot = StyleEnvironmentSnapshot()
      let guides = style.resolveStyle(for: .init(styleEnvironment: snapshot))
      #expect(guides.branchConnector == branch)
      #expect(guides.leafConnector == leaf)
      snapshot.glyphTier = .ascii
      let ascii = style.resolveStyle(for: .init(styleEnvironment: snapshot))
      #expect(ascii.branchConnector == "|- ")
      #expect(ascii.leafConnector == "'- ")
    }
  }
}

extension GlyphPresetTests {
  @Test func quarterReversesOnlyOpaquePairs() {
    let view = Text("hi").padding(1).background(Color.blue)
    let panel = frame(view.border(Color.red, style: .init(borderSet: .quarter)))
    #expect(panel.lines == ["▛▆▆▜", "▎hi▊", "▙▂▂▟"])
    #expect(panel.cells[1][0].style?.foregroundColor == .red)
    #expect(panel.cells[1][3].style?.foregroundColor == .blue)
    #expect(panel.cells[1][3].style?.backgroundColor == .red)
    #expect(panel.cells[0][1].style?.foregroundColor == .blue)
    let clear = frame(Text("hi").padding(1).border(Color.red, style: .init(borderSet: .quarter)))
    #expect(clear.cells[1][3].style?.foregroundColor == .red)
    #expect(clear.cells[1][3].style?.backgroundColor == nil)
    let translucent = frame(view.border(Color.red.opacity(0.4), style: .init(borderSet: .quarter)))
    #expect(translucent.cells[1][3].style?.backgroundColor != .red)
  }

  @Test func quarterResolvesForTerminalAndBrowser() throws {
    let ink = Color(red: 1, green: 0, blue: 0)
    let paper = Color(red: 0, green: 0, blue: 1)
    let surface = frame(
      Text("hi").padding(1).background(paper).border(ink, style: .init(borderSet: .quarter)))
    let edge = surface.cells[1][3]
    var table = HostWireStyleTable(gridSize: nil)
    let encoded = table.index(for: edge.style)
    let index = try #require(encoded)
    let style = table.encodedElements[index].lowercased()
    #expect(style.contains("\"fg\":\"#0000ffff\""))
    #expect(style.contains("\"bg\":\"#ff0000ff\""))
    let terminal = TerminalCellTextRenderer(capabilityProfile: .trueColor)
    var state = TerminalCellTextRenderer.RenderState()
    var output = ""
    terminal.appendRenderedCells(in: [edge], from: 0, to: 1, into: &output, state: &state)
    terminal.closeRenderState(&state, into: &output)
    #expect(output == "\u{1B}[38;2;0;0;255;48;2;255;0;0m▊\u{1B}[0m")
  }
}

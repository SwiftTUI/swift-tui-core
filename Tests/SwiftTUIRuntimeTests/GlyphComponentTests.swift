import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
struct GlyphComponentTests {
  private func frame(
    _ content: some View, _ tier: GlyphTier = .standard, width: Int = 36, height: Int = 1
  ) -> RasterSurface {
    DefaultRenderer().render(
      content.environment(\.glyphTier, tier).environment(
        \.terminalSize, .init(width: width, height: height)),
      context: .init(identity: testIdentity("Samples")),
      proposal: .init(width: width, height: height)
    ).rasterSurface
  }

  @Test func badgesAndRails() {
    let chip = Chip("new")
    #expect(frame(chip.environment(\.colorLevel, .trueColor)).lines == ["▐new▌"])
    #expect(frame(chip.environment(\.colorLevel, .ansi16)).lines == ["[new]"])
    #expect(frame(chip, .ascii).lines == ["[new]"])
    #expect(frame(Text("inbox").badge(0)).lines == ["inbox"])
    #expect(frame(Text("inbox").badge(2), .ascii).lines.joined().contains("[2]"))
    #expect(ListSelectionIndicator.allCases.map { $0.glyph(for: .standard) } == Array("▌❯›▸>"))
    #expect(ListSelectionIndicator.allCases.allSatisfy { $0.glyph(for: .ascii) == ">" })
    let tabs = TabView(selection: Binding.constant(1)) {
      Tab("One", value: 1) { Text("page") }.badge(42)
    }
    #expect(frame(tabs, height: 10).lines.joined().contains("42"))
  }

  @Test func transcriptAndPath() {
    let transcript = VStack(alignment: .leading, spacing: 0) {
      TranscriptRow("question")
      TranscriptRow("line", kind: .continuation)
      TranscriptRow("reply", kind: .result, streaming: true)
    }
    let normal = frame(ScrollView { transcript }, height: 10).lines.joined()
    #expect(normal.contains("• question"))
    #expect(normal.contains("┊ line"))
    #expect(normal.contains("⎿ reply▍"))
    #expect(frame(transcript, .basic, height: 3).lines.joined().contains("└ reply"))
    let rows = frame(List { transcript }, .ascii, height: 10).lines.joined()
    #expect(rows.contains("+ reply_"))
    #expect(rows.allSatisfy { $0.isASCII })
    let path = Breadcrumb(["home", "terminal", "doc"])
    #expect(frame(path, .ascii).lines.joined().contains("home > terminal > doc"))
    #expect(frame(path, width: 8).lines.joined().contains("doc"))
    #expect(SegmentSeparator.powerline.text(for: .ascii) == ">")
    #expect(SegmentSeparator.inset.text(for: .basic) == "▏▕")
  }

  @Test func pageWindows() {
    #expect(PageIndicator.dots(count: .max, current: .max, width: 4, tier: .ascii) == "...*")
    #expect(PageIndicator.dots(count: 12, current: 5, width: 3, tier: .standard) == "○●○")
    #expect(PageIndicator.dots(count: -1, current: 1, width: 2, tier: .ascii).isEmpty)
    #expect(
      frame(PageIndicator(count: 5, selection: .constant(1)), .ascii, width: 5).lines == [".*..."])
  }

  @Test func hintsAndStatus() throws {
    let copy = KeyHint(.init(.character("c"), modifiers: .ctrl), "Copy", priority: 3)
    let save = KeyHint(.init(.return), "Save")
    let bar = KeyHintBar([save, copy])
    #expect(bar.visible(width: 7, glyphs: .standard(for: .ascii)) == [1])
    #expect(bar.visible(width: 6, glyphs: .standard(for: .ascii)).isEmpty)
    #expect(frame(bar, .ascii).lines.joined().contains("Enter Save | ^C Copy"))
    #expect(frame(bar).lines.joined().contains("⏎ Save · ⌃C Copy"))
    let status = StatusBar {
      Text("host")
    } middle: {
      Text("editor")
    } trailing: {
      Text("12:45")
    }
    let wide = frame(status, width: 20)
    try #require(wide.lines.count == 1)
    #expect(wide.lines[0].hasPrefix("host"))
    #expect(wide.lines[0].hasSuffix("12:45"))
    #expect(frame(status, width: 9).lines == ["host12:45"])
    #expect(frame(status, width: 5).lines == ["12:45"])
  }

  @Test func menuKeyboardNavigation() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("CommandBar"), size: .init(width: 50, height: 12)
    ) {
      MenuBar([
        .init("File", commands: [.init("Open") {}]),
        .init("View", commands: [.init("Grid", isChecked: true, chord: .init(.return)) {}]),
      ])
    }
    defer { harness.shutdown() }
    _ = try harness.clickText("File")
    #expect(harness.frame.contains("Open"))
    _ = try harness.pressKey(.init(.escape))
    _ = try harness.pressKey(.init(.arrowRight))
    _ = try harness.pressKey(.init(.return))
    #expect(harness.frame.contains("Grid"))
    #expect(harness.frame.contains("✓"))
    #expect(harness.frame.contains("⏎"))
    _ = try harness.pressKey(.init(.escape))
    #expect(!harness.frame.contains("Grid"))
  }

  @Test func shadows() {
    let tile = Text("AB\nCD").frame(width: 2, height: 2)
    func painted(_ shadow: CellShadow?, _ tier: GlyphTier = .standard) -> RasterSurface {
      frame(
        ZStack(alignment: .topLeading) {
          Text("12345\n12345\n12345").foregroundStyle(Color.white).background(Color.blue)
          tile.shadow(shadow)
        }, tier, width: 5, height: 3)
    }
    #expect(frame(tile.shadow(.dimmed), width: 2, height: 2).lines == ["AB", "CD"])
    let neighbors = HStack(spacing: 0) {
      tile.shadow(.dimmed)
      Text("X")
    }
    #expect(frame(neighbors, width: 3, height: 2).lines.joined().contains("X"))
    let plain = painted(nil)
    let dim = painted(.dimmed)
    #expect(plain.lines == dim.lines)
    #expect(plain.cells[1][2].style != dim.cells[1][2].style)
    #expect(plain.cells[1][1].style == dim.cells[1][1].style)
    #expect(painted(.shade(.light)).lines == ["AB345", "CD░45", "1░░45"])
    #expect(painted(.halfBlock).lines == ["AB▖45", "CD▌45", "▝▀▘45"])
    #expect(painted(.halfBlock, .ascii).lines == plain.lines)
    #expect(painted(.shade(.light), .ascii).lines == ["AB345", "CD.45", "1..45"])
  }
}

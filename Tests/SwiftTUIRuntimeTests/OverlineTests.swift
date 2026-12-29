import SwiftTUICore
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

@testable import SwiftTUIRuntime

@MainActor
@Suite struct OverlineTests {
  @Test("overline survives rasterization and the host wire without another row")
  func rasterAndWire() throws {
    let renderer = ViewTestRenderer()
    let frame = renderer.render(Text("A B").overline().bold())
    #expect(frame.rasterSurface.lines == ["A B"])
    let run = try #require(frame.rasterSurface.styleRuns.first)
    #expect(run.length == 3)
    #expect(run.style.emphasis == [.bold, .overline])
    #expect(run.style.emphasis.debugNames == ["bold", "overline"])
    var table = HostWireStyleTable(gridSize: nil)
    #expect(table.index(for: run.style) == 1)
    #expect(table.encodedElements[1].contains("\"em\":33"))
    let cleared = renderer.render(Text("B").overline().italic().overline(false))
    #expect(cleared.rasterSurface.styleRuns.first?.style.emphasis == .italic)
  }

  @Test("SGR 53 is emitted and reset only for identified supporting terminals")
  func terminalOutput() {
    func render(_ profile: TerminalCapabilityProfile, mixed: Bool = false) -> String {
      let renderer = TerminalCellTextRenderer(capabilityProfile: profile)
      var state = TerminalCellTextRenderer.RenderState()
      let style = ResolvedTextStyle(emphasis: mixed ? [.bold, .overline] : .overline)
      let cells = [RasterCell(character: "A", style: style), RasterCell(character: "B")]
      var result = ""
      renderer.appendRenderedCells(in: cells, from: 0, to: 2, into: &result, state: &state)
      renderer.closeRenderState(&state, into: &result)
      return result
    }
    var profile = TerminalCapabilityProfile.trueColor
    #expect(render(profile) == "AB")
    #expect(render(profile, mixed: true) == "\u{1B}[1mA\u{1B}[0mB")
    profile.terminalName = "ghostty"
    for version in [nil, "1.3.9", "unknown"] {
      profile.terminalVersion = version
      #expect(render(profile) == "AB")
    }
    profile.terminalVersion = "v1.4.0"
    #expect(render(profile) == "\u{1B}[53mA\u{1B}[0mB")
    profile.terminalName = "wezterm"
    #expect(render(profile, mixed: true) == "\u{1B}[1;53mA\u{1B}[0mB")
    profile.emitsStyleEscapeSequences = false
    #expect(render(profile) == "AB")
  }
}

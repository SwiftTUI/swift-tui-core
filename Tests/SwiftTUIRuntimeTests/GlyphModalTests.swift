import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

private struct PlainPanel: PromptStyle, SheetStyle {
  let old: Bool
  var snapshotLabel: String { "plain-panel" }

  func resolveStyle(for configuration: PromptStyleConfiguration) -> ResolvedPromptSurfaceStyle {
    var style = configuration.defaultResolvedStyle
    if old {
      style.backdropOpacity = 0
      style.borderStroke = .single
    }
    return style
  }

  func resolveStyle(for configuration: SheetStyleConfiguration) -> ResolvedSheetSurfaceStyle {
    var style = configuration.defaultResolvedStyle
    if old {
      style.backdropOpacity = 0
      style.borderStroke = .single
    }
    return style
  }
}

@MainActor
struct GlyphModalTests {
  enum Panel: CaseIterable { case alert, confirmation, sheet }

  private func capture(
    _ panel: Panel, light: Bool, old: Bool = false, reduced: Bool = false,
    tier: GlyphTier = .standard
  ) -> RasterSurface {
    let appearance = TerminalAppearance(
      foregroundColor: light ? .black : .white, backgroundColor: light ? .white : .black,
      tintColor: .blue)
    let base = Text("Inbox")
      .frame(width: 42, height: 16, alignment: .topLeading)
      .foregroundStyle(appearance.foregroundColor)
      .background(appearance.backgroundColor)
    let view = Group {
      switch panel {
      case .alert: base.alert("Save", isPresented: .constant(true))
      case .confirmation: base.confirmationDialog("Save", isPresented: .constant(true))
      case .sheet: base.sheet("Save", isPresented: .constant(true)) { Text("Review") }
      }
    }
    .promptStyle(PlainPanel(old: old)).sheetStyle(PlainPanel(old: old))
    .environment(\.terminalAppearance, appearance)
    .environment(\.accessibilityReduceTransparency, reduced)
    .environment(\.glyphTier, tier)
    return DefaultRenderer().render(
      view, context: .init(identity: testIdentity("Modal")),
      proposal: .init(width: 42, height: 16)
    ).rasterSurface
  }

  @Test func modalWeightAndDimming() {
    for panel in Panel.allCases {
      for light in [true, false] {
        let before = capture(panel, light: light, old: true)
        let after = capture(panel, light: light)
        #expect(before.lines.joined().contains("┌"))
        #expect(after.lines.joined().contains("╔"))
        #expect(after.lines[0].hasPrefix("Inbox"))
        let was = before.cells[0][0].style?.foregroundColor
        let now = after.cells[0][0].style?.foregroundColor
        #expect(was != now)
        #expect(now?.hexString() == (light ? "#3A3A3A" : "#8F8F8F"))
      }
      #expect(capture(panel, light: false, reduced: true).lines[0].hasPrefix("░"))
      #expect(capture(panel, light: true, reduced: true, tier: .ascii).lines[0].hasPrefix("."))
    }
  }
}

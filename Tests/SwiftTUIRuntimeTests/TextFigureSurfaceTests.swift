import SwiftTUIVendorFiglet
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct TextFigureSurfaceTests {
  @Test("TextFigure.Font preserves every public spelling and its position in the picker")
  func publicFontSelection() {
    let fonts: [TextFigure.Font] = TextFigureFont.allCases
    let names = [
      "208", "3d", "ansi-shadow", "bloodyx", "calvin-sm", "cnerip", "doom", "future", "pagga",
      "slant", "sm-block", "small", "standard", "digits",
    ]
    #expect(TextFigure.availableFonts == fonts)
    #expect(fonts.map(\.rawValue) == names)
    #expect(names.compactMap(TextFigure.Font.init(rawValue:)) == fonts)
    for font in fonts {
      let payload = TextFigurePayload(content: font == .digits ? "12:05" : "ABC", font: font)
      #expect(TextFigureSupport.layoutMetrics(for: payload).renderedFont == font)
    }
  }

  @Test("Clock digits occupy a fixed four by five grid and support numeric punctuation")
  func clockDigits() throws {
    let font = try TextFigureFont.digits.loadFigureFont()
    for value in ["00:00", "11:11", "23:59", "88:88", "09:08"] {
      let metrics = try Figlet(font: font).layoutMetrics(for: value)
      #expect(metrics.idealSize.width == 18)
      #expect(metrics.idealSize.height == 5)
    }
    for glyph in "0123456789:.-" {
      let rows = try Figlet(font: font).renderSurface(String(glyph)).rows
      #expect(rows.count == 5)
      #expect(rows.joined().contains { $0.character == "#" })
    }
  }

  @Test("Embedded fonts draw their documented letters, digits and punctuation")
  func embeddedCoverage() throws {
    // Inspect raw font surfaces so a successful fallback cannot mask a lost glyph.
    let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    let digits = "0123456789"
    let printable = (33...126).compactMap(UnicodeScalar.init).map { Character($0) }
    for name in TextFigure.availableFonts {
      let expected: String =
        switch name {
        case .digits: digits + ":.-"
        case .font208: letters + digits
        case .bloodyx: letters + "!."
        case .cnerip: letters + digits + "!\".|"
        case .ansiShadow: letters + digits + "!#$%&()*,-./:;<>?@[]^_"
        case .calvinSm: letters + digits + "!#$%&*,-.?@[]^_"
        case .font3D, .doom, .future, .pagga, .slant, .smBlock, .small, .standard:
          String(printable)
        }
      let font = try name.loadFigureFont()
      let figlet = Figlet(font: font)
      let visible = try printable.filter { character in
        let surface = try figlet.renderSurface(String(character))
        return surface.rows.contains { row in row.contains { !$0.character.isWhitespace } }
      }
      #expect(Set(visible) == Set(expected), "\(name)")
      #expect(font.covers(" \n" + expected), "\(name)")
      for character in printable where !expected.contains(character) {
        let payload = TextFigurePayload(content: String(character), font: name)
        #expect(TextFigureSupport.layoutMetrics(for: payload).renderedFont == .standard)
      }
    }
  }

  @Test("A missing digit or colon switches the whole clock to the standard font")
  func clockFallback() {
    for proposal in [ProposedSize.unspecified, .init(width: 10, height: nil)] {
      let standard = render(TextFigure("12:45"), proposal: proposal)
      #expect(!standard.rasterSurface.lines.joined().isEmpty)
      for font in [TextFigureFont.bloodyx, .font208, .calvinSm, .cnerip] {
        let clock = render(TextFigure("12:45", font: font), proposal: proposal)
        #expect(clock.measuredTree.measuredSize == standard.measuredTree.measuredSize)
        #expect(clock.rasterSurface == standard.rasterSurface)
      }
    }
  }

  @Test("Plain fallback preserves explicit line breaks and the figure's color mode")
  func plainFallback() {
    let figure = render(
      TextFigure("A B\r\n日本", font: .bloodyx, colorMode: .override(Color.cyan)))
    #expect(figure.rasterSurface.lines == ["A B", "日本"])
    #expect(foregroundColors(in: figure).contains(.cyan))
  }

  @Test("TextFigure renders the embedded standard font at its ideal width")
  func textFigureRendersStandardFontAtIdealWidth() {
    let artifacts = render(TextFigure("Hi"))
    let standardFont = embeddedFont(named: "standard")
    let metrics = TextFigureSupport.layoutMetrics(
      for: .init(content: "Hi", font: standardFont)
    )

    #expect(metrics.idealSize == .init(width: 9, height: 6))
    #expect(artifacts.measuredTree.measuredSize == .init(width: 9, height: 6))
    #expect(artifacts.placedTree.bounds.size == .init(width: 9, height: 6))

    #expect(
      artifacts.rasterSurface.lines == [
        " _   _ _",
        "| | | (_)",
        "| |_| | |",
        "|  _  | |",
        "|_| |_|_|",
        "",
      ])
  }

  @Test("TextFigure renders alternate embedded fonts")
  func textFigureRendersAlternateEmbeddedFonts() {
    let artifacts = render(TextFigure("Hi", font: embeddedFont(named: "slant")))

    #expect(
      artifacts.rasterSurface.lines == [
        "    __  ___",
        "   / / / (_)",
        "  / /_/ / /",
        " / __  / /",
        "/_/ /_/_/",
        "",
      ])
  }

  @Test("finite width proposals reflow TextFigure output")
  func finiteWidthProposalsReflowTextFigureOutput() {
    let artifacts = render(
      TextFigure("Hi"),
      proposal: .init(width: 8, height: .unspecified)
    )

    #expect(
      artifacts.rasterSurface.lines == [
        " _   _",
        "| | | |",
        "| |_| |",
        "|  _  |",
        "|_| |_|",
        "",
        " _",
        "(_)",
        "| |",
        "| |",
        "|_|",
        "",
      ])
  }

  @Test("widths below the figure minimum clip without rewrapping again")
  func widthsBelowMinimumClipWithoutDoubleWrapping() {
    let artifacts = render(
      TextFigure("Hi"),
      proposal: .init(width: 4, height: .unspecified)
    )

    #expect(
      artifacts.rasterSurface.lines == [
        " _  ",
        "| | ",
        "| |_",
        "|  _",
        "|_| ",
        "",
        " _",
        "(_)",
        "| |",
        "| |",
        "|_|",
        "",
      ])
  }

  @Test("generic view styling propagates to TextFigure output")
  func genericViewStylingPropagatesToTextFigureOutput() {
    let artifacts = render(
      TextFigure("Hi")
        .foregroundStyle(Color.red)
        .opacity(0.4)
        .underline()
        .strikethrough()
    )

    let styleRuns = artifacts.rasterSurface.styleRuns
    #expect(!styleRuns.isEmpty)
    // Opacity is baked into the foreground color at rasterize time so
    // the presentation layer emits a smoothly interpolated RGB instead
    // of the binary SGR "faint" attribute.  The foreground color is
    // therefore no longer pure red and the style's opacity is normalized
    // to 1.0 after baking.
    #expect(
      styleRuns.contains { run in
        guard let fg = run.style.foregroundColor else { return false }
        // The baked color sits strictly between red and the theme
        // background — it should not be the untouched red sentinel.
        return fg != Color.red && run.style.opacity == 1.0
      }
    )
    #expect(styleRuns.contains { $0.style.underlineStyle != nil })
    #expect(styleRuns.contains { $0.style.strikethroughStyle != nil })
  }

  @Test("TextFigure preserves authored TDF colors by default")
  func textFigurePreservesAuthoredTDFColorsByDefault() {
    let artifacts = render(TextFigure("x", font: embeddedFont(named: "208")))
    let palette = TerminalAppearance.fallback.palette
    let foregrounds = foregroundColors(in: artifacts)

    #expect(!foregrounds.isEmpty)
    #expect(
      foregrounds.contains { color in
        color == palette.red || color == palette.brightRed
      })
  }

  @Test("TextFigure monochrome color mode strips authored colors")
  func textFigureMonochromeColorModeStripsAuthoredColors() {
    let artifacts = render(
      TextFigure("x", font: embeddedFont(named: "208"))
        .textFigureColorMode(.monochrome)
        .foregroundStyle(Color.green)
    )
    let foregrounds = foregroundColors(in: artifacts)

    #expect(!foregrounds.isEmpty)
    #expect(foregrounds.allSatisfy { $0 == Color.green })
  }

  @Test("TextFigure override color mode replaces authored colors")
  func textFigureOverrideColorModeReplacesAuthoredColors() {
    let artifacts = render(
      TextFigure("x", font: embeddedFont(named: "208"))
        .textFigureColorMode(.override(Color.cyan))
        .foregroundStyle(Color.red)
    )
    let foregrounds = foregroundColors(in: artifacts)

    #expect(!foregrounds.isEmpty)
    #expect(foregrounds.allSatisfy { $0 == Color.cyan })
  }

  @Test("fractional opacity produces distinct blended foreground colors")
  func fractionalOpacityProducesDistinctForegroundColors() {
    // Guards against a regression to binary "faint" opacity rendering:
    // two different opacity values on the same color must produce two
    // visibly different foreground colors in the raster so animated
    // fades look smooth.
    let dim = render(
      Text("Hi").foregroundStyle(Color.red).opacity(0.3)
    )
    let bright = render(
      Text("Hi").foregroundStyle(Color.red).opacity(0.9)
    )

    let dimFg = dim.rasterSurface.styleRuns.first?.style.foregroundColor
    let brightFg = bright.rasterSurface.styleRuns.first?.style.foregroundColor
    #expect(dimFg != nil)
    #expect(brightFg != nil)
    #expect(
      dimFg != brightFg,
      "distinct opacity values must produce distinct blended foreground colors"
    )
    // Both style runs should carry opacity == 1.0 after baking.
    #expect(dim.rasterSurface.styleRuns.first?.style.opacity == 1.0)
    #expect(bright.rasterSurface.styleRuns.first?.style.opacity == 1.0)
  }

  private func render<V: View>(
    _ view: V,
    proposal: ProposedSize = .unspecified
  ) -> RenderResult {
    DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity("Root")),
      proposal: proposal
    )
  }

  private func embeddedFont(named name: String) -> TextFigure.Font {
    guard let font = TextFigure.availableFonts.first(where: { $0.rawValue == name }) else {
      fatalError("Missing embedded TextFigure font \(name)")
    }
    return font
  }

  private func foregroundColors(
    in artifacts: RenderResult
  ) -> [Color] {
    artifacts.rasterSurface.styleRuns.compactMap(\.style.foregroundColor)
  }
}

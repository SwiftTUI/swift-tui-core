import Testing

@testable import SwiftTUIRuntime

@Suite
struct TerminalCellEncodingTests {
  @Test("legacy and current chrome have stable one-cell ASCII forms")
  func chromeASCII() {
    let renderer = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    let surface = RasterSurface(lines: ["◉○◐☑☒☐⊟▾▸▴◂◃▹◆◇◔◑◕✓✗⚠ℹ"])
    #expect(renderer.render(surface) == "*o-xx-=v>^<[]*oooo+x!i")
  }

  @Test("a contextual ASCII fallback cannot escape its glyph or change a wide span")
  func contextualFallback() throws {
    var style = ResolvedTextStyle()
    style.terminalFallback = .init(for: "🌍", replacement: "|")
    let original = RasterCell(character: "🌍", spanWidth: 2, style: style)
    var changed = original
    changed.character = "界"
    let row: [RasterCell] = [
      original, .init(spanWidth: 0, continuationLeadX: 0), changed,
      .init(spanWidth: 0, continuationLeadX: 2), .init(character: " ", style: style),
      .init(character: "X", style: style),
    ]
    let renderer = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    let batch = try #require(renderer.renderRowBatch(row: 0, currentRow: row, spans: [0..<6]))
    #expect(batch.renderedBatch == "| ?? X")
    #expect(batch.cellsChanged == 6)
  }

  static let profiles: [TerminalCapabilityProfile] = [
    .trueColor, .ansi256, .ansi16, .previewUnicode, .previewASCII,
    .init(
      glyphLevel: .ascii, colorLevel: .ansi16, emitsStyleEscapeSequences: true,
      supportsHyperlinks: true),
  ]

  @Test(
    "a repeated spinner glyph can advance in ASCII without adding style escapes",
    arguments: profiles)
  func repeatedSpinnerGlyph(profile: TerminalCapabilityProfile) {
    func row(_ marker: Character) -> [RasterCell] {
      var style = ResolvedTextStyle()
      style.terminalFallback = .init(for: "⠋", replacement: marker)
      return [.init(character: "⠋", style: style), .init(character: " ", style: style)]
    }
    let first = row("|")
    let repeated = row("-")
    let renderer = TerminalSurfaceRenderer(capabilityProfile: profile)
    #expect(renderer.renderRow(first) == (profile.glyphLevel == .ascii ? "|" : "⠋"))
    #expect(renderer.renderRow(repeated) == (profile.glyphLevel == .ascii ? "-" : "⠋"))
    let damage = TerminalSurfaceDamageRenderer(
      capabilityProfile: profile, terminalBackgroundColor: nil)
    #expect(damage.diffSpans(previousRow: first, currentRow: repeated, width: 1) == [0..<1])
  }

  @Test("link runs preserve authored URI bytes and sanitizer collisions", arguments: profiles)
  func hyperlinkTransitions(profile: TerminalCapabilityProfile) {
    let renderer = TerminalCellTextRenderer(capabilityProfile: profile)
    var state = TerminalCellTextRenderer.RenderState()
    var output = ""
    let destinations: [String?] = [
      "https://a.test", "https://a.test\u{07}",
      "https://a.test/é", "https://a.test/e\u{301}",
      "", nil, "\u{1B}\\\u{07}", "https://a.test",
    ]
    for (index, destination) in destinations.enumerated() {
      let character = Character(String(index))
      renderer.appendRenderedCells(
        in: Array(repeating: RasterCell(character: character, hyperlink: destination), count: 2),
        from: 0, to: 2, into: &output, state: &state)
    }
    renderer.closeRenderState(&state, into: &output)

    let close = "\u{1B}]8;;\u{1B}\\"
    let expected =
      profile.supportsHyperlinks
      ? "\u{1B}]8;;https://a.test\u{1B}\\0011" + close
        + "\u{1B}]8;;https://a.test/%C3%A9\u{1B}\\22" + close
        + "\u{1B}]8;;https://a.test/e%CC%81\u{1B}\\33" + close
        + "445566\u{1B}]8;;https://a.test\u{1B}\\77" + close
      : "0011223344556677"
    #expect(output == expected)
  }

  @Test("canonically reordered marks with equal byte counts remain distinct URLs")
  func canonicallyReorderedDestinations() {
    let first = "https://a.test/a\u{301}\u{323}"
    let second = "https://a.test/a\u{323}\u{301}"
    #expect(first == second)
    #expect(first.utf8.count == second.utf8.count)
    let output = TerminalSurfaceRenderer(capabilityProfile: .trueColor).render(
      RasterSurface(
        size: .init(width: 2, height: 1),
        cells: [
          [
            RasterCell(character: "A", hyperlink: first),
            RasterCell(character: "B", hyperlink: second),
          ]
        ]))
    #expect(
      output == "\u{1B}]8;;https://a.test/a%CC%81%CC%A3\u{1B}\\A\u{1B}]8;;\u{1B}\\"
        + "\u{1B}]8;;https://a.test/a%CC%A3%CC%81\u{1B}\\B\u{1B}]8;;\u{1B}\\")
  }

  @Test("closing a run reopens a cached link and re-emits its style", arguments: profiles)
  func closeAndReopen(profile: TerminalCapabilityProfile) {
    let renderer = TerminalCellTextRenderer(capabilityProfile: profile)
    var state = TerminalCellTextRenderer.RenderState()
    var output = ""
    let row = [
      RasterCell(
        character: "X", style: .init(emphasis: .bold), hyperlink: "https://a.test/é")
    ]
    for _ in 0..<2 {
      renderer.appendRenderedCells(in: row, from: 0, to: 1, into: &output, state: &state)
      renderer.closeRenderState(&state, into: &output)
    }
    let single =
      (profile.supportsHyperlinks ? "\u{1B}]8;;https://a.test/%C3%A9\u{1B}\\" : "")
      + (profile.emitsStyleEscapeSequences ? "\u{1B}[1m" : "") + "X"
      + (profile.supportsHyperlinks ? "\u{1B}]8;;\u{1B}\\" : "")
      + (profile.emitsStyleEscapeSequences ? "\u{1B}[0m" : "")
    #expect(output == single + single)
  }

  @Test(
    "row batches count owned columns including placeholders and out-of-row blanks",
    arguments: profiles)
  func rowBatchMetrics(profile: TerminalCapabilityProfile) throws {
    let row: [RasterCell] = [
      .init(character: "A"),
      .init(character: "界", spanWidth: 2),
      .init(spanWidth: 0, continuationLeadX: 1),
      .init(character: "\u{301}", spanWidth: 0),
      .init(character: "\u{1B}"),
      .init(character: "B"),
    ]
    let renderer = TerminalSurfaceRenderer(capabilityProfile: profile)
    let batch = try #require(renderer.renderRowBatch(row: 3, currentRow: row, spans: [0..<6]))
    #expect(batch.cellsChanged == 6)
    #expect(batch.spanUpdates.map(\.cellsChanged) == [6])
    let ascii = profile.glyphLevel == .ascii
    // The standalone mark becomes a space. It is the ESC replacement, U+FFFD,
    // that has unresolved width and needs an absolute anchor before B.
    let positioned = ascii ? "A?? ?B" : "A界 �\u{1B}[4;6HB"
    #expect(batch.renderedBatch == positioned)
    let surface = RasterSurface(size: .init(width: 9, height: 4), cells: [[], [], [], row])
    #expect(
      fullRepaintWriteSteps(for: surface, capabilityProfile: profile) == [
        "\u{1B}[4;1H", positioned,
      ])
    let plain = ascii ? "A?? ?B" : "A界 �B"
    #expect(renderer.render(surface) == "\r\n\r\n\r\n" + plain)

    let partial = try #require(
      renderer.renderRowBatch(
        row: 3, currentRow: row, spans: [2..<3, 4..<5, 7..<9, 1..<1]))
    #expect(partial.spanUpdates.map(\.cellsChanged) == [0, 1, 2])
    #expect(partial.cellsChanged == 3)
    let expectedPartial = ascii ? "\u{1B}[2C?\u{1B}[2C  " : "\u{1B}[2C�\u{1B}[4;8H  "
    #expect(partial.anchorColumn == 2)
    #expect(partial.renderedBatch == expectedPartial)
    #if !canImport(WASILibc)
      let builder = TerminalOutputEmissionBuilder(
        capabilityProfile: profile, usesTerminalEditOperations: false,
        imageRenderer: TerminalImageRenderer(repository: ImageAssetRepository()),
        fallbackBackground: .black, terminalBackgroundColor: nil)
      func output(_ plan: TerminalOutputPlan) -> String {
        var transmitted: Set<UInt32> = []
        var resident: Set<UInt32> = []
        return builder.build(
          for: surface, plan: plan, graphicsCapabilities: .none,
          transmittedKittyImages: &transmitted, residentKittyImageData: &resident
        ).output
      }
      let raw = TerminalOutputPlan.incremental(
        rowBatches: [partial], graphicsReplay: .none, surfaceSize: surface.size)
      #expect(output(raw) == "\u{1B}[4;3H" + expectedPartial)

      let planner = TerminalOutputPlanner(capabilityProfile: profile)
      let initial = planner.plan(previousSurface: nil, currentSurface: surface)
      #expect(output(initial) == "\u{1B}[2J\u{1B}[1;1H\u{1B}[4;1H" + positioned)

      // An ordinary diff expands a changed continuation back to its lead,
      // so the caller addresses column 2 instead of raw column 3.
      var previous = surface
      previous.cells[3][2].style = .init(emphasis: .bold)
      previous.cells[3][4] = .init(character: "X")
      previous.cells[3][5] = .init(character: "Y")
      let patch = planner.plan(previousSurface: previous, currentSurface: surface)
      #expect(patch.cellsChanged == 4)
      let payload = ascii ? "??\u{1B}[1C?B" : "界\u{1B}[1C�\u{1B}[4;6HB"
      #expect(output(patch) == "\u{1B}[4;2H" + payload)
    #endif
    #expect(renderer.renderRowBatch(row: 0, currentRow: row, spans: [0..<0]) == nil)
  }

  @Test(
    "a partial wide lead advances two columns and its continuation advances none",
    arguments: profiles)
  func partialWideSpans(profile: TerminalCapabilityProfile) throws {
    let row: [RasterCell] = [
      .init(character: "A"), .init(character: "界", spanWidth: 2),
      .init(spanWidth: 0, continuationLeadX: 1), .init(character: "B"), .init(character: "C"),
    ]
    let renderer = TerminalSurfaceRenderer(capabilityProfile: profile)
    let lead = try #require(
      renderer.renderRowBatch(row: 0, currentRow: row, spans: [1..<2, 3..<4]))
    #expect(lead.renderedBatch == (profile.glyphLevel == .ascii ? "??B" : "界B"))
    #expect(lead.spanUpdates.map(\.cellsChanged) == [2, 1])
    let tail = try #require(renderer.renderRowBatch(row: 0, currentRow: row, spans: [2..<4]))
    #expect(tail.renderedBatch == "\u{1B}[1CB")
    #expect(tail.cellsChanged == 1)
    let skipped = try #require(
      renderer.renderRowBatch(row: 0, currentRow: row, spans: [0..<1, 2..<3, 4..<5]))
    #expect(skipped.renderedBatch == "A\u{1B}[3CC")
    #expect(skipped.spanUpdates.map(\.cellsChanged) == [1, 0, 1])
  }

  @Test("a sanitized control occupies one column even when U+FFFD is wide")
  func replacementWidth() throws {
    var narrow = TerminalCapabilityProfile.trueColor
    narrow.ambiguousCharacterWidth = 1
    var measuredWide = TerminalCapabilityProfile.trueColor
    measuredWide.ambiguousCharacterWidth = 2
    let forcedWide = TerminalCapabilityProfile.trueColor.applying(.init(ambiguousWidth: .wide))
    let row: [RasterCell] = [
      .init(character: "A"), .init(character: "\u{1B}"), .init(character: "B"),
    ]
    let surface = RasterSurface(size: .init(width: 3, height: 1), cells: [row])
    for (profile, expected) in [(narrow, "A�B"), (measuredWide, "A?B"), (forcedWide, "A?B")] {
      let renderer = TerminalSurfaceRenderer(capabilityProfile: profile)
      #expect(renderer.render(surface) == expected)
      #expect(renderer.renderRow(row, terminalRow: 0) == expected)
      let batch = try #require(renderer.renderRowBatch(row: 0, currentRow: row, spans: [0..<3]))
      #expect(batch.renderedBatch == expected)
      #expect(batch.cellsChanged == 3)
    }
  }
}

extension TerminalCellEncodingTests {
  @Test("Capable terminals retain the source palette entry with both color profiles")
  func explicitPaletteEntries() {
    var style = ResolvedTextStyle(foregroundColor: .red, backgroundColor: .blue)
    style.foregroundPaletteIndex = 70
    style.backgroundPaletteIndex = 8
    for profile in [TerminalCapabilityProfile.ansi256, .trueColor] {
      let renderer = TerminalCellTextRenderer(capabilityProfile: profile)
      var state = TerminalCellTextRenderer.RenderState()
      var text = ""
      renderer.appendRenderedCells(
        in: [RasterCell(character: "P", style: style)], from: 0, to: 1,
        into: &text, state: &state)
      #expect(text == "\u{1b}[38;5;70;48;5;8mP")
    }
    style.foregroundColor = .blue
    #expect(style.foregroundPaletteIndex == nil && style.backgroundPaletteIndex == 8)
  }
}

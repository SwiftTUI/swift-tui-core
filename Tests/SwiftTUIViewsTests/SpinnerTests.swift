import Testing

@_spi(StyleFixtures) @testable import SwiftTUIViews

@MainActor
@Suite("Spinner styles")
struct SpinnerTests {
  private func resolvedStyle(
    of style: AnySpinnerStyle,
    stage: Spinner.Stage = .active
  ) -> ResolvedSpinnerStyle {
    style.resolveStyle(
      for: SpinnerStyleConfiguration(
        stage: stage,
        accessibilityReduceMotion: false,
        styleEnvironment: StyleEnvironmentSnapshot()
      )
    )
  }

  @Test("the automatic style preserves the braille loop at 64 ms")
  func automaticPreservesBrailleLoopCadence() {
    let resolved = resolvedStyle(of: .automatic)
    #expect(resolved.activeFrames == ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"])
    #expect(resolved.interval == .milliseconds(64))
    #expect(resolved.foregroundStyle == nil)
  }

  @Test("the asterisk cycle keeps its glyphs and the gallery's 240 ms cadence")
  func asteriskCycleGlyphsAndCadence() {
    let resolved = resolvedStyle(of: .asteriskCycle)
    #expect(resolved.activeFrames == ["*", "·", "+", "÷"])
    #expect(resolved.interval == .milliseconds(240))
  }

  @Test("a custom glyph style resolves its own frames and cadence")
  func customGlyphStyleResolves() {
    let custom = GlyphSpinnerStyle(
      activeFrames: ["◡", "◟", "◜", "◠"],
      inactiveFrame: "○",
      finishedFrame: "●",
      interval: .milliseconds(120)
    )
    let resolved = resolvedStyle(of: AnySpinnerStyle(custom))
    #expect(resolved.activeFrames == ["◡", "◟", "◜", "◠"])
    #expect(resolved.inactiveFrame == "○")
    #expect(resolved.finishedFrame == "●")
    #expect(resolved.interval == .milliseconds(120))
  }

  @Test("equal-valued glyph styles compare equal for reuse; distinct values do not")
  func glyphStyleReuseEquality() {
    let a = AnySpinnerStyle(.moonPhase)
    let b = AnySpinnerStyle(.moonPhase)
    let c = AnySpinnerStyle(.globe)
    #expect(a.isEqualForReuse(to: b))
    #expect(!a.isEqualForReuse(to: c))
  }

  private static let standard: [AnySpinnerStyle] = [
    .automatic, .brailleRingFilled, .brailleBlockFill, .brailleSweep, .brailleDotOrbit,
    .brailleLoopFilled, .quadrantOrbit, .clockFace, .triangleCompass, .brailleRamp,
    .brailleLinePulse, .brailleDotFade, .brailleLineSweep, .brailleRing, .arcOrbit,
    .brailleLoop, .segmentedBar,
  ]

  private static let decorative: [AnySpinnerStyle] = [
    .circleOrbit, .barRise, .circleFill, .diamondPulse, .halfCircle, .diceRoll, .boxCornerOrbit,
    .shadeFade, .dotChase, .globe, .moonPhase, .arrowCompass, .glyphPulse, .blockCorners,
    .horizontalBarFill, .quadrantCorners, .verticalBarFill, .heavyArrowCompass, .lineCompass,
    .asteriskCycle, .oghamPulse,
  ]

  @Test("every built-in exposes a distinct snapshot label")
  func builtinSnapshotLabelsAreDistinct() {
    let labels = (Self.standard + Self.decorative).map(\.description)
    #expect(labels.count == 38)
    #expect(Set(labels).count == labels.count)
    #expect(labels.allSatisfy { $0.hasPrefix("SpinnerStyle.") })
  }

  @Test("the compass presets use only text symbols in one width class")
  func compassFrames() {
    let triangles = resolvedStyle(of: .triangleCompass).activeFrames
    let arrows = resolvedStyle(of: .arrowCompass).activeFrames
    #expect(triangles == ["▴", "▸", "▾", "◂"])
    #expect(arrows == ["←", "↑", "→", "↓"])
    for scalar in arrows.joined().unicodeScalars {
      #expect(EastAsianWidth.classify(scalar.value) == .ambiguous)
      #expect(!scalar.properties.isEmoji)
    }
  }

  @Test("every built-in's active frames share one terminal-cell width")
  func builtinActiveFramesShareOneWidth() {
    for builtin in Self.standard + Self.decorative {
      let frames = resolvedStyle(of: builtin).activeFrames
      let widths = Set(frames.map { $0.reduce(0) { $0 + cellWidth(of: $1) } })
      #expect(widths.count == 1, "\(builtin) mixes frame widths \(widths.sorted())")
      #expect(!widths.contains(0), "\(builtin) has a zero-width frame")
    }
  }

  @Test("non-decorative presets keep one width in every stage and use Neutral text glyphs")
  func standardPresetsUseStableGlyphs() {
    for builtin in Self.standard {
      let style = resolvedStyle(of: builtin)
      let frames = style.activeFrames + [style.inactiveFrame, style.finishedFrame]
      let widths = Set(frames.map { $0.reduce(0) { $0 + cellWidth(of: $1) } })
      #expect(widths.count == 1, "\(builtin) changes width between stages")
      for scalar in frames.joined().unicodeScalars where scalar != " " {
        #expect(EastAsianWidth.classify(scalar.value) == .neutral, "\(builtin) uses \(scalar)")
        #expect(!scalar.properties.isEmoji, "\(builtin) uses emoji-capable \(scalar)")
      }
    }
  }
}

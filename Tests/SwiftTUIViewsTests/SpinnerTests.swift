import Testing

@_spi(StyleFixtures) @testable import SwiftTUIViews

@MainActor
@Suite("Spinner styles")
struct SpinnerTests {
  private func resolvedStyle(
    of style: AnySpinnerStyle,
    stage: Spinner.Stage = .active,
    tier: GlyphTier = .standard
  ) -> ResolvedSpinnerStyle {
    var environment = StyleEnvironmentSnapshot()
    environment.glyphTier = tier
    return style.resolveStyle(
      for: SpinnerStyleConfiguration(
        stage: stage,
        accessibilityReduceMotion: false,
        styleEnvironment: environment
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

  @Test("ASCII presets have independent cadences and keep their width in every stage")
  func asciiPresets() {
    let line = resolvedStyle(of: .line)
    #expect(line.activeFrames == ["|", "/", "-", "\\"])
    #expect(line.interval == .milliseconds(100))
    let ellipsis = resolvedStyle(of: .ellipsis)
    #expect(ellipsis.activeFrames == [".  ", ".. ", "..."])
    #expect(ellipsis.interval == .milliseconds(300))
    #expect(ellipsis.inactiveFrame == "   ")
    #expect(ellipsis.finishedFrame == "   ")
    for tier in GlyphTier.allCases {
      #expect(resolvedStyle(of: .line, tier: tier) == line)
      #expect(resolvedStyle(of: .ellipsis, tier: tier) == ellipsis)
    }
    for tier in [GlyphTier.ascii, .basic] {
      #expect(resolvedStyle(of: .automatic, tier: tier) == line)
    }
  }

  @Test("every preset chooses all its frames before layout on restricted tiers")
  func restrictedPresets() {
    for tier in [GlyphTier.ascii, .basic] {
      for builtin in Self.standard + Self.decorative + Self.ascii {
        let style = resolvedStyle(of: builtin, tier: tier)
        for frame in style.activeFrames + [style.inactiveFrame, style.finishedFrame] {
          let valid = frame.unicodeScalars.allSatisfy {
            (0x20...0x7E).contains($0.value)
              || (tier == .basic && (0x2500...0x259F).contains($0.value))
          }
          #expect(valid && !frame.contains("?"), "\(builtin) uses \(frame) in \(tier)")
        }
      }
    }
    #expect(
      resolvedStyle(of: .barRise, tier: .basic).activeFrames
        == GlyphSpinnerStyle.barRise.activeFrames)
    var edited = GlyphSpinnerStyle.automatic
    edited.activeFrames = ["A", "B"]
    edited.interval = .milliseconds(170)
    let resolved = resolvedStyle(of: .init(edited), tier: .ascii)
    #expect(resolved.activeFrames == ["A", "B"])
    #expect(resolved.interval == .milliseconds(170))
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

  private static let ascii: [AnySpinnerStyle] = [.line, .ellipsis]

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
    let labels = (Self.standard + Self.decorative + Self.ascii).map(\.description)
    #expect(labels.count == 40)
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
    for builtin in Self.standard + Self.decorative + Self.ascii {
      let frames = resolvedStyle(of: builtin).activeFrames
      let widths = Set(frames.map { $0.reduce(0) { $0 + cellWidth(of: $1) } })
      #expect(widths.count == 1, "\(builtin) mixes frame widths \(widths.sorted())")
      #expect(!widths.contains(0), "\(builtin) has a zero-width frame")
    }
  }

  @Test("non-decorative presets keep one width and use Neutral or ASCII text glyphs")
  func standardPresetsUseStableGlyphs() {
    for builtin in Self.standard + Self.ascii {
      let style = resolvedStyle(of: builtin)
      let frames = style.activeFrames + [style.inactiveFrame, style.finishedFrame]
      let widths = Set(frames.map { $0.reduce(0) { $0 + cellWidth(of: $1) } })
      #expect(widths.count == 1, "\(builtin) changes width between stages")
      for scalar in frames.joined().unicodeScalars where scalar != " " {
        let neutral = EastAsianWidth.classify(scalar.value) == .neutral
        #expect(scalar.isASCII || neutral, "\(builtin) uses \(scalar)")
        #expect(!scalar.properties.isEmoji, "\(builtin) uses emoji-capable \(scalar)")
      }
    }
  }
}

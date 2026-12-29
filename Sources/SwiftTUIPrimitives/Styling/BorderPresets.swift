extension BorderSet {
  /// Two strokes per cell. The original dashed presets use this frequency.
  public static let dashedDouble = dashed
  public static let dashedDoubleHeavy = dashedHeavy
  public static let dashedTriple = BorderSet(
    top: "┄", bottom: "┄", left: "┆", right: "┆",
    topLeading: "┌", topTrailing: "┐", bottomLeading: "└", bottomTrailing: "┘")
  public static let dashedTripleHeavy = BorderSet(
    top: "┅", bottom: "┅", left: "┇", right: "┇",
    topLeading: "┏", topTrailing: "┓", bottomLeading: "┗", bottomTrailing: "┛")
  public static let dashedQuadruple = BorderSet(
    top: "┈", bottom: "┈", left: "┊", right: "┊",
    topLeading: "┌", topTrailing: "┐", bottomLeading: "└", bottomTrailing: "┘")
  public static let dashedQuadrupleHeavy = BorderSet(
    top: "┉", bottom: "┉", left: "┋", right: "┋",
    topLeading: "┏", topTrailing: "┓", bottomLeading: "┗", bottomTrailing: "┛")

  /// Thin lines on the inner edge of an outset border. Supply a panel fill.
  public static let hairline = BorderSet(
    top: "▁", bottom: "▔", left: "▕", right: "▏",
    topLeading: "🭿", topTrailing: "🭼", bottomLeading: "🭾", bottomTrailing: "🭽")

  /// Thin lines on the outer edge of an inset border. Supply a panel fill.
  public static let hairlineOuter = BorderSet(
    top: "▔", bottom: "▁", left: "▏", right: "▕",
    topLeading: "🭽", topTrailing: "🭾", bottomLeading: "🭼", bottomTrailing: "🭿")

  /// Half-height rows and full-width columns for a typical 1:2 terminal cell.
  public static let thick = BorderSet(
    top: "▀", bottom: "▄", left: "█", right: "█",
    topLeading: "█", topTrailing: "█", bottomLeading: "█", bottomTrailing: "█")

  /// Apply only to top and bottom in the card's background colour.
  public static let cardPadding = BorderSet(
    top: "▄", bottom: "▀", left: " ", right: " ",
    topLeading: " ", topTrailing: " ", bottomLeading: " ", bottomTrailing: " ")

  /// A half-cell selection rail. Apply to the leading side.
  public static let accentBar = rail("▌")
  /// A quarter-cell selection rail.
  public static let accentBarThin = rail("▎")
  /// A centred heavy rule for a selection rail.
  public static let accentBarHeavy = rail("┃")

  private static func rail(_ glyph: Character) -> Self {
    var value = Self.hidden
    value.left = glyph
    return value
  }

  /// A quarter-cell frame. Draw over an opaque background in an opaque ink
  /// to use complementary blocks along the top and trailing sides.
  public static let quarter = BorderSet(
    top: "▆", bottom: "▂", left: "▎", right: "▊",
    topLeading: "▛", topTrailing: "▜", bottomLeading: "▙", bottomTrailing: "▟",
    reversed: [.top, .right])

  /// A light frame with heavy square corners.
  public static let reinforced = BorderSet(
    top: "─", bottom: "─", left: "│", right: "│",
    topLeading: "┏", topTrailing: "┓", bottomLeading: "┗", bottomTrailing: "┛")

  /// Resolves built-in choices without changing the width of a border slot.
  /// An authored palette is left alone.
  public func forHost(_ tier: GlyphTier) -> Self {
    if tier == .ascii {
      switch self {
      case .accentBar, .accentBarThin, .accentBarHeavy: return .rail(">")
      case .cardPadding: return .hidden
      case .hairline, .hairlineOuter, .quarter, .thick, .reinforced, .single, .rounded,
        .heavy, .double, .doubleSingle, .singleDouble, .block, .innerHalfBlock,
        .outerHalfBlock:
        return .ascii
      default: return hasDashGlyphs ? .ascii : self
      }
    }
    if tier < .legacy, self == .hairline || self == .hairlineOuter {
      var value = self
      value.topLeading = " "
      value.topTrailing = " "
      value.bottomLeading = " "
      value.bottomTrailing = " "
      return value
    }
    return self
  }
}

extension StrokeStyle {
  package func forHost(_ tier: GlyphTier) -> Self {
    var value = self
    value.borderSet = borderSet.forHost(tier)
    return value
  }
}

extension TileStyle.Pattern {
  public static let hatchForward = Self(glyph: "╱")
  public static let hatchBackward = Self(glyph: "╲")
  public static let crosshatch = Self(glyph: "╳")
  public static let diamond = Self(rows: ["╱╲", "╲╱"])
  public static let horizontalLines = Self(glyph: "─")
  public static let verticalLines = Self(glyph: "│")
  public static let grid = Self(glyph: "┼")

  package func forHost(_ tier: GlyphTier) -> Self {
    guard tier == .ascii else { return self }
    switch self {
    case .hatchForward: return Self(glyph: "/")
    case .hatchBackward: return Self(glyph: "\\")
    case .crosshatch: return Self(glyph: "x")
    case .diamond: return Self(rows: ["/\\", "\\/"])
    case .horizontalLines: return Self(glyph: "-")
    case .verticalLines: return Self(glyph: "|")
    case .grid: return Self(glyph: "+")
    default: return self
    }
  }
}

extension ResolvedOutlineStyle {
  public static let heavy = Self(
    continuingIndenter: "┃ ", emptyIndenter: "  ", branchConnector: "┣━ ", leafConnector: "┗━ ")
  public static let dashed = Self(
    continuingIndenter: "┆ ", emptyIndenter: "  ", branchConnector: "├╌ ", leafConnector: "╰╌ ")
  public static let ascii = Self(
    continuingIndenter: "| ", emptyIndenter: "  ", branchConnector: "|- ", leafConnector: "'- ")
}

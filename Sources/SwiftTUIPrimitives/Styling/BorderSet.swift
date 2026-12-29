/// A glyph palette for drawing rectangular borders around content.
///
/// Each edge and corner supplies one character. Use a stroke's dash pattern
/// for alternating ink and gaps. The renderer derives junctions where strokes meet.
/// Tables use their own ``TableBorderGlyphs`` for grid intersections.
///
/// Use ``StrokeStyle`` to select a border set, corner joins and dash pattern.
/// The framework's default (``StrokeStyle/init(borderSet:lineJoin:dash:dashPhase:)``
/// with no arguments) selects ``single``, a line with square corners, as in
/// SwiftUI. Callers who want rounded corners pass ``rounded``, and callers who
/// want half-block chrome pass ``outerHalfBlock``. There is *no* implicit
/// transformation between `BorderSet`s: what you ask for is what you get drawn.
public struct BorderSet: Equatable, Sendable {
  /// Individual edge and corner slots. A side does not include its corners.
  public struct Slots: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let top = Self(rawValue: 1)
    public static let bottom = Self(rawValue: 2)
    public static let left = Self(rawValue: 4)
    public static let right = Self(rawValue: 8)
    public static let topLeading = Self(rawValue: 16)
    public static let topTrailing = Self(rawValue: 32)
    public static let bottomLeading = Self(rawValue: 64)
    public static let bottomTrailing = Self(rawValue: 128)
  }

  /// Exchange ink and existing background where both colours are opaque.
  /// Otherwise the renderer leaves the slot's glyph and paint unchanged.
  public var reversed: Slots

  public var top: Character
  public var bottom: Character
  public var left: Character
  public var right: Character

  public var topLeading: Character
  public var topTrailing: Character
  public var bottomLeading: Character
  public var bottomTrailing: Character

  public init(
    top: Character, bottom: Character, left: Character, right: Character,
    topLeading: Character, topTrailing: Character,
    bottomLeading: Character, bottomTrailing: Character, reversed: Slots = []
  ) {
    self.reversed = reversed
    self.top = top
    self.bottom = bottom
    self.left = left
    self.right = right
    self.topLeading = topLeading
    self.topTrailing = topTrailing
    self.bottomLeading = bottomLeading
    self.bottomTrailing = bottomTrailing
  }
}

extension BorderSet {
  public var topDisplayWidth: Int { cellWidth(of: top) }
  public var bottomDisplayWidth: Int { cellWidth(of: bottom) }
  public var leftDisplayWidth: Int { cellWidth(of: left) }
  public var rightDisplayWidth: Int { cellWidth(of: right) }
}

extension BorderSet {
  public static let single = BorderSet(
    top: "─", bottom: "─", left: "│", right: "│",
    topLeading: "┌", topTrailing: "┐",
    bottomLeading: "└", bottomTrailing: "┘")

  public static let rounded = BorderSet(
    top: "─", bottom: "─", left: "│", right: "│",
    topLeading: "╭", topTrailing: "╮",
    bottomLeading: "╰", bottomTrailing: "╯")

  public static let double = BorderSet(
    top: "═", bottom: "═", left: "║", right: "║",
    topLeading: "╔", topTrailing: "╗",
    bottomLeading: "╚", bottomTrailing: "╝")

  public static let heavy = BorderSet(
    top: "━", bottom: "━", left: "┃", right: "┃",
    topLeading: "┏", topTrailing: "┓",
    bottomLeading: "┗", bottomTrailing: "┛")

  public static let block = BorderSet(
    top: "█", bottom: "█", left: "█", right: "█",
    topLeading: "█", topTrailing: "█",
    bottomLeading: "█", bottomTrailing: "█")

  /// Half-block glyphs along the outer edges of the border cells.
  public static let outerHalfBlock = BorderSet(
    top: "▀", bottom: "▄", left: "▌", right: "▐",
    topLeading: "▛", topTrailing: "▜",
    bottomLeading: "▙", bottomTrailing: "▟")

  /// Half-block glyphs along the inner edges of the border cells.
  public static let innerHalfBlock = BorderSet(
    top: "▄", bottom: "▀", left: "▐", right: "▌",
    topLeading: "▗", topTrailing: "▖",
    bottomLeading: "▝", bottomTrailing: "▘")

  public static let singleDouble = BorderSet(
    top: "─", bottom: "─", left: "║", right: "║",
    topLeading: "╓", topTrailing: "╖",
    bottomLeading: "╙", bottomTrailing: "╜")

  public static let doubleSingle = BorderSet(
    top: "═", bottom: "═", left: "│", right: "│",
    topLeading: "╒", topTrailing: "╕",
    bottomLeading: "╘", bottomTrailing: "╛")

  public static let ascii = BorderSet(
    top: "-", bottom: "-", left: "|", right: "|",
    topLeading: "+", topTrailing: "+",
    bottomLeading: "+", bottomTrailing: "+")

  /// A border that contributes layout space (one cell per side) but draws
  /// invisible space glyphs. Use when you want consistent sizing while
  /// toggling border visibility.
  public static let hidden = BorderSet(
    top: " ", bottom: " ", left: " ", right: " ",
    topLeading: " ", topTrailing: " ",
    bottomLeading: " ", bottomTrailing: " ")

  /// A border with zero frame contribution and no glyphs. The "no border"
  /// value, **not** to be confused with `Optional<BorderSet>.none`.
  /// Each slot holds a zero-width space, so each edge measures zero cells.
  public static let none = BorderSet(
    top: "\u{200B}", bottom: "\u{200B}", left: "\u{200B}", right: "\u{200B}",
    topLeading: "\u{200B}", topTrailing: "\u{200B}",
    bottomLeading: "\u{200B}", bottomTrailing: "\u{200B}")

  /// Light dashed edges with solid square corners.
  public static let dashed = BorderSet(
    top: "╌", bottom: "╌", left: "╎", right: "╎",
    topLeading: "┌", topTrailing: "┐",
    bottomLeading: "└", bottomTrailing: "┘")

  /// Heavy dashed edges with solid square corners.
  public static let dashedHeavy = BorderSet(
    top: "╍", bottom: "╍", left: "╏", right: "╏",
    topLeading: "┏", topTrailing: "┓",
    bottomLeading: "┗", bottomTrailing: "┛")

  public static let markdown = BorderSet(
    top: "-", bottom: "-", left: "|", right: "|",
    topLeading: "|", topTrailing: "|",
    bottomLeading: "|", bottomTrailing: "|")
}

/// The occupied cells in a bar, starting at its anchored end.
///
/// The anchor determines the axis. Leading and trailing grow horizontally,
/// bottom and top vertically. The last cell can be partially filled. For
/// example, `String(SubcellFill(length: 2.375).map(\.glyph))` gives `██▍`.
/// This is a public collection so chart libraries and custom controls can
/// use the same rounding as the built-in controls. It allocates no cell buffer.
public struct SubcellFill: RandomAccessCollection, Equatable, Sendable {
  /// One terminal cell, including the instruction to exchange its colors.
  public struct Cell: Equatable, Sendable {
    /// The character to draw.
    public let glyph: Character
    /// Swap the opaque fill and track colors when drawing this glyph.
    public let reverse: Bool
    /// The occupied part of this cell, from one through eight.
    public let eighths: Int
  }

  private static let horizontal = Array(" ▏▎▍▌▋▊▉█")
  private static let vertical = Array(" ▁▂▃▄▅▆▇█")
  private let anchor: Edge
  private let ascii: Bool
  private let remainder: Int

  public var startIndex: Int { 0 }
  public let endIndex: Int

  /// Rounds `length` in cells to the nearest eighth, breaking ties upward.
  ///
  /// A positive extent below 1/16 cell is empty. Negative and non-finite
  /// lengths are empty. For a fraction of a track, pass `fraction * width`.
  /// ASCII always rounds to whole cells. Top and trailing partial blocks
  /// use a complementary glyph in reverse video. Pass `opaqueTrack: false`
  /// to round those two anchors to whole cells on a transparent track.
  public init(
    length: Double, anchor: Edge = .leading, tier: GlyphTier = .standard, opaqueTrack: Bool = true
  ) {
    self.anchor = anchor
    ascii = tier == .ascii
    let cells = length.isFinite && length > 0 ? length : 0
    let whole = ascii || (!opaqueTrack && (anchor == .trailing || anchor == .top))
    let rounded = whole ? cells.rounded() : (cells * 8).rounded() / 8
    if rounded >= Double(Int.max) {
      endIndex = Int.max
      remainder = 0
    } else {
      let count = Int(rounded)
      remainder = Int((rounded - Double(count)) * 8)
      endIndex = count + (remainder == 0 ? 0 : 1)
    }
  }

  public subscript(position: Int) -> Cell {
    guard remainder != 0, position == endIndex - 1 else {
      return Cell(glyph: ascii ? "#" : "█", reverse: false, eighths: 8)
    }
    let reversed = anchor == .top || anchor == .trailing
    let ladder = anchor == .leading || anchor == .trailing ? Self.horizontal : Self.vertical
    return Cell(
      glyph: ladder[reversed ? 8 - remainder : remainder],
      reverse: reversed, eighths: remainder)
  }
}

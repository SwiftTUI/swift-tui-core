/// Resolved container chrome of a grouped collection style.
///
/// It is the geometry half of a list's container: the shape to draw, how far it
/// is inset, whether the fill covers the whole shape or only its interior, and
/// how the outline is stroked. It carries no paint. The list style can set the
/// fill through ``ResolvedListStyle/containerBackgroundStyle``.
public struct ResolvedCollectionContainerChrome: Equatable, Sendable {
  /// The shape the chrome is drawn as, such as a rectangle or a rounded
  /// rectangle of a given corner radius.
  public var geometry: ShapeGeometry

  /// Cells the shape is inset from the bounds it is given, on every edge.
  /// Clamped to zero or more by the initializer. Defaults to `0`.
  public var insetAmount: Int

  /// Whether the fill covers the whole shape or only the area inside a stroke of
  /// the given width. Defaults to `full`.
  public var fillMode: ShapeFillMode

  /// The stroke geometry of the outline: its line width, glyph border set, and
  /// inset or outset placement.
  ///
  /// This is geometry, not paint, despite the `…Style` name, which predates the
  /// convention of naming paint fields `…Style` and stroke geometry `…Stroke`.
  /// The outline's color comes from the authored chrome or the theme.
  public var strokeStyle: StrokeStyle

  /// Whether the outline is drawn inside the shape's own bounds, the way
  /// `Shape.strokeBorder` does, rather than centered on its edge. Defaults to
  /// `true`.
  public var strokeBorder: Bool

  /// Creates resolved container chrome.
  ///
  /// - Parameters:
  ///   - geometry: The shape to draw.
  ///   - insetAmount: Cells to inset the shape on every edge. A negative value
  ///     is clamped to `0`.
  ///   - fillMode: Whether the fill covers the whole shape or its interior only.
  ///   - strokeStyle: The outline's stroke geometry.
  ///   - strokeBorder: Whether the outline stays inside the shape's bounds.
  public init(
    geometry: ShapeGeometry,
    insetAmount: Int = 0,
    fillMode: ShapeFillMode = .full,
    strokeStyle: StrokeStyle,
    strokeBorder: Bool = true
  ) {
    self.geometry = geometry
    self.insetAmount = max(0, insetAmount)
    self.fillMode = fillMode
    self.strokeStyle = strokeStyle
    self.strokeBorder = strokeBorder
  }

  /// A rounded rectangle of corner radius one, filled inside a one-cell stroke
  /// and outlined with the rounded border set. It is the chrome
  /// `ResolvedListStyle.insetGrouped` paints around each section.
  public static var insetGrouped: Self {
    .init(
      geometry: .roundedRectangle(cornerRadius: 1),
      fillMode: .interior(strokeWidth: 1),
      strokeStyle: .init(borderSet: .rounded)
    )
  }
}

/// Controls where list container chrome is painted.
///
/// It has an effect only while `ResolvedListStyle.container` is non-`nil`.
public enum ListChromeScope: Equatable, Sendable {
  /// One run of chrome is painted around the list as a whole.
  case wholeList
  /// A separate run of chrome is painted around each section.
  case eachSection
}

/// Stroke palettes for a table. The rasterizer joins the strokes wherever
/// they meet, including junctions between different line weights.
///
/// Use ``BorderSet/none`` to omit an outline or rule. Columns always have
/// a one-cell gap, which remains empty when the column stroke is omitted.
public struct TableBorderGlyphs: Equatable, Sendable {
  /// The outer rectangle, or `.none` to release its rows and columns.
  public var outline: BorderSet
  /// The vertical stroke between each pair of columns.
  public var columns: BorderSet
  /// The rule immediately below a visible header.
  public var headerRule: BorderSet
  /// The rule between data rows, subject to row separator visibility.
  public var rowRule: BorderSet
  /// An optional stroke for the top edge and verticals above the header rule.
  public var headerFrame: BorderSet?

  /// Creates a table from independently composable stroke palettes.
  public init(
    outline: BorderSet = .single, columns: BorderSet = .single,
    headerRule: BorderSet = .single, rowRule: BorderSet = .none,
    headerFrame: BorderSet? = nil
  ) {
    self.outline = outline
    self.columns = columns
    self.headerRule = headerRule
    self.rowRule = rowRule
    self.headerFrame = headerFrame
  }

  /// A square grid.
  public static let plain = Self(rowRule: .single)
  /// A rounded box and a single rule below the header.
  public static let insetGrouped = Self(outline: .rounded)
  /// A rounded box with rules between every pair of rows.
  public static let grid = Self(outline: .rounded, rowRule: .single)
  /// A heavy header frame over a light body.
  public static let heavyHeader = Self(headerRule: .heavy, headerFrame: .heavy)
  /// A double header rule and single verticals.
  public static let doubleHeader = Self(headerRule: .double)
  /// A heavy outer frame with light internal dividers.
  public static let heavyOutline = Self(outline: .heavy)
  /// A single rule under the header, without a box.
  public static let headerRule = Self(outline: .none, columns: .none)
  /// A table separated only by gaps.
  public static let minimal = Self(outline: .none, columns: .none, headerRule: .none)
  /// A grid using Markdown's pipe junctions.
  public static let markdown = Self(
    outline: .markdown, columns: .markdown, headerRule: .markdown, rowRule: .markdown)

  /// Returns the same layout with ASCII strokes.
  public var ascii: Self {
    Self(
      outline: outline == .none ? .none : .ascii,
      columns: columns == .none ? .none : .ascii,
      headerRule: headerRule == .none ? .none : .ascii,
      rowRule: rowRule == .none ? .none : .ascii)
  }

  package var outlineWidth: Int { outline == .none ? 0 : 1 }
  package var rowSpan: Int { rowRule == .none ? 1 : 2 }
  package func chromeLineCounts(showsHeaders: Bool) -> (top: Int, bottom: Int) {
    (outlineWidth + (showsHeaders ? (headerRule == .none ? 1 : 2) : 0), outlineWidth)
  }
}

/// Resolved outline connector and indentation strings.
///
/// An outline row's prefix is one indenter per ancestor level, then one
/// connector for the row itself. This is the value an `OutlineStyle` resolves.
/// The strings may be empty or span multiple terminal cells, but must contain
/// only printable single-line text. Invalid text reports `style.invalidResolution`
/// and uses the automatic style for that resolve. Matching the widths
/// within each pair of indenters and connectors keeps levels aligned; the
/// indenter pair need not match the connector pair. Widths are author choices.
/// The style resolves once for each outline level; an invalid style reports once
/// for each level that resolves it.
public struct ResolvedOutlineStyle:
  Equatable,
  Sendable,
  CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// Identifies the variant in snapshots and diagnostics.
  ///
  /// Defaults to the empty string, in which case `description` reports the type
  /// name instead. The built-in variants label themselves
  /// `"ResolvedOutlineStyle.rounded"` and `"ResolvedOutlineStyle.plain"`,
  /// but `AnyOutlineStyle` overwrites this field with the style's own label, so
  /// a variant label survives only when a style's `resolveStyle(for:)` is
  /// called directly.
  public var snapshotLabel: String

  /// The indenter drawn for an ancestor level that still has rows below it, so
  /// the vertical guide continues past this row.
  public var continuingIndenter: String

  /// The indenter drawn for an ancestor level whose rows are exhausted, so
  /// nothing is drawn under that level.
  public var emptyIndenter: String

  /// The connector drawn for a row that has siblings after it within its level.
  public var branchConnector: String

  /// The connector drawn for the last row of a level.
  public var leafConnector: String

  /// Creates a resolved outline style.
  ///
  /// Only `snapshotLabel` has a default: the four strings are all required,
  /// because a partial set would mix connector families within one outline.
  public init(
    snapshotLabel: String = "",
    continuingIndenter: String,
    emptyIndenter: String,
    branchConnector: String,
    leafConnector: String
  ) {
    self.snapshotLabel = snapshotLabel
    self.continuingIndenter = continuingIndenter
    self.emptyIndenter = emptyIndenter
    self.branchConnector = branchConnector
    self.leafConnector = leafConnector
  }

  /// The `snapshotLabel`, or `"ResolvedOutlineStyle"` when that is empty.
  public var description: String {
    snapshotLabel.isEmpty ? "ResolvedOutlineStyle" : snapshotLabel
  }

  /// The same text as `description`.
  public var debugDescription: String {
    description
  }

  /// Box-drawing connectors with a curved last-child corner: `"│ "` and `"  "`
  /// indenters, `"├─ "` for a row with siblings after it, and `"╰─ "` for the
  /// last row of a level. Labeled `"ResolvedOutlineStyle.rounded"`.
  public static var rounded: Self {
    .init(
      snapshotLabel: "ResolvedOutlineStyle.rounded",
      continuingIndenter: "│ ",
      emptyIndenter: "  ",
      branchConnector: "├─ ",
      leafConnector: "╰─ "
    )
  }

  /// The same set as `rounded` with a square last-child corner, `"└─ "` in place
  /// of `"╰─ "`. Labeled `"ResolvedOutlineStyle.plain"`.
  public static var plain: Self {
    .init(
      snapshotLabel: "ResolvedOutlineStyle.plain",
      continuingIndenter: "│ ",
      emptyIndenter: "  ",
      branchConnector: "├─ ",
      leafConnector: "└─ "
    )
  }
}

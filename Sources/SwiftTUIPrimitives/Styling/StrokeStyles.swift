/// The stroke configuration for outlines and rules.
///
/// `StrokeStyle` pairs:
/// - a ``BorderSet`` (the glyph palette. See ``BorderSet`` for details.)
/// - a ``LineJoin`` (square corners, or rounded ones where the palette has
///   them)
/// - a ``dash`` pattern and a ``dashPhase``, measured along the outline in
///   cell widths. Changing the phase moves the pattern.
///
/// A stroke is one cell wide. SwiftUI's `lineWidth: 1` is a hairline, and the
/// thinnest ink a cell can hold is a line glyph, so there is no width to set.
/// For a thick border, fill a shape and fill a smaller one inside it with
/// `inset(by:)`.
///
/// A border, a rectangle stroke and a `Divider` draw through one renderer, so
/// the same style draws the same cells on all three.
///
/// The default (``init(borderSet:lineJoin:dash:dashPhase:)`` with no arguments)
/// is a solid ``BorderSet/single`` line with square corners, which is what
/// SwiftUI's default stroke looks like. For rounded corners use ``rounded``, or
/// stroke a `RoundedRectangle`. The built-in controls ask for rounded corners
/// themselves, so they do not depend on this default.
///
/// A stroke does not change layout allocation. A view's `border` takes a
/// ``BorderPlacement``, and `.outset` there reserves cells around the content.
public struct StrokeStyle: Equatable, Sendable {
  public var borderSet: BorderSet

  /// Gaps are attached only by draw extraction after label and thumb placement.
  package var borderRuns: [BorderRun] = []

  /// How the stroke turns a corner.
  ///
  /// ``LineJoin/round`` draws the arc glyphs (`╭╮╰╯`) where the glyph palette
  /// has them, which in Unicode is the light weight only. A shape whose
  /// geometry is rounded, such as `RoundedRectangle`, draws them with either
  /// join.
  public var lineJoin: LineJoin

  /// The lengths of the painted and unpainted segments of a dashed stroke.
  ///
  /// One unit is the width of a cell. A cell is about twice as tall as it is
  /// wide, so a vertical cell is about two units long and a dash is the same
  /// physical length on every edge. An empty array uses the palette as drawn.
  /// An odd count repeats to make an even one. An explicit pattern replaces
  /// the dashed glyphs of ``dashed`` or ``dashedHeavy`` with geometric dashes.
  ///
  /// A line glyph palette draws a dash end that falls inside a cell as a
  /// half-line (`╴╶╵╷`). The cells of an unpainted segment are left as they
  /// were, so content under a gap stays visible.
  public var dash: [Double]

  /// How far into the dash pattern the stroke starts, in the same units as
  /// ``dash``.
  ///
  /// On a rectangular border or stroke, the pattern runs from each corner
  /// toward the middle of its side. Changing the phase moves the dashes
  /// symmetrically and keeps the corners solid. For animation, supply a
  /// ``dash`` array. The glyphs in a dashed palette have fixed spacing.
  public var dashPhase: Double

  /// The part of the outline the stroke keeps. `Shape.trim(from:to:)` sets it.
  ///
  /// SwiftUI trims the shape, not the stroke style, and so does the public API
  /// here. The interval travels on the style because a trim is the same kind of
  /// thing as a dash: a test on position along the outline.
  package var trim: StrokeTrim?

  public enum LineJoin: Equatable, Sendable {
    /// Square corners (`┌┐└┘`).
    case miter
    /// Rounded corners (`╭╮╰╯`) where the glyph palette has them.
    case round
  }

  public init(
    borderSet: BorderSet = .single,
    lineJoin: LineJoin = .miter,
    dash: [Double] = [],
    dashPhase: Double = 0
  ) {
    self.borderSet = borderSet
    self.lineJoin = lineJoin
    self.dash = dash
    self.dashPhase = dashPhase
  }
}

/// Whether a view's `border` reserves cells for itself.
public enum BorderPlacement: Equatable, Sendable {
  /// The border reserves a cell on each side it draws, around the content.
  case outset
  /// The border draws into the outermost cells of the content's frame, and
  /// does not change layout.
  case inset
}

extension StrokeStyle {
  /// This style, keeping only part of the outline. `nil` keeps all of it.
  package func trimmed(to trim: StrokeTrim?) -> StrokeStyle {
    var copy = self
    copy.trim = trim
    return copy
  }

  /// Curves and custom paths use sampled dots, so a dashed palette still
  /// needs a geometric pattern there.
  package var effectiveDash: [Double] {
    dash.isEmpty && borderSet.hasDashGlyphs ? [1, 1] : dash
  }
}

extension BorderSet {
  package var hasDashGlyphs: Bool {
    self == .dashed || self == .dashedHeavy || self == .dashedTriple
      || self == .dashedTripleHeavy || self == .dashedQuadruple || self == .dashedQuadrupleHeavy
  }
}

extension StrokeStyle {
  /// A single line with rounded corners (`╭╮╰╯`).
  public static let rounded = StrokeStyle(borderSet: .rounded)
  public static let heavy = StrokeStyle(borderSet: .heavy)
  public static let single = StrokeStyle(borderSet: .single)
  public static let double = StrokeStyle(borderSet: .double)
  public static let singleDouble = StrokeStyle(borderSet: .singleDouble)
  public static let doubleSingle = StrokeStyle(borderSet: .doubleSingle)
  public static let ascii = StrokeStyle(borderSet: .ascii)
  public static let block = StrokeStyle(borderSet: .block)
  public static let innerHalfBlock = StrokeStyle(borderSet: .innerHalfBlock)
  public static let outerHalfBlock = StrokeStyle(borderSet: .outerHalfBlock)
  public static let hidden = StrokeStyle(borderSet: .hidden)
  /// Reserves no cells and draws nothing. The "no border" value, **not** to be
  /// confused with `Optional<StrokeStyle>.none`.
  public static let none = StrokeStyle(borderSet: .none)
  public static let markdown = StrokeStyle(borderSet: .markdown)
  /// Light dashed glyphs (`╌`, `╎`) with solid corners.
  public static let dashed = StrokeStyle(borderSet: .dashed)
  /// Heavy dashed glyphs (`╍`, `╏`) with solid corners.
  public static let dashedHeavy = StrokeStyle(borderSet: .dashedHeavy)
}

/// The part of a stroke's outline that is drawn, as fractions of its length.
package struct StrokeTrim: Equatable, Sendable {
  package var from: Double
  package var to: Double

  /// Fractions (including infinities) clamp to `0...1`; NaN makes an empty
  /// interval. Fill and stroke use this same normalization.
  package init(from: Double, to: Double) {
    guard !from.isNaN, !to.isNaN else {
      self.from = 0
      self.to = 0
      return
    }
    self.from = min(1, max(0, from))
    self.to = min(1, max(0, to))
  }

  package var isEmpty: Bool {
    !(from < to)
  }

  /// The whole outline, which a stroke draws as though it had no trim.
  package static let whole = StrokeTrim(from: 0, to: 1)

  /// Whether the interval keeps the whole outline.
  package var isWhole: Bool {
    from <= 0 && to >= 1
  }
}

package enum BorderSide: Sendable {
  case top
  case right
  case bottom
  case left
}

/// The ends of the gap a border leaves for a label.
public enum BorderLabelNotch: Equatable, Sendable {
  /// A space on either side of the label.
  case plain
  /// Vertical tees facing the stroke, as in `┤ Logs ├`.
  case tees
  /// Corners turned toward the interior of the frame, as in `┐ Logs ┌`.
  case inverseCorners
}

/// A label's layout input, attached to the authored child.
package struct BorderLabelPlacement: Equatable, Sendable {
  package var alignment: Alignment
  package var style: BorderLabelNotch

  package init(alignment: Alignment, style: BorderLabelNotch) {
    self.alignment = alignment
    self.style = style
  }

  package var padding: Int { style == .plain ? 1 : 2 }
}

extension LayoutMetadata {
  package var borderLabelPlacement: BorderLabelPlacement? {
    layoutValue(for: ObjectIdentifier(BorderLabelPlacement.self))
  }
}

/// Cells withheld from an edge in border-local coordinates. The gap does
/// not change the track's length or move a dash or gradient origin.
package struct BorderRun: Equatable, Sendable {
  package var edge: Edge
  package var range: Range<Int>
  package var style: BorderLabelNotch

  package init(edge: Edge, range: Range<Int>, style: BorderLabelNotch = .plain) {
    self.edge = edge
    self.range = range
    self.style = style
  }
}

/// Cell-aligned line segments that join at crossings and endpoints.
///
/// Pass this value directly to a `Canvas` for clipping and inherited color,
/// or read individual cells to mix rails with text. An endpoint draws a
/// half-line, so a branch stops at the center of its trunk. The last segment
/// through a cell chooses the color and wins on any arm both segments draw.
/// Unicode has no double half-line, so its endpoint uses a light stub.
///
/// A tree with two branches:
///
/// ```swift
/// var tree = LineCanvas()
/// tree.line(from: .zero, to: .init(x: 0, y: 3))
/// for y in [1, 3] {
///   tree.line(from: .init(x: 0, y: y), to: .init(x: 3, y: y))
/// }
/// // ╷
/// // ├──╴
/// // │
/// // └──╴
/// let drawing = Canvas(tree).frame(width: 4, height: 4)
/// ```
///
/// A commit graph with a branch and a merge:
///
/// ```swift
/// var graph = LineCanvas()
/// graph.line(from: .zero, to: .init(x: 0, y: 4), color: .blue)
/// for y in [1, 3] {
///   graph.line(from: .init(x: 0, y: y), to: .init(x: 2, y: y), color: .green)
/// }
/// graph.line(from: .init(x: 2, y: 1), to: .init(x: 2, y: 3), color: .green)
/// // ╷
/// // ├─┐
/// // │ │
/// // ├─┘
/// // ╵
/// let fork = graph.cell(at: .init(x: 0, y: 1))
/// ```
public struct LineCanvas: CanvasDrawing {
  /// The stroke of a segment.
  public enum Weight: Sendable {
    case light, heavy, double
  }

  /// The final glyph and the optional foreground color at one occupied location.
  public struct Cell: Equatable, Sendable {
    public let glyph: Character
    public let color: Color?
  }

  private struct Ink {
    var arms = LineArms.none
    var weight = LineWeight.light
    var color: Color?

    func cell(tier: GlyphTier) -> Cell {
      let alphabet: LineAlphabet =
        tier == .ascii ? .plain(horizontal: "-", vertical: "|", junction: "+") : .boxDrawing
      let glyph =
        alphabet.glyph(for: arms, roundedCorner: false, fallbackWeight: weight)
        ?? arms.reweighted(to: .light).glyph() ?? " "
      return Cell(glyph: glyph, color: color)
    }
  }

  private struct Segment: Equatable, Sendable {
    var horizontal: Bool
    var fixed: Int
    var range: ClosedRange<Int>
    var weight: LineWeight
    var color: Color?

    func add(to ink: inout Ink, at coordinate: Int) {
      if coordinate > range.lowerBound { ink.arms[horizontal ? .west : .north] = weight }
      if coordinate < range.upperBound { ink.arms[horizontal ? .east : .south] = weight }
      ink.color = color
      ink.weight = weight
    }
  }

  private var segments: [Segment] = []
  /// Palette for readback. Drawing also respects a more restrictive host tier.
  public var tier: GlyphTier

  public init(tier: GlyphTier = .standard) {
    self.tier = tier
  }

  /// Adds a horizontal or vertical segment, including both endpoints.
  /// Diagonals and zero-length segments add no arms and are ignored.
  public mutating func line(
    from start: CellPoint, to end: CellPoint, weight: Weight = .light, color: Color? = nil
  ) {
    let horizontal = start.y == end.y
    guard start != end, horizontal || start.x == end.x else { return }
    let a = horizontal ? start.x : start.y
    let b = horizontal ? end.x : end.y
    let lineWeight: LineWeight =
      switch weight {
      case .light: .light
      case .heavy: .heavy
      case .double: .double
      }
    segments.append(
      Segment(
        horizontal: horizontal, fixed: horizontal ? start.y : start.x,
        range: min(a, b)...max(a, b), weight: lineWeight, color: color))
  }

  /// Resolves only this location, without allocating a bounding rectangle.
  public func cell(at point: CellPoint) -> Cell? {
    var ink = Ink()
    for segment in segments {
      let coordinate = segment.horizontal ? point.x : point.y
      guard segment.fixed == (segment.horizontal ? point.y : point.x),
        segment.range.contains(coordinate)
      else { continue }
      segment.add(to: &ink, at: coordinate)
    }
    return ink.arms == .none ? nil : ink.cell(tier: tier)
  }

  /// Clips each segment before walking cells, preserving arms that cross the clip.
  public func draw(into context: inout CanvasContext) {
    guard context.size.width > 0, context.size.height > 0 else { return }
    var ink: [CellPoint: Ink] = [:]
    for segment in segments {
      let horizontal = segment.horizontal
      let extent = horizontal ? context.size.width : context.size.height
      let cross = horizontal ? context.size.height : context.size.width
      let lower = max(0, segment.range.lowerBound)
      let upper = min(extent - 1, segment.range.upperBound)
      guard (0..<cross).contains(segment.fixed), lower <= upper else { continue }
      for i in lower...upper {
        let point =
          horizontal
          ? CellPoint(x: i, y: segment.fixed) : CellPoint(x: segment.fixed, y: i)
        segment.add(to: &ink[point, default: Ink()], at: i)
      }
    }
    for (point, entry) in ink {
      let cell = entry.cell(tier: min(tier, context.glyphTier))
      context.setCell(at: point, character: cell.glyph, foreground: cell.color)
    }
  }
}

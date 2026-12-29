import SwiftTUICore

/// A hard-edged shadow on the terminal cell grid.
public enum CellShadow: Equatable, Sendable {
  public enum Shade: Equatable, Sendable { case light, medium, dark }

  /// Tint the original cells, two columns right and one row down.
  case dimmed
  /// Draw a half-cell lip on the right and below.
  case halfBlock
  /// Draw a tiled shadow one cell right and one row down.
  case shade(Shade)
}

extension View {
  /// Paints only outside this view, without contributing to layout or input.
  /// Like other backgrounds, the shadow respects the enclosing clip.
  public func shadow(_ style: CellShadow?) -> some View {
    // Keep the base on one structural path as the shadow changes. A
    // conditional around the base also rekeys a sheet's state reader.
    background(alignment: .topLeading) {
      if let style {
        EnvironmentReader(\.terminalSize) { terminal in
          GeometryReader { proxy in
            let origin = proxy.bounds.origin
            let availableWidth = max(0, terminal.width - max(0, origin.x))
            let availableHeight = max(0, terminal.height - max(0, origin.y))
            ShadowBands(style: style, width: proxy.size.width, height: proxy.size.height)
              .frame(width: availableWidth, height: availableHeight, alignment: .topLeading)
              .clipped()
          }
        }
        .allowsHitTesting(false)
        .accessibilityHidden()
      }
    }
  }
}

private struct ShadowBands: View {
  let style: CellShadow
  let width: Int
  let height: Int
  @Environment(\.glyphTier) private var tier
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    if width > 0 && height > 0 {
      switch style {
      case .dimmed where !reduceTransparency:
        bands(Color.black.opacity(0.4), columns: 2)
      case .dimmed, .shade:
        bands(TileStyle(.init(glyph: shade), foreground: Color.black), columns: 1)
      case .halfBlock:
        if tier != .ascii {
          ZStack(alignment: .topLeading) {
            tile("▖", x: width, y: 0)
            if height > 1 {
              tile("▌", x: width, y: 1, rows: height - 1)
            }
            tile("▝", x: 0, y: height)
            if width > 1 {
              tile("▀", x: 1, y: height, columns: width - 1)
            }
            tile("▘", x: width, y: height)
          }
        }
      }
    }
  }

  private var shade: Character {
    if tier == .ascii { return "." }
    switch style {
    case .shade(.dark): return "▓"
    case .shade(.medium): return "▒"
    default: return "░"
    }
  }

  private func bands(_ paint: some ShapeStyle, columns: Int) -> some View {
    ZStack(alignment: .topLeading) {
      if height > 1 {
        Rectangle().fill(paint)
          .frame(width: min(width, columns), height: height - 1)
          .offset(x: max(width, columns), y: 1)
      }
      Rectangle().fill(paint)
        .frame(width: width, height: 1)
        .offset(x: columns, y: height)
    }
  }

  private func tile(_ glyph: Character, x: Int, y: Int, columns: Int = 1, rows: Int = 1)
    -> some View
  {
    Rectangle().fill(TileStyle(.init(glyph: glyph), foreground: Color.black))
      .frame(width: columns, height: rows)
      .offset(x: x, y: y)
  }
}

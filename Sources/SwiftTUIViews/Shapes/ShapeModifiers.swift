@_spi(Testing) public import SwiftTUICore

// MARK: - Fill

extension Shape {
  /// Fills the shape with an explicit shape style.
  ///
  /// Curved shapes and custom paths use full blocks and quadrant glyphs.
  /// Choose Braille with ``EnvironmentValues/shapeFillGlyphs``. A tile style
  /// draws its own characters inside the same silhouette.
  public func fill<S: ShapeStyle>(_ style: S) -> some View {
    ShapeRenderView(
      kindName: resolvedShapeKind,
      geometry: fillGeometry,
      insetAmount: insetAmount,
      operation: .fill(style: AnyShapeStyle(style), mode: .full),
      animatableShape: animatableShapeProvider(fills: true)
    )
  }

  /// Fills the shape with the inherited foreground style.
  ///
  /// Mirrors SwiftUI's `fill(style:)`: with no explicit `ShapeStyle` the
  /// shape resolves through the active `foregroundStyle` (and ultimately the
  /// semantic `SemanticStyleRole.foreground` role).
  public func fill() -> some View {
    ShapeRenderView(
      kindName: resolvedShapeKind,
      geometry: fillGeometry,
      insetAmount: insetAmount,
      operation: .fill(style: nil, mode: .full),
      animatableShape: animatableShapeProvider(fills: true)
    )
  }
}

// MARK: - Stroke

extension Shape {

  /// Strokes the outline with a shape style, keeping each cell's background.
  public func stroke<S: ShapeStyle>(
    _ style: S,
    style strokeStyle: StrokeStyle = .init()
  ) -> some View {
    stroked(AnyShapeStyle(style), strokeStyle: strokeStyle, border: false)
  }

  /// Strokes the outline with the inherited foreground style.
  public func stroke(style strokeStyle: StrokeStyle = .init()) -> some View {
    stroked(nil, strokeStyle: strokeStyle, border: false)
  }

  fileprivate func stroked(
    _ style: AnyShapeStyle?, strokeStyle: StrokeStyle, border: Bool
  ) -> some View {
    ShapeRenderView(
      kindName: resolvedShapeKind,
      geometry: geometry,
      insetAmount: insetAmount,
      operation: .stroke(
        style: style,
        strokeStyle: strokeStyle.trimmed(to: strokeTrim),
        strokeBorder: border
      ),
      animatableShape: animatableShapeProvider(fills: false)
    )
  }
}

// MARK: - Stroke border

extension InsettableShape {
  /// Strokes a border inside the shape, keeping each cell's background.
  ///
  /// In an overlay, the border reserves its ring in the view's background
  /// fill so control chrome can show the surrounding surface at the edge.
  public func strokeBorder<S: ShapeStyle>(
    _ style: S,
    style strokeStyle: StrokeStyle = .init()
  ) -> some View {
    stroked(AnyShapeStyle(style), strokeStyle: strokeStyle, border: true)
  }

  /// Strokes a border inside the shape with the inherited foreground style.
  /// Without an inherited style it uses the semantic foreground color.
  public func strokeBorder(style strokeStyle: StrokeStyle = .init()) -> some View {
    stroked(nil, strokeStyle: strokeStyle, border: true)
  }
}

/// Scroll-specific appearance carried from authoring into layout, semantics,
/// and draw extraction without introducing a dependency on view styles.
package struct ScrollIndicatorAppearance: Equatable, Sendable {
  package var contentInsets: EdgeInsets
  package var verticalGlyph: String
  package var horizontalGlyph: String
  /// Each axis keeps its own paint through a change of indicator focus.
  package var verticalStyle: AnyShapeStyle
  package var horizontalStyle: AnyShapeStyle
  package var reservesSpace: Bool
  package var trackColor: Color?
  package var sharesBorder = false

  package init(
    contentInsets: EdgeInsets = .zero,
    verticalGlyph: String = String(ChromeGlyphs.standard(for: .standard).verticalScrollThumb),
    horizontalGlyph: String = String(ChromeGlyphs.standard(for: .standard).horizontalScrollThumb),
    verticalStyle: AnyShapeStyle = .semantic(.muted),
    horizontalStyle: AnyShapeStyle = .semantic(.muted),
    reservesSpace: Bool = true,
    trackColor: Color? = nil
  ) {
    self.contentInsets = contentInsets
    self.verticalGlyph = verticalGlyph
    self.horizontalGlyph = horizontalGlyph
    self.verticalStyle = verticalStyle
    self.horizontalStyle = horizontalStyle
    self.reservesSpace = reservesSpace
    self.trackColor = trackColor?.alpha == 1 ? trackColor : nil
  }

  /// Bounds shared by indicator drawing and hit regions, before track reservation.
  package func insetBounds(_ bounds: CellRect) -> CellRect {
    .init(
      origin: .init(
        x: bounds.origin.x + contentInsets.leading,
        y: bounds.origin.y + contentInsets.top),
      size: .init(
        width: max(0, bounds.size.width - contentInsets.horizontal),
        height: max(0, bounds.size.height - contentInsets.vertical)))
  }
}

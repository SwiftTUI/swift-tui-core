import SwiftTUICore

// Shared control chrome: the focus rail and highlighted rows.
//
// `controlFocusRail` draws (or reserves space for) the leading focus-indicator
// glyph; `highlightedControlRow` fills a row background when selected;
// `makeControlFocusRow` composes the two into the standard interactive-row layout
// used by lists, menus, pickers, and tab strips.

@MainActor
@ViewBuilder
package func controlFocusRail(
  glyphs: ChromeGlyphs,
  isVisible: Bool,
  style: AnyShapeStyle,
  inactiveStyle: AnyShapeStyle = AnyShapeStyle(.background),
  asciiMarker: Character? = nil,
  reservesSpaceWhenHidden: Bool = false
) -> some View {
  if isVisible {
    Text(String(glyphs.focusRail))
      .asciiFallback(asciiMarker)
      .foregroundStyle(style)
  } else if reservesSpaceWhenHidden {
    Text(String(repeating: " ", count: cellWidth(of: glyphs.focusRail)))
      .foregroundStyle(inactiveStyle)
  }
}

@MainActor
@ViewBuilder
package func highlightedControlRow<Row: View>(
  _ row: Row,
  isHighlighted: Bool,
  backgroundStyle: AnyShapeStyle
) -> some View {
  if isHighlighted {
    row.background {
      Rectangle().fill(backgroundStyle)
    }
  } else {
    row
  }
}

@MainActor
package func makeControlFocusRow<Content: View>(
  glyphs: ChromeGlyphs,
  showsRail: Bool,
  railStyle: AnyShapeStyle,
  isHighlighted: Bool,
  backgroundStyle: AnyShapeStyle,
  inactiveRailStyle: AnyShapeStyle = AnyShapeStyle(.background),
  asciiMarker: Character? = nil,
  reservesRailSpaceWhenHidden: Bool = false,
  spacing: Int = 1,
  @ViewBuilder content: () -> Content
) -> some View {
  highlightedControlRow(
    HStack(alignment: .center, spacing: spacing) {
      if showsRail || reservesRailSpaceWhenHidden {
        controlFocusRail(
          glyphs: glyphs,
          isVisible: showsRail,
          style: railStyle,
          inactiveStyle: inactiveRailStyle,
          asciiMarker: asciiMarker,
          reservesSpaceWhenHidden: reservesRailSpaceWhenHidden
        )
      }
      content()
    },
    isHighlighted: isHighlighted,
    backgroundStyle: backgroundStyle
  )
}

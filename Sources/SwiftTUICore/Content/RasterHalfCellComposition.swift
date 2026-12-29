extension RasterCell {
  /// Text can only keep one background. Average the two colors in the
  /// first color's RGB profile. Authored text blocks retain their own paper.
  package var backgroundForContent: Color? {
    guard style?.terminalFallback == .gradientFill,
      let first = style?.foregroundColor, let second = style?.backgroundColor
    else { return style?.backgroundColor }
    return meanFillColor(first, second)
  }
}

func meanFillColor(_ first: Color, _ second: Color) -> Color {
  let other =
    first.profile == second.profile
    ? second : second.converted(to: first.profile, gamutMapping: .preserve)
  return Color(
    red: (first.red + other.red) * 0.5, green: (first.green + other.green) * 0.5,
    blue: (first.blue + other.blue) * 0.5, alpha: (first.alpha + other.alpha) * 0.5,
    profile: first.profile)
}

/// Composes half-block glyphs by their pixel coverage. A missing channel
/// is transparent, so the opposite half may come from the underlay's foreground
/// rather than its background. Shared by Canvas/text raster and image fallback.
package func compositeHalfBlockCell(
  _ source: RasterCell, over underlay: RasterCell, blendMode: BlendMode? = nil
) -> RasterCell? {
  let horizontal = source.character == "▌" || source.character == "▐"
  guard source.spanWidth == 1, horizontal || source.character == "▀" || source.character == "▄"
  else {
    return nil
  }
  if blendMode == nil, source.style?.foregroundColor?.alpha == 1,
    source.style?.backgroundColor?.alpha == 1
  {
    return source
  }
  typealias Half = (color: Color?, index: UInt8?)
  func halves(_ cell: RasterCell) -> (Half, Half) {
    let foreground: Half = (cell.style?.foregroundColor, cell.style?.foregroundPaletteIndex)
    let background: Half = (cell.style?.backgroundColor, cell.style?.backgroundPaletteIndex)
    if cell.character == (horizontal ? "▌" : "▀") { return (foreground, background) }
    if cell.character == (horizontal ? "▐" : "▄") { return (background, foreground) }
    if cell.character == "█" { return (foreground, foreground) }
    let paper: Half = (cell.backgroundForContent, cell.style?.backgroundPaletteIndex)
    return (paper, paper)
  }
  func composed(_ source: Half, over under: Half) -> Half {
    var top = ResolvedTextStyle(backgroundColor: source.color)
    top.backgroundPaletteIndex = source.index
    var lower = ResolvedTextStyle(backgroundColor: under.color)
    lower.backgroundPaletteIndex = under.index
    let blended = top.composited(over: lower, blendMode: blendMode)
    return (blended.backgroundColor, blended.backgroundPaletteIndex)
  }
  let (sourceTop, sourceBottom) = halves(source)
  let (underTop, underBottom) = halves(underlay)
  let top = composed(sourceTop, over: underTop)
  let bottom = composed(sourceBottom, over: underBottom)
  var style = source.style ?? .init()
  let character: Character
  if source.character == (horizontal ? "▐" : "▄"), bottom.color != nil {
    // Preserve the authored glyph orientation. Both channel assignments encode
    // the same coverage, but controls and copied text still carry this glyph.
    character = horizontal ? "▐" : "▄"
    style.foregroundColor = bottom.color
    style.foregroundPaletteIndex = bottom.index
    style.backgroundColor = top.color
    style.backgroundPaletteIndex = top.index
  } else if top.color != nil {
    character = horizontal ? "▌" : "▀"
    style.foregroundColor = top.color
    style.foregroundPaletteIndex = top.index
    style.backgroundColor = bottom.color
    style.backgroundPaletteIndex = bottom.index
  } else if bottom.color != nil {
    character = horizontal ? "▐" : "▄"
    style.foregroundColor = bottom.color
    style.foregroundPaletteIndex = bottom.index
    style.backgroundColor = nil
  } else {
    return underlay
  }
  return RasterCell(character: character, style: style, hyperlink: source.hyperlink)
}

import SwiftTUICore

struct RasterImageOverlay: Sendable {
  var size: CellSize
  /// Nil means uncovered; a non-nil blank still paints opaque image content.
  var cells: [[RasterCell?]]
}

func fallbackRenderMode(
  for capabilityProfile: TerminalCapabilityProfile
) -> TerminalImageRenderMode {
  if capabilityProfile.layoutGlyphTier >= .basic {
    switch capabilityProfile.colorLevel {
    case .trueColor:
      return .fallbackTrueColor
    case .ansi256:
      return .fallbackANSI256
    case .ansi16:
      return .fallbackANSI16
    case .none:
      break
    }
  }
  return .fallbackASCII
}

func fallbackOutputSize(
  for mode: TerminalImageRenderMode,
  cellSize: CellSize
) -> PixelSize {
  switch mode {
  case .fallbackASCII:
    .init(
      width: cellSize.width,
      height: cellSize.height
    )
  case .fallbackANSI16, .fallbackANSI256, .fallbackTrueColor:
    quadrantSampleSize(cellSize)
  case .kitty, .sixel:
    .zero
  }
}

private func quadrantSampleSize(_ cells: CellSize) -> PixelSize {
  guard cells.width > 0, cells.height > 0, cells.width <= Int.max / 4 / cells.height else {
    return .zero
  }
  return .init(width: cells.width * 2, height: cells.height * 2)
}

func fallbackPaletteSize(
  for mode: TerminalImageRenderMode
) -> Int {
  switch mode {
  case .fallbackANSI16:
    16
  case .fallbackANSI256:
    256
  default:
    0
  }
}

func makeFallbackOverlay(
  for image: DecodedImage,
  cellSize: CellSize,
  mode: TerminalImageRenderMode
) -> RasterImageOverlay? {
  switch mode {
  case .fallbackTrueColor:
    directColorOverlay(
      for: image,
      cellSize: cellSize
    )
  case .fallbackANSI256:
    indexedColorOverlay(
      for: image,
      cellSize: cellSize,
      palette: ansi256Palette()
    )
  case .fallbackANSI16:
    indexedColorOverlay(
      for: image,
      cellSize: cellSize,
      palette: ansi16Palette()
    )
  case .fallbackASCII:
    asciiOverlay(
      for: image,
      cellSize: cellSize
    )
  case .kitty, .sixel:
    nil
  }
}

private func directColorOverlay(
  for image: DecodedImage,
  cellSize: CellSize
) -> RasterImageOverlay? {
  let size = quadrantSampleSize(cellSize)
  guard size.width > 0 else { return nil }
  let samples = scaledPixels(from: image, outputSize: size)
  guard samples.count == size.width * size.height else { return nil }
  return quadrantOverlay(cellSize: cellSize) { samples[$0]?.color }
}

private func indexedColorOverlay(
  for image: DecodedImage,
  cellSize: CellSize,
  palette: [Color]
) -> RasterImageOverlay? {
  let sampleSize = quadrantSampleSize(cellSize)
  guard sampleSize.width > 0, !palette.isEmpty else { return nil }
  let samples = scaledPixels(
    from: image,
    outputSize: sampleSize
  )
  guard samples.count == sampleSize.width * sampleSize.height else { return nil }
  let indices = floydSteinbergQuantizedIndices(
    pixels: samples,
    size: sampleSize,
    palette: palette
  )
  return quadrantOverlay(cellSize: cellSize) { position in
    indices[position].map { palette[$0].withAlpha(Double(samples[position]?.alpha ?? 0) / 255) }
  }
}

private func asciiOverlay(
  for image: DecodedImage,
  cellSize: CellSize
) -> RasterImageOverlay? {
  guard cellSize.width > 0, cellSize.height > 0 else {
    return nil
  }

  let samples = scaledPixels(
    from: image,
    outputSize: .init(width: cellSize.width, height: cellSize.height)
  )
  let ramp = Array(" .:-=+*#%@")
  var rows: [[RasterCell?]] = Array(
    repeating: Array(repeating: nil, count: cellSize.width),
    count: cellSize.height
  )

  for y in 0..<cellSize.height {
    for x in 0..<cellSize.width {
      let index = (y * cellSize.width) + x
      guard let pixel = samples[index] else {
        continue
      }

      let luminance = (2126 * pixel.red) + (7152 * pixel.green) + (722 * pixel.blue)
      let normalized = Double(luminance) / Double(10_000 * 255)
      let rampIndex = min(
        ramp.count - 1,
        max(0, Int((normalized * Double(ramp.count - 1)).rounded()))
      )
      rows[y][x] = .init(character: ramp[rampIndex])
    }
  }

  return .init(
    size: cellSize,
    cells: rows
  )
}

/// Two samples in each direction, with error diffusion (where applicable)
/// performed on the complete image before fitting individual glyphs.
private func quadrantOverlay(
  cellSize: CellSize, pixel: (Int) -> Color?
) -> RasterImageOverlay {
  var rows: [[RasterCell?]] = Array(
    repeating: Array(repeating: nil, count: cellSize.width),
    count: cellSize.height)
  let stride = cellSize.width * 2
  for y in 0..<cellSize.height {
    for x in 0..<cellSize.width {
      let origin = 2 * y * stride + 2 * x
      guard
        let cell = PixelMosaic.cell(
          rows: 2, tier: .basic,
          pixel: { dx, dy in
            pixel(origin + dy * stride + dx)
          })
      else { continue }
      // Keep a solid color in both channels. Unlike a plain space, a
      // uniform image tile must also composite correctly over prior images.
      let style = ResolvedTextStyle(
        foregroundColor: cell.foreground ?? cell.background,
        backgroundColor: cell.background)
      let glyph: Character = cell.character == " " ? "▀" : cell.character
      rows[y][x] = RasterCell(character: glyph, style: style)
    }
  }
  return RasterImageOverlay(size: cellSize, cells: rows)
}

private func ansi16Palette() -> [Color] {
  // Dither into the same colors the text encoder assigns to SGR slots.
  // Using the appearance theme here quantizes a second time at emission.
  TerminalCellTextRenderer.ansi16Palette.map { $0.1 }
}

private func ansi256Palette() -> [Color] {
  var palette = ansi16Palette()
  let cubeComponents: [Double] = [0, 95, 135, 175, 215, 255].map { $0 / 255.0 }

  for red in cubeComponents {
    for green in cubeComponents {
      for blue in cubeComponents {
        palette.append(
          .init(
            red: red,
            green: green,
            blue: blue
          )
        )
      }
    }
  }

  for index in 0..<24 {
    let component = Double(8 + (index * 10)) / 255.0
    palette.append(
      .init(
        red: component,
        green: component,
        blue: component
      )
    )
  }

  return palette
}

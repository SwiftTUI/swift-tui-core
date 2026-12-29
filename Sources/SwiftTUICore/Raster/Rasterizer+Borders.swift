extension Rasterizer {
  internal func paintStroke(
    in bounds: CellRect,
    geometry: ShapeGeometry,
    insetAmount: Int,
    style: AnyShapeStyle,
    strokeStyle: StrokeStyle,
    strokeBorder: Bool,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = [],
    lineArms: LineArmsTable? = nil
  ) {
    let strokeStyle = strokeStyle.forHost(environment.glyphTier)
    guard bounds.size.width > 0, bounds.size.height > 0, strokeStyle.borderSet != .none else {
      return
    }

    guard let shapeBounds = shapeInsetBounds(bounds, by: insetAmount) else { return }
    let geometry = geometry.resolved(
      in: shapeBounds.size,
      trimAspectRatio: RectangleStrokeTrack.snappedAspectRatio(
        environment.cellPixelMetrics.aspectRatio))
    guard shapeBounds.size.width > 0, shapeBounds.size.height > 0 else {
      return
    }
    let foregroundColorMode = resolvedColorMode(
      from: style,
      environment: environment,
      bounds: shapeBounds
    )

    if case .constant(nil) = foregroundColorMode { return }

    // Curved shapes draw their outline onto a Braille canvas so the
    // stroke resolves to sub-cell precision.
    switch geometry {
    case .circle, .ellipse, .capsule, .path:
      // Curved shapes and custom paths stroke their outline onto the Braille
      // canvas at sub-cell precision. For `.path`, `strokeBorder` keeps the
      // outline inside the filled interior (mask intersection).
      paintSubpixelShape(
        geometry: geometry,
        shapeBounds: shapeBounds,
        colorMode: foregroundColorMode,
        stroke: true,
        strokeBorder: strokeBorder,
        strokeStyle: strokeStyle,
        environment: environment,
        cells: &cells,
        clip: clip,
        blendMode: blendMode,
        dirtyRows: dirtyRows,
        paintLayerRecorder: paintLayerRecorder,
        paintEffects: paintEffects
      )
      return
    case .rectangle, .roundedRectangle, .trimmed:
      break
    }

    let roundsCorners: Bool
    let startsAtTrailingEdge: Bool
    if case .roundedRectangle(let cornerRadius) = geometry, cornerRadius > 0 {
      roundsCorners = true
      startsAtTrailingEdge = true
    } else {
      roundsCorners = strokeStyle.lineJoin == .round
      startsAtTrailingEdge = false
    }
    let pen = StrokePen(borderSet: strokeStyle.borderSet, roundsCorners: roundsCorners)
    let track = RectangleStrokeTrack(
      width: shapeBounds.size.width,
      height: shapeBounds.size.height,
      aspectRatio: environment.cellPixelMetrics.aspectRatio
    )
    track.forEachInk(
      pen: pen,
      // SwiftUI starts a rounded rectangle's path at the middle of its
      // trailing edge, and a rectangle's at its top-leading corner.
      mask: startsAtTrailingEdge
        ? StrokeMask(strokeStyle, origin: track.trailingEdgeMidpoint)
        : StrokeMask(strokeStyle, trimOrigin: track.leadingCornerVertex),
      // Per-row cull (D70).
      rows: dirtyRows.map { dirtyRows in { dirtyRows.contains(shapeBounds.origin.y + $0) } },
      within: strokeWindow(for: shapeBounds, cells: cells, clip: clip)
    ) { ink in
      let cell = ink.cell
      if cell.x == shapeBounds.size.width - 1,
        strokeStyle.borderRuns.contains(where: { $0.edge == .trailing && $0.range.contains(cell.y) }
        )
      {
        return
      }
      writeStrokeGlyph(
        mergedGlyph(
          ink, atX: shapeBounds.origin.x + cell.x, y: shapeBounds.origin.y + cell.y,
          cells: cells, clip: clip, dirtyRows: dirtyRows, lineArms: lineArms),
        reversed: strokeStyle.borderSet.reverses(
          side: track.paintSide(for: cell, sides: .all), x: cell.x, y: cell.y,
          size: shapeBounds.size, sides: .all),
        foregroundColorMode: foregroundColorMode,
        environment: environment,
        bounds: shapeBounds,
        x: shapeBounds.origin.x + cell.x,
        y: shapeBounds.origin.y + cell.y,
        cells: &cells,
        clip: clip,
        blendMode: blendMode,
        dirtyRows: dirtyRows,
        paintLayerRecorder: paintLayerRecorder,
        paintEffects: paintEffects
      )
    }
  }

  internal func paintRule(
    in bounds: CellRect,
    style: AnyShapeStyle,
    strokeStyle: StrokeStyle,
    stackAxis: Axis?,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = [],
    lineArms: LineArmsTable? = nil
  ) {
    let strokeStyle = strokeStyle.forHost(environment.glyphTier)
    guard bounds.size.width > 0, bounds.size.height > 0, strokeStyle.borderSet != .none else {
      return
    }

    let foregroundColorMode = resolvedColorMode(
      from: style,
      environment: environment,
      bounds: bounds
    )
    let drawsHorizontal =
      switch stackAxis {
      case .vertical?:
        true
      case .horizontal?:
        false
      case nil:
        bounds.size.width >= bounds.size.height
      }
    // A rule is a rectangle one row high or one column wide, which the track
    // walks as a line.
    let line: CellRect =
      drawsHorizontal
      ? CellRect(
        origin: .init(x: bounds.origin.x, y: bounds.origin.y + (bounds.size.height / 2)),
        size: .init(width: bounds.size.width, height: 1))
      : CellRect(
        origin: .init(x: bounds.origin.x + (bounds.size.width / 2), y: bounds.origin.y),
        size: .init(width: 1, height: bounds.size.height))
    let track = RectangleStrokeTrack(
      width: line.size.width,
      height: line.size.height,
      aspectRatio: environment.cellPixelMetrics.aspectRatio,
      lineAxis: drawsHorizontal ? .horizontal : .vertical
    )
    track.forEachInk(
      pen: StrokePen(
        borderSet: strokeStyle.borderSet, roundsCorners: strokeStyle.lineJoin == .round),
      mask: StrokeMask(strokeStyle),
      // Per-row cull (D70).
      rows: dirtyRows.map { dirtyRows in { dirtyRows.contains(line.origin.y + $0) } },
      within: strokeWindow(for: line, cells: cells, clip: clip)
    ) { ink in
      let cell = ink.cell
      if let lineArms, ink.hardArms != nil {
        let point = CellPoint(x: line.origin.x + cell.x, y: line.origin.y + cell.y)
        if drawsHorizontal {
          if cell.x == 0 { lineArms.recordEndpoint(point, toward: .west) }
          if cell.x == line.size.width - 1 { lineArms.recordEndpoint(point, toward: .east) }
        } else {
          if cell.y == 0 { lineArms.recordEndpoint(point, toward: .north) }
          if cell.y == line.size.height - 1 { lineArms.recordEndpoint(point, toward: .south) }
        }
      }
      writeStrokeGlyph(
        mergedGlyph(
          ink, atX: line.origin.x + cell.x, y: line.origin.y + cell.y,
          cells: cells, clip: clip, dirtyRows: dirtyRows, lineArms: lineArms),
        reversed: strokeStyle.borderSet.reversed.contains(drawsHorizontal ? .top : .left),
        foregroundColorMode: foregroundColorMode,
        environment: environment,
        bounds: bounds,
        x: line.origin.x + cell.x,
        y: line.origin.y + cell.y,
        cells: &cells,
        clip: clip,
        blendMode: blendMode,
        dirtyRows: dirtyRows,
        paintLayerRecorder: paintLayerRecorder,
        paintEffects: paintEffects
      )
    }
  }

  /// The glyph a stroke draws in a cell, merged with any line stroke that drew
  /// there earlier in the pass. Without a table it is the stroke's own glyph.
  ///
  /// A cell that `write` would skip records nothing: a stroke that is clipped
  /// away, or culled by the dirty rows, put no arms on the surface.
  internal func mergedGlyph(
    _ ink: RectangleStrokeTrack.Ink,
    atX x: Int,
    y: Int,
    cells: [[RasterCell]],
    clip: CellRect?,
    dirtyRows: Set<Int>?,
    lineArms: LineArmsTable?
  ) -> Character {
    guard let lineArms, cells.indices.contains(y), cells[y].indices.contains(x) else {
      return ink.glyph
    }
    if let dirtyRows, !dirtyRows.contains(y) {
      return ink.glyph
    }
    if let clip, !clip.contains(CellPoint(x: x, y: y)) {
      return ink.glyph
    }
    return lineArms.glyph(merging: ink, atX: x, y: y, current: cells[y][x].character)
  }

  internal func writeStrokeGlyph(
    _ character: Character,
    width: Int = 1,
    reversed: Bool = false,
    foregroundColorMode: ResolvedShapeColorMode,
    environment: StyleEnvironmentSnapshot,
    bounds: CellRect,
    x: Int,
    y: Int,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = []
  ) {
    guard
      let foregroundColor = resolveColor(
        from: foregroundColorMode, bounds: bounds, sampleX: x, sampleY: y),
      foregroundColor.alpha > 0
    else { return }
    // Composite only the foreground. Reading a neighboring cell here would
    // let adjacent rows bleed into the ring and make paint order observable.
    let background = currentCellBackground(cells: cells, x: x, y: y)
    var style = ResolvedTextStyle(foregroundColor: foregroundColor)
    if reversed, foregroundColor.alpha == 1, let background, background.alpha == 1 {
      // Store the exchanged paints directly so every host sees the same pair.
      style.foregroundColor = background
      style.backgroundColor = foregroundColor
    }
    let resolvedStyle = accessibilityGraphicStyle(
      style, environment: environment, currentBackground: background)
    write(
      character,
      width: width,
      style: resolvedStyle.isDefault ? nil : resolvedStyle,
      atX: x,
      y: y,
      cells: &cells,
      clip: clip,
      blendMode: blendMode,
      dirtyRows: dirtyRows,
      paintLayerRecorder: paintLayerRecorder,
      paintEffects: paintEffects
    )
  }
}

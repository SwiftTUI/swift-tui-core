extension Rasterizer {
  internal func paintFill(
    in bounds: CellRect,
    geometry: ShapeGeometry,
    insetAmount: Int,
    style: AnyShapeStyle,
    mode: ShapeFillMode,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = []
  ) {
    guard bounds.size.width > 0, bounds.size.height > 0 else {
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
    let colorMode = resolvedColorMode(
      from: style,
      environment: environment,
      bounds: shapeBounds
    )

    // A nil constant color means the fill is fully transparent — skip painting.
    if case .constant(nil) = colorMode {
      return
    }

    // Solid curves and paths use subpixel coverage. Tile glyphs and inset
    // background masks use the same silhouette during the cell walk below.
    switch geometry {
    case .circle, .ellipse, .capsule, .path:
      if case .tile = colorMode { break }
      if case .interior = mode { break }
      paintSubpixelShape(
        geometry: geometry,
        shapeBounds: shapeBounds,
        colorMode: colorMode,
        stroke: false,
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

    // Walk only the cells the writers could touch (STUI-618). `write` and
    // `tintCell` already no-op outside the surface and the clip and skip
    // non-dirty rows, so intersecting the walked rectangle with those first
    // changes no output; it only stops the geometry test and the per-cell
    // colour resolution from running for cells that were always going to be
    // dropped. The gradient stays anchored to `shapeBounds`: narrowing the
    // walk must not move its centre or change its colours.
    guard let walkRect = fillWalkRect(shapeBounds: shapeBounds, clip: clip, cells: cells) else {
      return
    }
    var work = RasterWorkCounters()
    work.fills = 1
    let probe = RasterWorkProbe.active()
    defer { probe?.record(work) }

    // Detect whether this fill carries alpha for the tint path.
    let constantColor: Color?
    let isTranslucent: Bool
    let tileStyle: ResolvedTileColorMode?
    switch colorMode {
    case .constant(let color):
      constantColor = color
      isTranslucent = (color?.alpha ?? 0) < 1
      tileStyle = nil
    case .sampled, .sampledRadial, .sampledAngular, .sampledMesh, .accessibility, .opaque:
      constantColor = nil
      // Sampled (gradient) fills may have per-stop alpha.
      isTranslucent = false
      tileStyle = nil
    case .tile(let tile):
      constantColor = nil
      isTranslucent = false
      tileStyle = tile
    }

    // A radial fill whose stops prove a bounded transparent support visits
    // only the cells inside that support (§4C). Every other fill — and every
    // fill under the equivalence switch — takes the full walk below.
    if tileStyle == nil, constantColor == nil, !isTranslucent,
      case .sampledRadial(let prepared) = colorMode,
      let support = prepared.support,
      !Rasterizer.forceReferenceRadialWalk
    {
      paintRadialSupportFill(
        prepared: prepared,
        support: support,
        walkRect: walkRect,
        shapeBounds: shapeBounds,
        geometry: geometry,
        mode: mode,
        environment: environment,
        cells: &cells,
        clip: clip,
        blendMode: blendMode,
        dirtyRows: dirtyRows,
        paintLayerRecorder: paintLayerRecorder,
        paintEffects: paintEffects,
        work: &work
      )
      return
    }

    // A constant fill writes the same style into every cell it covers, so it
    // shares one attributes object across the whole walk.
    let constantFillAttributes: RasterCellAttributes? = constantColor.flatMap { color in
      let resolvedStyle = ResolvedTextStyle(backgroundColor: color)
      return resolvedStyle.isDefault
        ? nil : RasterCellAttributes.make(style: resolvedStyle, hyperlink: nil)
    }

    // A full rectangle contains every cell of its own bounds, and the walk
    // never leaves them, so the per-cell containment test cannot fail.
    let containsEveryWalkedCell =
      if case .rectangle = geometry, case .full = mode { true } else { false }

    // A vertical linear gradient has the same pair of inks across the row.
    // Cache the samples, never a composite that depends on the underlay.
    let repeatsAcrossRow =
      if case .sampled(let gradient) = colorMode {
        gradient.startPoint.x == gradient.endPoint.x
      } else { false }
    let rowStart = max(walkRect.origin.x, 0)
    for y in walkRect.origin.y..<walkRect.maxY {
      var rowSamples: FillSamples?
      // Per-row cull (D70): skips `shapeContains` and the per-cell colour
      // resolution below for rows `write` would clamp away anyway.
      if let dirtyRows, !dirtyRows.contains(y) {
        continue
      }
      var x = rowStart
      let rowEnd = min(walkRect.maxX, cells[y].count)
      while x < rowEnd {
        work.visitedCells += 1
        guard
          containsEveryWalkedCell
            || shapeContains(
              pointX: x,
              pointY: y,
              in: shapeBounds,
              geometry: geometry,
              fillMode: mode,
              metrics: environment.cellPixelMetrics,
              glyphs: environment.shapeFillGlyphs
            )
        else {
          x += 1
          continue
        }

        if let tileStyle {
          let cell = tileStyle.pattern.cell(
            atX: x - shapeBounds.origin.x, y: y - shapeBounds.origin.y)
          guard
            let tileCellStyle = resolvedTileCellStyle(
              tileStyle, cell: cell, bounds: shapeBounds, sampleX: x, sampleY: y,
              environment: environment,
              currentBackground: currentCellBackground(cells: cells, x: x, y: y)
            )
          else {
            x += 1
            continue
          }
          write(
            cell.character,
            style: tileCellStyle,
            atX: x,
            y: y,
            cells: &cells,
            clip: clip,
            blendMode: blendMode,
            dirtyRows: dirtyRows,
            paintLayerRecorder: paintLayerRecorder,
            paintEffects: paintEffects
          )
          x += 1
          continue
        }

        if isTranslucent {
          if let color = constantColor, color.alpha > 0 {
            if let blendMode {
              work.blendedWrites += 1
              write(
                " ",
                attributes: constantFillAttributes,
                atX: x,
                y: y,
                cells: &cells,
                clip: clip,
                blendMode: blendMode,
                dirtyRows: dirtyRows,
                paintLayerRecorder: paintLayerRecorder,
                paintEffects: paintEffects
              )
            } else {
              // Translucent constant fill: tint existing cell in-place.
              tintCell(
                atX: x,
                y: y,
                with: color,
                cells: &cells,
                clip: clip,
                dirtyRows: dirtyRows,
                paintLayerRecorder: paintLayerRecorder,
                paintEffects: paintEffects
              )
            }
          }
        } else if constantColor != nil {
          // Opaque constant fill: overwrite cell.
          if blendMode != nil {
            work.blendedWrites += 1
          }
          write(
            " ",
            attributes: constantFillAttributes,
            atX: x,
            y: y,
            cells: &cells,
            clip: clip,
            blendMode: blendMode,
            dirtyRows: dirtyRows,
            paintLayerRecorder: paintLayerRecorder,
            paintEffects: paintEffects
          )
        } else {
          let samples =
            rowSamples
            ?? fillSamples(
              colorMode, bounds: shapeBounds, x: x, y: y,
              tier: environment.glyphTier)
          if repeatsAcrossRow { rowSamples = samples }
          if case .sampledRadial = colorMode {
            work.radialSamples += environment.glyphTier == .ascii ? 1 : 2
          }
          paintSampledFillCell(
            samples,
            atX: x,
            y: y,
            cells: &cells,
            clip: clip,
            blendMode: blendMode,
            dirtyRows: dirtyRows,
            paintLayerRecorder: paintLayerRecorder,
            paintEffects: paintEffects,
            work: &work
          )
        }
        x += 1
      }
    }
  }

  /// The rectangle a fill's cell walk has to visit: `shapeBounds` clipped to
  /// the surface's rows and to `clip`. Columns are clamped per row by the
  /// callers (`cells[y].count`), so a ragged surface is handled the way
  /// `write` handles it. `nil` when nothing can be painted.
  private func fillWalkRect(
    shapeBounds: CellRect,
    clip: CellRect?,
    cells: [[RasterCell]]
  ) -> CellRect? {
    let surfaceRows = CellRect(
      origin: CellPoint(x: shapeBounds.origin.x, y: 0),
      size: CellSize(width: shapeBounds.size.width, height: cells.count)
    )
    guard let onSurface = intersect(shapeBounds, surfaceRows) else {
      return nil
    }
    guard let clip else {
      return onSurface
    }
    return intersect(onSurface, clip)
  }

  /// A translucent layer over text tints the existing glyph. Over an empty
  /// cell or a previous gradient each half can instead be composed separately.
  private func paintSampledFillCell(
    _ samples: FillSamples,
    atX x: Int,
    y: Int,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode?,
    dirtyRows: Set<Int>?,
    paintLayerRecorder: RasterPaintLayerRecorder?,
    paintEffects: [DrawEffect],
    work: inout RasterWorkCounters
  ) {
    var fillColor = samples.first
    if let first = samples.first, let second = samples.second {
      guard first.alpha > 0 || second.alpha > 0 else {
        work.zeroAlphaSkips += 1
        return
      }
      if first.alpha < 1 || second.alpha < 1, blendMode == nil,
        cells[y][x].character != " ", cells[y][x].style?.terminalFallback != .gradientFill
      {
        fillColor = meanFillColor(first, second)
      } else {
        var style = ResolvedTextStyle(foregroundColor: first, backgroundColor: second)
        style.terminalFallback = .gradientFill
        if blendMode != nil { work.blendedWrites += 1 }
        write(
          samples.horizontal ? "▌" : "▀", style: style, atX: x, y: y, cells: &cells,
          clip: clip, blendMode: blendMode, dirtyRows: dirtyRows,
          paintLayerRecorder: paintLayerRecorder, paintEffects: paintEffects)
        return
      }
    }

    if let fillColor, fillColor.alpha < 1 {
      if fillColor.alpha > 0 {
        if let blendMode {
          let resolvedStyle = ResolvedTextStyle(backgroundColor: fillColor)
          work.blendedWrites += 1
          write(
            " ",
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
        } else {
          tintCell(
            atX: x,
            y: y,
            with: fillColor,
            cells: &cells,
            clip: clip,
            dirtyRows: dirtyRows,
            paintLayerRecorder: paintLayerRecorder,
            paintEffects: paintEffects
          )
        }
      } else {
        work.zeroAlphaSkips += 1
      }
      return
    }

    let resolvedStyle = ResolvedTextStyle(backgroundColor: fillColor)
    let style = resolvedStyle.isDefault ? nil : resolvedStyle
    if blendMode != nil {
      work.blendedWrites += 1
    }
    write(
      " ",
      style: style,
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

  /// Walks a radial fill's transparent support only (§4C).
  ///
  /// For each row the aspect-corrected vertical offset from the centre is
  /// fixed, so the cells whose centre distance can fall inside the open
  /// annulus `(inner, outer)` form at most two horizontal spans: the outer
  /// circle's chord, minus the inner circle's chord when the row crosses the
  /// hole. Each span is widened by one whole cell (the hole narrowed by one),
  /// and every candidate cell still goes through the reference sampler and the
  /// reference zero-alpha skip. That is why floating-point rounding in the
  /// chord arithmetic cannot omit a contributing cell: the arithmetic is
  /// accurate to far better than a cell, and a cell that lands inside the
  /// margin but samples to zero alpha is dropped by the same test the full
  /// walk applies. Rows are visited top to bottom and spans left to right,
  /// so the surviving writes — and their paint-layer fragments — occur
  /// in exactly the reference order.
  private func paintRadialSupportFill(
    prepared: PreparedRadialGradient,
    support: PreparedRadialGradient.Support,
    walkRect: CellRect,
    shapeBounds: CellRect,
    geometry: ShapeGeometry,
    mode: ShapeFillMode,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode?,
    dirtyRows: Set<Int>?,
    paintLayerRecorder: RasterPaintLayerRecorder?,
    paintEffects: [DrawEffect],
    work: inout RasterWorkCounters
  ) {
    // The support proof used cell centers. Expand the annulus to include
    // quarter-cell samples along either axis, in horizontal cell units.
    let margin = environment.glyphTier == .ascii ? 0 : 0.25 * max(1, prepared.aspectRatio)
    let outerRadius = support.outerRadius + margin
    let innerRadius = max(0, support.innerRadius - margin)
    // Whole-layer cull. The farthest cell centre is a corner cell (the
    // distance is convex), and half a cell of margin absorbs rounding.
    if support.outerRadius <= 0
      || innerRadius > prepared.farthestCellCenterDistance(in: walkRect) + 0.5
    {
      work.culledLayers += 1
      return
    }
    let outerSquared = outerRadius * outerRadius
    let innerSquared = innerRadius * innerRadius
    let centerX = prepared.centerX
    let rowStart = max(walkRect.origin.x, 0)

    for y in walkRect.origin.y..<walkRect.maxY {
      if let dirtyRows, !dirtyRows.contains(y) {
        work.skippedRows += 1
        continue
      }
      let rowEnd = min(walkRect.maxX, cells[y].count)
      guard rowStart < rowEnd else {
        continue
      }
      let dy = (Double(y) + 0.5 - prepared.centerY) * prepared.aspectRatio
      let dySquared = dy * dy
      guard dySquared < outerSquared else {
        work.skippedRows += 1
        continue
      }
      work.spanRows += 1

      // Cells with `|dx| < outerHalfWidth` are the only candidates; in cell
      // indices that is the open interval `(cx - w - 0.5, cx + w - 0.5)`,
      // widened here by one cell on each side.
      let outerHalfWidth = (outerSquared - dySquared).squareRoot()
      let spanStart = Self.clampedCell(
        (centerX - outerHalfWidth - 0.5).rounded(.down),
        lower: rowStart, upper: rowEnd)
      let spanEnd = Self.clampedCell(
        (centerX + outerHalfWidth - 0.5).rounded(.up) + 1,
        lower: rowStart, upper: rowEnd)
      guard spanStart < spanEnd else {
        continue
      }

      // The hole: cells with `|dx| ≤ innerHalfWidth` sample inside the inner
      // radius. The closed interval `[cx - w - 0.5, cx + w - 0.5]` is
      // narrowed by one cell on each side before being cut out.
      var holeStart = spanEnd
      var holeEnd = spanEnd
      if innerSquared > dySquared {
        let innerHalfWidth = (innerSquared - dySquared).squareRoot()
        holeStart = Self.clampedCell(
          (centerX - innerHalfWidth - 0.5).rounded(.up) + 1,
          lower: spanStart, upper: spanEnd)
        holeEnd = Self.clampedCell(
          (centerX + innerHalfWidth - 0.5).rounded(.down),
          lower: spanStart, upper: spanEnd)
        if holeStart >= holeEnd {
          holeStart = spanEnd
          holeEnd = spanEnd
        }
      }

      for span in [spanStart..<holeStart, holeEnd..<spanEnd] where !span.isEmpty {
        for x in span {
          work.visitedCells += 1
          guard
            shapeContains(
              pointX: x,
              pointY: y,
              in: shapeBounds,
              geometry: geometry,
              fillMode: mode,
              metrics: environment.cellPixelMetrics,
              glyphs: environment.shapeFillGlyphs
            )
          else {
            continue
          }
          work.radialSamples += environment.glyphTier == .ascii ? 1 : 2
          let samples = fillSamples(
            .sampledRadial(prepared), bounds: shapeBounds, x: x, y: y,
            tier: environment.glyphTier)
          paintSampledFillCell(
            samples,
            atX: x,
            y: y,
            cells: &cells,
            clip: clip,
            blendMode: blendMode,
            dirtyRows: dirtyRows,
            paintLayerRecorder: paintLayerRecorder,
            paintEffects: paintEffects,
            work: &work
          )
        }
      }
    }
  }

  /// Converts a chord endpoint to a cell index, saturating at the row's
  /// bounds so an enormous radius cannot overflow the conversion.
  private static func clampedCell(_ value: Double, lower: Int, upper: Int) -> Int {
    guard !value.isNaN else {
      return lower
    }
    if value <= Double(lower) {
      return lower
    }
    if value >= Double(upper) {
      return upper
    }
    return Int(value)
  }

  /// Paints a ``Canvas`` view's drawing into the raster buffer.
  ///
  /// Canvas is the arbitrary-drawing escape hatch that sits alongside
  /// the shape pipeline: the layout engine reserves the cell frame, and
  /// here we build a ``CanvasContext`` sized to those cells, invoke the
  /// user's drawing, and copy its direct-cell and grid-glyph layers into
  /// the raster buffer.
  internal func paintCanvasDrawing(
    in bounds: CellRect,
    payload: CanvasPayload,
    foregroundStyle: AnyShapeStyle,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = []
  ) {
    let cellW = bounds.size.width
    let cellH = bounds.size.height
    guard cellW > 0, cellH > 0 else {
      return
    }

    let foregroundMode = resolvedColorMode(
      from: foregroundStyle, environment: environment, bounds: bounds)
    let initialForeground =
      resolveColor(
        from: foregroundMode, bounds: bounds,
        sampleX: bounds.origin.x, sampleY: bounds.origin.y) ?? environment.theme.foreground

    var context = CanvasContext(
      canvas: CanvasGridBuffer(
        size: CellSize(width: cellW, height: cellH),
        grid: payload.grid
      ),
      foreground: initialForeground,
      background: nil,
      glyphTier: environment.glyphTier
    )
    guard context.size.width > 0, context.size.height > 0 else {
      return
    }
    payload.drawing.draw(into: &context)
    let assignedForeground = context.foreground.repairedForDrawing()
    let assignedBackground = context.background?.repairedForDrawing()

    func foreground(atX x: Int, y: Int) -> Color {
      if context.foregroundWasAssigned { return assignedForeground }
      return resolveColor(
        from: foregroundMode, bounds: bounds,
        sampleX: bounds.origin.x + x, sampleY: bounds.origin.y + y) ?? environment.theme.foreground
    }

    let originX = bounds.origin.x
    let originY = bounds.origin.y

    // Direct cells paint first so Braille drawing can layer foreground
    // dots over dense per-cell backgrounds.
    for cellY in 0..<cellH {
      // Per-row cull (D70). The subpixel loops that built this canvas write
      // only into the in-memory `CanvasGridBuffer`, never into `cells`, so this
      // cell-row loop is the only surface-touching one and it maps 1:1 to
      // surface rows.
      if let dirtyRows, !dirtyRows.contains(originY + cellY) {
        continue
      }
      for cellX in 0..<cellW {
        guard let cell = context.directCells[cellY][cellX] else {
          continue
        }
        let cellStyle = accessibilityGraphicStyle(
          ResolvedTextStyle(
            foregroundColor: (cell.foreground?.repairedForDrawing()
              ?? foreground(atX: cellX, y: cellY)).opacity(payload.opacity),
            backgroundColor: cell.background?.repairedForDrawing().opacity(payload.opacity)
          ), environment: environment,
          currentBackground: currentCellBackground(
            cells: cells, x: originX + cellX, y: originY + cellY),
          target: environment.accessibilityPreferences.contrast == .increased ? 7 : 4.5)
        write(
          cell.character,
          width: cellWidth(of: cell.character),
          style: cellStyle.isDefault ? nil : cellStyle,
          atX: originX + cellX,
          y: originY + cellY,
          cells: &cells,
          clip: clip,
          blendMode: blendMode,
          dirtyRows: dirtyRows,
          paintLayerRecorder: paintLayerRecorder,
          paintEffects: paintEffects
        )
      }
    }

    // Walk the grid canvas and emit a glyph for every cell the drawing
    // touched. Styled sample writes carry one style per terminal cell;
    // unstyled cells fall back to the context's final foreground/background
    // values.

    for cellY in 0..<cellH {
      // Per-row cull (D70).
      if let dirtyRows, !dirtyRows.contains(originY + cellY) {
        continue
      }
      for cellX in 0..<cellW {
        guard let character = context.canvas.character(x: cellX, y: cellY) else {
          continue
        }
        var resolvedStyle =
          context.gridCellStyles[cellY][cellX]
          ?? ResolvedTextStyle(
            foregroundColor: foreground(atX: cellX, y: cellY), backgroundColor: assignedBackground)
        resolvedStyle.foregroundColor = resolvedStyle.foregroundColor?.repairedForDrawing()
          .opacity(payload.opacity)
        resolvedStyle.backgroundColor = resolvedStyle.backgroundColor?.repairedForDrawing()
          .opacity(payload.opacity)
        resolvedStyle = accessibilityGraphicStyle(
          resolvedStyle, environment: environment,
          currentBackground: currentCellBackground(
            cells: cells, x: originX + cellX, y: originY + cellY))
        switch context.grid.style {
        case .braille2x4: resolvedStyle.terminalFallback = .brailleShape
        case .octant2x4: resolvedStyle.terminalFallback = .octantCanvas
        case .sextant2x3: resolvedStyle.terminalFallback = .sextantCanvas
        default: break
        }
        let styleToWrite: ResolvedTextStyle? =
          resolvedStyle.isDefault ? nil : resolvedStyle
        write(
          character,
          style: styleToWrite,
          atX: originX + cellX,
          y: originY + cellY,
          cells: &cells,
          clip: clip,
          blendMode: blendMode,
          dirtyRows: dirtyRows,
          paintLayerRecorder: paintLayerRecorder,
          paintEffects: paintEffects
        )
      }
    }
  }

  /// Curves sample the quadrant centers directly. Paths and strokes use
  /// a clipped 2×4 canvas to preserve thin features and winding rules.
  internal func paintSubpixelShape(
    geometry: ShapeGeometry,
    shapeBounds: CellRect,
    colorMode: ResolvedShapeColorMode,
    stroke: Bool,
    strokeBorder: Bool = false,
    strokeStyle: StrokeStyle? = nil,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = []
  ) {
    guard let rowWindow = fillWalkRect(shapeBounds: shapeBounds, clip: clip, cells: cells) else {
      return
    }
    let surfaceWidth = cells[rowWindow.origin.y..<rowWindow.maxY].lazy.map(\.count).max() ?? 0
    guard
      let visible = rowWindow.intersection(
        CellRect(
          origin: .zero, size: CellSize(width: surfaceWidth, height: cells.count)))
    else { return }
    let useBraille = stroke || environment.shapeFillGlyphs == .braille
    let solid =
      useBraille
      ? nil
      : SolidCurve(
        geometry, size: shapeBounds.size, metrics: environment.cellPixelMetrics)
    let canvas =
      solid == nil
      ? shapeSampleCanvas(
        geometry: geometry, shapeBounds: shapeBounds, visible: visible, stroke: stroke,
        strokeBorder: strokeBorder, strokeStyle: strokeStyle, environment: environment) : nil
    let originX = visible.origin.x
    let originY = visible.origin.y
    var work = RasterWorkCounters()
    let pairedInterior =
      !stroke && !useBraille && !colorMode.isPositionIndependent
      && environment.glyphTier >= .basic

    for cellY in 0..<visible.size.height {
      if let dirtyRows, !dirtyRows.contains(originY + cellY) { continue }
      for cellX in 0..<visible.size.width {
        let targetX = originX + cellX
        let targetY = originY + cellY
        let glyph: Character
        if let solid {
          let mask = solid.mask(
            cellX: targetX - shapeBounds.origin.x, cellY: targetY - shapeBounds.origin.y)
          guard mask != 0 else { continue }
          glyph = CanvasGridBuffer.quadrantGlyph(mask)
        } else {
          guard let cell = canvas?.cell(x: cellX, y: cellY), cell.mask != 0 else { continue }
          glyph = useBraille ? cell.glyph : cell.solidFillGlyph
        }
        // Partial coverage needs the glyph to describe the silhouette.
        // A fully covered cell has both channels available for a gradient.
        if pairedInterior, glyph == "█", targetX < cells[targetY].count {
          let samples = fillSamples(
            colorMode, bounds: shapeBounds, x: targetX, y: targetY, tier: environment.glyphTier)
          if samples.second != nil {
            paintSampledFillCell(
              samples, atX: targetX, y: targetY, cells: &cells, clip: clip, blendMode: blendMode,
              dirtyRows: dirtyRows, paintLayerRecorder: paintLayerRecorder,
              paintEffects: paintEffects,
              work: &work)
            continue
          }
        }
        let foregroundColor = resolveColor(
          from: colorMode,
          bounds: shapeBounds,
          sampleX: targetX,
          sampleY: targetY
        )
        guard let foregroundColor, foregroundColor.alpha > 0 else { continue }
        var resolved = accessibilityGraphicStyle(
          ResolvedTextStyle(foregroundColor: foregroundColor), environment: environment,
          currentBackground: currentCellBackground(cells: cells, x: targetX, y: targetY))
        if useBraille { resolved.terminalFallback = .brailleShape }
        write(
          glyph,
          style: resolved.isDefault ? nil : resolved,
          atX: targetX,
          y: targetY,
          cells: &cells,
          clip: clip,
          blendMode: blendMode,
          dirtyRows: dirtyRows,
          paintLayerRecorder: paintLayerRecorder,
          paintEffects: paintEffects
        )
      }
    }
  }

  private func shapeSampleCanvas(
    geometry: ShapeGeometry, shapeBounds: CellRect, visible: CellRect,
    stroke: Bool, strokeBorder: Bool, strokeStyle: StrokeStyle?,
    environment: StyleEnvironmentSnapshot
  ) -> BrailleCanvas {
    let cellW = shapeBounds.size.width
    let cellH = shapeBounds.size.height
    let subW = SaturatingConversion.multiplying(cellW, 2)
    let subH = SaturatingConversion.multiplying(cellH, 4)
    let offset = CellPoint(
      x: SaturatingConversion.multiplying(visible.origin.x - shapeBounds.origin.x, 2),
      y: SaturatingConversion.multiplying(visible.origin.y - shapeBounds.origin.y, 4))
    var canvas = BrailleCanvas(width: visible.size.width, height: visible.size.height)
    if let probe = RasterWorkProbe.active() {
      var counters = RasterWorkCounters()
      counters.brailleCanvasCells = canvas.width * canvas.height
      probe.record(counters)
    }
    let sampleWindow = Rect(
      origin: Point(x: Double(offset.x), y: Double(offset.y)),
      size: Size(width: Double(canvas.subpixelWidth), height: Double(canvas.subpixelHeight)))

    // A dash or a trim keeps part of the outline. The stroke is rasterized as
    // it always was, and the mask then clears the lit subpixels it turns off,
    // so a solid stroke is untouched. Each branch records its ordered outline
    // only when there is a mask to apply.
    let mask = stroke ? strokeStyle.map { StrokeMask($0) } : nil
    let needsOutline = mask.map { !$0.isSolid } ?? false
    let aspectRatio = environment.cellPixelMetrics.aspectRatio
    var outline: SampledStrokeTrack?

    switch geometry {
    case .circle, .ellipse, .capsule:
      guard
        let curve = BrailleCurve(
          geometry, size: shapeBounds.size, metrics: environment.cellPixelMetrics)
      else { return canvas }
      if !stroke {
        curve.fill(into: &canvas, offset: offset)
      } else if let otherCap = curve.otherCap {
        strokeCapsule(curve, otherCap: otherCap, into: &canvas, offset: offset)
        if needsOutline {
          outline = .capsule(
            subpixelWidth: subW, subpixelHeight: subH,
            isHorizontal: curve.horizontal, radiusX: curve.rx, radiusY: curve.ry,
            aspectRatio: aspectRatio, samplingWindow: sampleWindow)
        }
      } else {
        canvas.strokeShapeEllipse(
          centerX: curve.center.x - offset.x, centerY: curve.center.y - offset.y,
          radiusX: curve.rx, radiusY: curve.ry)
        if needsOutline {
          outline = .ellipse(
            centerX: curve.center.x, centerY: curve.center.y,
            radiusX: curve.rx, radiusY: curve.ry, aspectRatio: aspectRatio,
            samplingWindow: sampleWindow)
        }
      }
    case .path(let boxed, let rule):
      if stroke {
        if strokeBorder {
          strokeBorderPath(
            boxed.path, rule: rule, subW: subW, subH: subH, offset: offset, into: &canvas)
        } else {
          strokePath(boxed.path, subW: subW, subH: subH, offset: offset, into: &canvas)
        }
        if needsOutline {
          outline = .path(
            boxed.path, subpixelWidth: subW, subpixelHeight: subH, aspectRatio: aspectRatio,
            samplingWindow: sampleWindow)
        }
      } else {
        fillPath(boxed.path, rule: rule, subW: subW, subH: subH, offset: offset, into: &canvas)
      }
    case .rectangle, .roundedRectangle, .trimmed:
      // Not reachable: the caller dispatches these to the cell-aligned
      // paint path.  We still need the case for exhaustiveness.
      return canvas
    }

    if let mask, let outline {
      outline.apply(mask, to: &canvas, offset: offset)
    }

    return canvas
  }

  /// Only the outward half of each cap belongs to the outline.
  private func strokeCapsule(
    _ curve: BrailleCurve, otherCap: CellPoint, into canvas: inout BrailleCanvas, offset: CellPoint
  ) {
    let x = curve.center.x - offset.x
    let y = curve.center.y - offset.y
    let endX = SaturatingConversion.subtracting(otherCap.x, offset.x)
    let endY = SaturatingConversion.subtracting(otherCap.y, offset.y)
    let rx = curve.rx
    let ry = curve.ry
    strokeEllipseSegment(
      into: &canvas, centerX: x, centerY: y, radiusX: rx, radiusY: ry
    ) { px, py in curve.horizontal ? px <= x : py <= y }
    strokeEllipseSegment(
      into: &canvas, centerX: endX, centerY: endY, radiusX: rx, radiusY: ry
    ) { px, py in curve.horizontal ? px >= endX : py >= endY }
    if curve.horizontal, endX > x {
      canvas.line(from: (x, y - ry), to: (endX, y - ry))
      canvas.line(from: (x, y + ry), to: (endX, y + ry))
    } else if !curve.horizontal, endY > y {
      canvas.line(from: (x - rx, y), to: (x - rx, endY))
      canvas.line(from: (x + rx, y), to: (x + rx, endY))
    }
  }

  private func strokeEllipseSegment(
    into canvas: inout BrailleCanvas,
    centerX: Int,
    centerY: Int,
    radiusX: Int,
    radiusY: Int,
    include: (Int, Int) -> Bool
  ) {
    var ellipse = BrailleCanvas(width: canvas.width, height: canvas.height)
    ellipse.strokeShapeEllipse(
      centerX: centerX, centerY: centerY, radiusX: radiusX, radiusY: radiusY)

    for y in 0..<ellipse.subpixelHeight {
      for x in 0..<ellipse.subpixelWidth where include(x, y) {
        guard brailleCanvasPixelIsLit(ellipse, x: x, y: y) else {
          continue
        }
        canvas.setPixel(x: x, y: y)
      }
    }
  }

  private func brailleCanvasPixelIsLit(_ canvas: BrailleCanvas, x: Int, y: Int) -> Bool {
    canvas.cell(x: x / 2, y: y / 4).contains(x: x % 2, y: y % 4)
  }

  internal func tintCell(
    atX x: Int,
    y: Int,
    with overlay: Color,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = []
  ) {
    // See `write(_:...dirtyRows:)` — the incremental exact-set clamp (F125).
    // Tinting reads the destination cell, so re-tinting an un-cleared row
    // is the canonical drift.
    if let dirtyRows, !dirtyRows.contains(y) {
      return
    }
    if let clip {
      guard
        x >= clip.origin.x,
        x < clip.maxX,
        y >= clip.origin.y,
        y < clip.maxY
      else {
        return
      }
    }
    guard y >= 0, y < cells.count, x >= 0, x < cells[y].count else {
      return
    }
    var cell = cells[y][x]
    let underlay = cell.attributes
    let memo = paintLayerRecorder?.attributeMemo
    if let remembered = memo?.tint(underlay: underlay, color: overlay) {
      cell.attributes = remembered
    } else {
      // A tint is a pure function of the cell's attributes and the colour, so
      // a row tinted over one underlay shares one result.
      let tinted = RasterCellAttributes.make(
        style: (underlay?.style ?? .init()).tinted(with: overlay),
        hyperlink: underlay?.hyperlink
      )
      memo?.recordTint(underlay: underlay, color: overlay, result: tinted)
      cell.attributes = tinted
    }
    cells[y][x] = cell
    paintLayerRecorder?.cellCapture?.mark(x: x, y: y, width: max(1, cell.spanWidth))
    paintLayerRecorder?.appendCellFragment(
      from: cells,
      x: x,
      y: y,
      width: max(1, cell.spanWidth),
      effects: paintEffects
    )
  }

}

extension BrailleCell {
  /// Project each pair of vertical samples onto a quadrant. Keeping either
  /// sample preserves thin edges and the exact set of cells occupied by a fill.
  var solidFillGlyph: Character {
    if mask == .max { return "█" }
    var quadrants: UInt16 = 0
    if mask & 0x03 != 0 { quadrants |= 1 }  // upper left: dots 1 and 2
    if mask & 0x18 != 0 { quadrants |= 2 }  // upper right: dots 4 and 5
    if mask & 0x44 != 0 { quadrants |= 4 }  // lower left: dots 3 and 7
    if mask & 0xA0 != 0 { quadrants |= 8 }  // lower right: dots 6 and 8
    return CanvasGridBuffer.quadrantGlyph(quadrants)
  }
}

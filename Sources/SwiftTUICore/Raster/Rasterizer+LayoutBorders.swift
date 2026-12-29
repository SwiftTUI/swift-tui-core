extension Rasterizer {
  /// Paints the selected sides of a view's border over the existing surface.
  ///
  /// For `.outset` placement the frame grew by the border's width and the
  /// glyphs are written into those reserved outer cells without touching the
  /// child's interior. For `.inset` placement no cells were reserved and the
  /// glyphs overdraw the view's outermost rows and columns.
  ///
  /// A border, a rectangle stroke and a rule share one track and ink writer.
  internal func drawLayoutBorder(
    in outer: CellRect,
    stroke: StrokeStyle,
    foreground: AnyShapeStyle,
    sides: Edge.Set,
    environment: StyleEnvironmentSnapshot,
    cells: inout [[RasterCell]],
    clip: CellRect?,
    blendMode: BlendMode? = nil,
    dirtyRows: Set<Int>? = nil,
    paintLayerRecorder: RasterPaintLayerRecorder? = nil,
    paintEffects: [DrawEffect] = [],
    lineArms: LineArmsTable? = nil
  ) {
    guard outer.size.width > 0, outer.size.height > 0 else {
      return
    }

    // A set with no glyphs reserves no cells and draws nothing. These widths
    // match the insets reserved by `LayoutEngine.borderEdgeCells(set:sides:)`.
    let stroke = stroke.forHost(environment.glyphTier)
    let set = stroke.borderSet
    let drawsTop = sides.contains(.top) && set.topDisplayWidth > 0
    let drawsBottom = sides.contains(.bottom) && set.bottomDisplayWidth > 0
    let drawsLeft = sides.contains(.leading) && set.leftDisplayWidth > 0
    let drawsRight = sides.contains(.trailing) && set.rightDisplayWidth > 0
    guard drawsTop || drawsBottom || drawsLeft || drawsRight else {
      return
    }
    var drawnSides: Edge.Set = []
    if drawsTop { drawnSides.insert(.top) }
    if drawsBottom { drawnSides.insert(.bottom) }
    if drawsLeft { drawnSides.insert(.leading) }
    if drawsRight { drawnSides.insert(.trailing) }

    let foregroundMode = resolvedColorMode(
      from: foreground, environment: environment, bounds: outer)
    if case .constant(nil) = foregroundMode { return }

    func paintGlyph(_ glyph: Character, side: BorderSide, localX: Int, localY: Int) {
      var x = outer.origin.x + localX
      let y = outer.origin.y + localY
      let glyphWidth = max(1, cellWidth(of: glyph))
      if side == .right { x -= glyphWidth - 1 }
      // A horizontal edge tiles whole glyphs; never start inside the prior span.
      if side == .top || side == .bottom,
        localX > 0, localX < outer.size.width - 1,
        (localX - (drawsLeft ? set.leftDisplayWidth : 0)) % glyphWidth != 0
      {
        return
      }
      writeStrokeGlyph(
        glyph,
        width: glyphWidth,
        reversed: set.reverses(
          side: side, x: localX, y: localY, size: outer.size, sides: drawnSides),
        foregroundColorMode: foregroundMode,
        environment: environment,
        bounds: outer,
        x: x,
        y: y,
        cells: &cells,
        clip: clip,
        blendMode: blendMode,
        dirtyRows: dirtyRows,
        paintLayerRecorder: paintLayerRecorder,
        paintEffects: paintEffects
      )
    }

    // A rule collapses a one-cell-thick rectangle to an open line. A layout
    // border still owns its explicitly selected orthogonal end edges. Resolve
    // those edges as points when neither overlapping long edge is requested.
    if outer.size.height == 1, !drawsTop, !drawsBottom {
      let mask = StrokeMask(stroke)
      if mask.isOn(at: 0, trackLength: Double(outer.size.width)) {
        if drawsLeft {
          paintGlyph(set.left, side: .left, localX: 0, localY: 0)
        }
        if drawsRight {
          paintGlyph(set.right, side: .right, localX: outer.size.width - 1, localY: 0)
        }
      }
      return
    }
    if outer.size.width == 1, !drawsLeft, !drawsRight {
      let mask = StrokeMask(stroke)
      if mask.isOn(at: 0, trackLength: Double(outer.size.height)) {
        if drawsTop {
          paintGlyph(set.top, side: .top, localX: 0, localY: 0)
        }
        if drawsBottom {
          paintGlyph(set.bottom, side: .bottom, localX: 0, localY: outer.size.height - 1)
        }
      }
      return
    }

    let track = RectangleStrokeTrack(
      width: outer.size.width,
      height: outer.size.height,
      aspectRatio: environment.cellPixelMetrics.aspectRatio
    )
    track.forEachInk(
      pen: StrokePen(borderSet: set, roundsCorners: stroke.lineJoin == .round),
      sides: drawnSides,
      mask: StrokeMask(stroke),
      rows: dirtyRows.map { dirtyRows in { dirtyRows.contains(outer.origin.y + $0) } },
      within: strokeWindow(for: outer, cells: cells, clip: clip)
    ) { ink in
      let cell = ink.cell
      let glyph = mergedGlyph(
        ink, atX: outer.origin.x + cell.x, y: outer.origin.y + cell.y,
        cells: cells, clip: clip, dirtyRows: dirtyRows, lineArms: lineArms)
      paintGlyph(
        glyph, side: track.paintSide(for: cell, sides: drawnSides),
        localX: cell.x, localY: cell.y)
    }
  }
}

extension BorderSet {
  func reverses(side: BorderSide, x: Int, y: Int, size: CellSize, sides: Edge.Set) -> Bool {
    guard !reversed.isEmpty else { return false }
    if size.width > 1, size.height > 1 {
      let leading = x == 0 && sides.contains(.leading)
      let trailing = x == size.width - 1 && sides.contains(.trailing)
      if y == 0 && sides.contains(.top) {
        if leading { return reversed.contains(.topLeading) }
        if trailing { return reversed.contains(.topTrailing) }
      }
      if y == size.height - 1 && sides.contains(.bottom) {
        if leading { return reversed.contains(.bottomLeading) }
        if trailing { return reversed.contains(.bottomTrailing) }
      }
    }
    switch side {
    case .top: return reversed.contains(.top)
    case .right: return reversed.contains(.right)
    case .bottom: return reversed.contains(.bottom)
    case .left: return reversed.contains(.left)
    }
  }
}

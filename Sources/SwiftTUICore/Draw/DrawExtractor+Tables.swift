extension DrawExtractor {
  func tableCommands(
    for payload: TablePayload,
    in bounds: CellRect,
    hostsCommittedItems: Bool = false,
    columnWidths: [Int]? = nil,
    placedLayout: TableVisibleLayout? = nil,
    differentiateWithoutColor: Bool = false,
    effectiveOpacity: Double = 1
  ) -> [DrawCommand] {
    guard bounds.size.width > 0, bounds.size.height > 0 else {
      return []
    }

    // The ancestor opacity cascade applies at emission: segment styles are
    // baked into the (possibly placed) layout product with the payload's own
    // chrome factor already folded in, so the inherited factor multiplies on
    // top.
    func fadedText(_ style: TextStyle) -> TextStyle {
      guard effectiveOpacity != 1 else {
        return style
      }
      var faded = style
      faded.opacity = faded.opacity * effectiveOpacity
      return faded
    }
    func fadedShape(_ style: AnyShapeStyle) -> AnyShapeStyle {
      effectiveOpacity == 1 ? style : style.opacity(effectiveOpacity)
    }

    var commands: [DrawCommand] = []
    if let backgroundStyle = payload.backgroundStyle {
      commands.append(
        .fill(
          bounds: bounds,
          geometry: .rectangle,
          insetAmount: 0,
          style: fadedShape(backgroundStyle),
          mode: .full
        )
      )
    }

    // The placed product when there is one — that is what keeps a tall row's
    // borders on the same cells as its content. The recompute stays for
    // payload-only callers, whose rows are all one cell tall.
    let layout =
      placedLayout
      ?? CollectionVisibleLayout.visibleTableLayout(
        for: payload,
        in: bounds,
        columnWidths: columnWidths
      )
    let contentBounds = layout.contentBounds
    let lines = layout.lines

    for line in lines {
      var lineBounds = CellRect(
        origin: .init(
          x: contentBounds.origin.x,
          y: SaturatingConversion.adding(contentBounds.origin.y, line.yOffset)),
        size: .init(width: contentBounds.size.width, height: max(1, line.height))
      )
      if let clip = layout.bodyClip, line.role == .row {
        guard let visible = lineBounds.intersection(clip) else { continue }
        lineBounds = visible
      }

      if let backgroundStyle = line.backgroundStyle {
        commands.append(
          .fill(
            bounds: lineBounds,
            geometry: .rectangle,
            insetAmount: 0,
            style: fadedShape(backgroundStyle),
            mode: .full
          )
        )
      }

      var segments: [TableDisplaySegment]
      if hostsCommittedItems, line.role == .row, line.segments.count >= 2 {
        // Keep the row's outer border behind committed cell nodes. Column
        // separators are drawn between the hosted cell frames below.
        let borderStyle = TextStyle(
          foregroundStyle: payload.borderStyle ?? payload.style.borderStyle
            ?? .semantic(.separator),
          opacity: payload.opacity
        )
        let widths = layout.widths
        segments = CollectionVisibleLayout.rowSegments(
          cells: widths.map { width in
            .init(content: String(repeating: " ", count: width), style: .init())
          },
          borderStyle: borderStyle,
          glyphs: payload.style.borderGlyphs
        )
      } else {
        segments = line.segments
      }

      // The first column already has a cell of leading padding, outside
      // the hosted content. Keep selection and keyboard position distinct,
      // including a cursor on an unselected row of a multi-selection table.
      if differentiateWithoutColor, payload.showsSelectionMarker, let row = line.rowIndex,
        segments.indices.contains(1), segments[1].content.first == " "
      {
        let active = row == payload.selectedRowIndex
        if active || line.isSelectedRow {
          let glyphs = payload.chromeGlyphs
          let marker =
            active
            ? (line.isSelectedRow ? glyphs.tableActiveMember : glyphs.selectionCursor)
            : glyphs.tableMember
          segments[1].content = String(marker) + segments[1].content.dropFirst()
          if hostsCommittedItems {
            segments[1].style.foregroundStyle = payload.selectedRowMarkerStyle
          }
        }
      }

      // A hosted row may span multiple cells. The table owns its background
      // and marker. The committed child paints the interior.
      let cellCount = hostsCommittedItems && line.role == .row ? lineBounds.size.height : 1
      // A table clips its commands to its bounds, and no surface has a row
      // past the raster's per-axis cap, so only rows inside both can be
      // painted. A row measured at an extreme height (STUI-1333) would
      // otherwise emit a border per cell of its `Int.max` extent; every
      // paintable row is emitted as before.
      let paintableTop = max(bounds.origin.y, 0)
      let paintableBottom = max(paintableTop, min(bounds.maxY, Rasterizer.maximumSurfaceExtent))
      let reachableCells = (0..<max(1, cellCount)).clamped(
        to: SaturatingConversion.subtracting(
          paintableTop, lineBounds.origin.y)..<SaturatingConversion.subtracting(
            paintableBottom, lineBounds.origin.y))
      for cellOffset in reachableCells {
        var cursorX = lineBounds.origin.x
        let lineMaxX = lineBounds.maxX

        for (index, segment) in segments.enumerated() {
          // Even slots reserve the outline or column gap. All strokes are
          // painted together after the backgrounds and text.
          if index.isMultiple(of: 2) {
            cursorX = SaturatingConversion.adding(cursorX, segment.content.isEmpty ? 0 : 1)
            continue
          }
          let segmentWidth = layoutText(for: segment.content, width: nil).size.width
          guard segmentWidth > 0 else {
            continue
          }
          if cursorX >= lineMaxX {
            break
          }

          let visibleWidth = min(segmentWidth, lineMaxX - cursorX)
          guard visibleWidth > 0 else {
            continue
          }

          commands.append(
            .text(
              bounds: .init(
                origin: .init(x: cursorX, y: lineBounds.origin.y + cellOffset),
                size: .init(width: visibleWidth, height: 1)
              ),
              content: segment.content,
              style: fadedText(segment.style),
              lineLimit: 1,
              truncationMode: .tail,
              wrappingStrategy: .wordBoundary
            )
          )
          cursorX += segmentWidth
        }
      }
    }

    let strokePaint = payload.borderStyle ?? payload.style.borderStyle ?? .semantic(.separator)
    commands += tableStrokes(
      layout: layout, glyphs: payload.style.borderGlyphs,
      paint: fadedShape(strokePaint.opacity(payload.opacity)))
    return commands
  }

  /// The same rule and rectangle commands used by Divider and border.
  /// No junction glyph is stored in the table's layout or style.
  private func tableStrokes(
    layout: TableVisibleLayout, glyphs: TableBorderGlyphs, paint: AnyShapeStyle
  ) -> [DrawCommand] {
    let clip = layout.contentBounds
    let width = borderedTableLineWidth(widths: layout.widths, glyphs: glyphs)
    let height = layout.totalContentHeight
    guard height > 0, width > 0, !layout.lines.isEmpty else { return [] }
    let frame = CellRect(origin: clip.origin, size: .init(width: width, height: height))
    var commands: [DrawCommand] = []
    func append(_ command: DrawCommand) {
      commands.append(.clip(bounds: clip, child: command))
    }
    func frameStroke(_ pen: BorderSet, height: Int, sides: Edge.Set) {
      guard pen != .none, glyphs.outline != .none else { return }
      append(
        .border(
          bounds: .init(origin: frame.origin, size: .init(width: width, height: height)),
          stroke: .init(borderSet: pen), foreground: paint, sides: sides))
    }
    func columnStrokes(_ pen: BorderSet, height: Int) {
      guard pen != .none, glyphs.columns != .none else { return }
      var x = SaturatingConversion.adding(frame.origin.x, glyphs.outlineWidth)
      for cellWidth in layout.widths.dropLast() {
        x = SaturatingConversion.adding(x, cellWidth + 2)
        guard x < clip.maxX else { break }
        let column = CellRect(
          origin: .init(x: x, y: frame.origin.y),
          size: .init(width: 1, height: height))
        append(
          .rule(
            bounds: column, style: paint, strokeStyle: .init(borderSet: pen), stackAxis: .horizontal
          ))
        x = SaturatingConversion.adding(x, 1)
      }
    }

    let closed = layout.lines.contains { $0.role == .bottomBorder }
    frameStroke(glyphs.outline, height: height, sides: closed ? .all : [.leading, .top, .trailing])
    columnStrokes(glyphs.columns, height: height)
    for line in layout.lines where line.role == .headerSeparator || line.role == .rowSeparator {
      let header = line.role == .headerSeparator
      if header, let pen = glyphs.headerFrame {
        let upper = SaturatingConversion.adding(line.yOffset, 1)
        frameStroke(pen, height: upper, sides: [.leading, .top, .trailing])
        columnStrokes(pen, height: upper)
      }
      let row = CellRect(
        origin: .init(
          x: frame.origin.x, y: SaturatingConversion.adding(frame.origin.y, line.yOffset)),
        size: .init(width: width, height: 1))
      let pen = header ? glyphs.headerRule : glyphs.rowRule
      append(
        .rule(bounds: row, style: paint, strokeStyle: .init(borderSet: pen), stackAxis: .vertical))
    }
    return commands
  }
}

extension CollectionVisibleLayout {
  static func overflowIndicatorLine(
    widths: [Int],
    payload: TablePayload,
    symbol: String
  ) -> TableDisplayLine {
    let glyphs = payload.style.borderGlyphs
    let borderStyle = TextStyle(
      foregroundStyle: payload.borderStyle ?? .semantic(.separator),
      opacity: payload.opacity
    )
    var textStyle = TextStyle(
      foregroundStyle: payload.foregroundStyle ?? .semantic(.foreground)
    )
    textStyle.opacity *= payload.opacity

    return .init(
      segments: rowSegments(
        cells: widths.enumerated().map { index, width in
          TableDisplaySegment(
            content: renderTableCell(
              symbol,
              width: width,
              alignment: payload.columns[index].alignment
            ),
            style: textStyle
          )
        },
        borderStyle: borderStyle,
        glyphs: glyphs
      ),
      backgroundStyle: nil,
      role: .overflow,
      isSelectedRow: false,
      rowIndex: nil
    )
  }

  static func resolvedTableRowTextStyle(
    row: TableRowPayload,
    payload: TablePayload,
    isSelected: Bool
  ) -> TextStyle {
    var style = row.style
    if let rowForegroundStyle = row.rowForegroundStyle {
      style.foregroundStyle = rowForegroundStyle
    } else if style.foregroundStyle == nil {
      style.foregroundStyle = payload.foregroundStyle ?? .semantic(.foreground)
    }
    if isSelected, let selectedForegroundStyle = payload.selectedRowForegroundStyle {
      style.foregroundStyle = selectedForegroundStyle
    }
    style.opacity *= payload.opacity
    return style
  }

  static func resolvedTableCellTextStyle(
    cell: TableCellPayload,
    rowStyle: TextStyle,
    payload: TablePayload,
    isSelected: Bool
  ) -> TextStyle {
    var style = TextStyle()
    style.baseStyle = rowStyle.baseStyle.merging(cell.style.baseStyle)
    if isSelected, let selectedForegroundStyle = payload.selectedRowForegroundStyle {
      style.foregroundStyle = selectedForegroundStyle
    }
    return style
  }

  static func rowSegments(
    cells: [TableDisplaySegment],
    borderStyle: TextStyle,
    glyphs: TableBorderGlyphs
  ) -> [TableDisplaySegment] {
    var segments: [TableDisplaySegment] = [
      .init(content: glyphs.outlineWidth == 0 ? "" : " ", style: borderStyle)
    ]
    for (index, cell) in cells.enumerated() {
      segments.append(
        .init(
          content: " \(cell.content) ",
          style: cell.style
        )
      )
      if index < cells.count - 1 {
        segments.append(
          .init(content: " ", style: borderStyle)
        )
      }
    }

    segments.append(
      .init(content: glyphs.outlineWidth == 0 ? "" : " ", style: borderStyle)
    )
    return segments
  }
}

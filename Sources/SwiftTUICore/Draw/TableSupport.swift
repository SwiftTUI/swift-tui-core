package func measureTableColumnWidths(
  columns: [TableColumnPayload],
  rows: [TableRowPayload]
) -> [Int] {
  columns.enumerated().map { index, column in
    if let width = column.width {
      return min(max(1, width), maximumTableColumnWidth)
    }

    let titleWidth = layoutText(for: column.title, width: nil).size.width
    let rowWidth = rows.reduce(0) { partial, row in
      let cell = index < row.cells.count ? row.cells[index].text : ""
      return max(partial, layoutText(for: cell, width: nil).size.width)
    }
    return min(maximumTableColumnWidth, max(1, max(titleWidth, rowWidth)))
  }
}

package func borderedTableLineWidth(
  widths: [Int],
  glyphs: TableBorderGlyphs
) -> Int {
  guard !widths.isEmpty else {
    return 0
  }

  return SaturatingConversion.sum([
    SaturatingConversion.sum(widths), widths.count * 2, widths.count - 1,
    glyphs.outlineWidth * 2,
  ])
}

package func renderTableCell(
  _ content: String,
  width: Int,
  alignment: TableCellAlignment,
  truncationMode: TextTruncationMode = .tail
) -> String {
  let resolvedWidth = max(1, width)
  var laidOutLine = layoutText(
    for: content,
    width: resolvedWidth,
    lineLimit: 1,
    truncationMode: truncationMode,
    wrappingStrategy: .wordBoundary
  ).lines[0]
  // A single grapheme can exceed the column without creating a second line.
  // Enforce the cell budget before padding or emitting the next separator.
  if laidOutLine.cellWidth > resolvedWidth {
    laidOutLine = truncating(
      laidOutLine, to: resolvedWidth,
      mode: truncationMode, forceIndicator: true)
  }
  let line = laidOutLine.text
  let usedWidth = laidOutLine.cellWidth
  let remaining = max(0, resolvedWidth - usedWidth)

  switch alignment {
  case .trailing:
    return String(repeating: " ", count: remaining) + line
  case .center:
    let leading = remaining / 2
    let trailing = remaining - leading
    return String(repeating: " ", count: leading)
      + line
      + String(repeating: " ", count: trailing)
  case .leading:
    return line + String(repeating: " ", count: remaining)
  }
}

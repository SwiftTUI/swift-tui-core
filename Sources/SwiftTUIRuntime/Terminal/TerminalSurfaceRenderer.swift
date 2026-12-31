import SwiftTUICore

/// Renders a raster surface into terminal text for a specific capability
/// profile.
///
/// This is the terminal output boundary.
/// It adapts glyphs, style, color, and hyperlink support for the selected profile.
/// It also sanitizes authored text and OSC 8 link destinations.
/// Thus, raster content cannot add terminal control sequences to the output stream.
public struct TerminalSurfaceRenderer {
  public let capabilityProfile: TerminalCapabilityProfile
  let terminalBackgroundColor: Color?

  /// Creates a renderer for the supplied capability profile.
  public init(
    capabilityProfile: TerminalCapabilityProfile
  ) {
    self.init(
      capabilityProfile: capabilityProfile,
      terminalBackgroundColor: nil
    )
  }

  init(
    capabilityProfile: TerminalCapabilityProfile,
    terminalBackgroundColor: Color?
  ) {
    self.capabilityProfile = capabilityProfile
    self.terminalBackgroundColor = terminalBackgroundColor
  }

  /// Renders a full raster surface into terminal text.
  public func render(_ surface: RasterSurface) -> String {
    let rowStrings = (0..<max(0, surface.size.height)).map { index in
      let row = index < surface.cells.count ? surface.cells[index] : []
      return renderRow(Array(row.prefix(max(0, surface.size.width))))
    }
    // Pre-size: each row contributes its character count plus a \r\n separator.
    let estimatedSize = rowStrings.reduce(0) { $0 + $1.utf8.count + 2 }
    var result = ""
    result.reserveCapacity(estimatedSize)
    for (index, row) in rowStrings.enumerated() {
      if index > 0 {
        result += "\r\n"
      }
      result += row
    }
    return result
  }

  func renderRow(
    _ row: [RasterCell],
    terminalRow: Int? = nil,
    width: Int? = nil,
    preservingTrailingWhitespace: Bool = false
  ) -> String {
    var end = row.count
    if !preservingTrailingWhitespace {
      let textRenderer = cellTextRenderer
      while end > 0 {
        let cell = row[end - 1]
        if cell.isContinuation {
          end -= 1
          continue
        }
        if textRenderer.isTrimmableTrailingBlank(cell) {
          end -= 1
          continue
        }
        break
      }
    }

    return renderCells(
      in: row,
      terminalRow: terminalRow,
      from: 0,
      to: end,
      width: width
    )
  }

  /// The same trailing-blank policy as renderRow, with the footprint of the
  /// last complete glyph. An incomplete lead at the clipping edge cannot be
  /// sent because it could wrap into a row outside the reservation.
  func renderBoundedRow(_ row: [RasterCell], terminalRow: Int, limit: Int)
    -> (bytes: String, width: Int)
  {
    let textRenderer = cellTextRenderer
    var end = min(row.count, limit)
    while end > 0 {
      let cell = row[end - 1]
      let span = max(1, cell.spanWidth)
      if !cell.isContinuation, span <= limit - (end - 1),
        !textRenderer.isTrimmableTrailingBlank(cell)
      {
        let bytes = renderCells(
          in: row, terminalRow: terminalRow, from: 0, to: end, preservingTrailingWhitespace: true)
        return (bytes, end - 1 + span)
      }
      end -= 1
    }
    return ("", 0)
  }
}

extension TerminalSurfaceRenderer {
  private var damageRenderer: TerminalSurfaceDamageRenderer {
    TerminalSurfaceDamageRenderer(
      capabilityProfile: capabilityProfile,
      terminalBackgroundColor: terminalBackgroundColor
    )
  }

  private var cellTextRenderer: TerminalCellTextRenderer {
    TerminalCellTextRenderer(
      capabilityProfile: capabilityProfile,
      terminalBackgroundColor: terminalBackgroundColor
    )
  }

  private func renderCells(
    in row: [RasterCell],
    terminalRow: Int?,
    from start: Int,
    to end: Int,
    width: Int? = nil,
    preservingTrailingWhitespace: Bool = false
  ) -> String {
    if !preservingTrailingWhitespace {
      let textRenderer = cellTextRenderer
      var trimmedEnd = max(start, min(end, row.count))
      while trimmedEnd > start {
        let cell = TerminalSurfaceDamageRenderer.cell(at: trimmedEnd - 1, in: row)
        if cell.isContinuation {
          trimmedEnd -= 1
          continue
        }
        if textRenderer.isTrimmableTrailingBlank(cell) {
          trimmedEnd -= 1
          continue
        }
        break
      }
      return renderCells(
        in: row,
        terminalRow: terminalRow,
        from: start,
        to: trimmedEnd,
        width: width,
        preservingTrailingWhitespace: true
      )
    }

    // Reserve capacity: ~2 bytes per cell for characters, plus ~16 bytes
    // per style transition for escape sequences.  Overestimates slightly
    // but avoids repeated String reallocations.
    let cellCount = max(0, end - start)
    var result = ""
    result.reserveCapacity(cellCount * 3)
    let textRenderer = cellTextRenderer
    var state = TerminalCellTextRenderer.RenderState()
    let renderedWidth = textRenderer.appendRenderedCells(
      in: row, terminalRow: terminalRow,
      from: start,
      to: max(start, end),
      into: &result,
      state: &state
    )
    textRenderer.closeRenderState(&state, into: &result)

    if let width {
      result += String(repeating: " ", count: max(0, width - renderedWidth))
    }

    return result
  }

  func renderRowBatch(
    row: Int,
    currentRow: [RasterCell],
    spans: [Range<Int>]
  ) -> TerminalOutputPlan.RowBatch? {
    damageRenderer.renderRowBatch(
      row: row,
      currentRow: currentRow,
      spans: spans
    )
  }

  func diffSpans(
    previousRow: [RasterCell],
    currentRow: [RasterCell],
    width: Int,
    limitingTo candidateRanges: [Range<Int>]? = nil
  ) -> [Range<Int>] {
    damageRenderer.diffSpans(
      previousRow: previousRow,
      currentRow: currentRow,
      width: width,
      limitingTo: candidateRanges
    )
  }
}

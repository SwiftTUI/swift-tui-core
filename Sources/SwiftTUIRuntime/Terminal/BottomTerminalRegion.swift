#if !canImport(WASILibc)
  import SwiftTUICore
  import Synchronization

  /// Separate from AppLaunchError so adding a host policy doesn't change its cases.
  package struct TerminalPlacementError: Error, CustomStringConvertible {
    let window: WindowIdentifier
    let reason: String

    package var description: String {
      "Window \(window.rawValue) cannot use bottom terminal rows. \(reason)"
    }
  }

  extension TerminalPlacement {
    package func validate(window: WindowIdentifier, primary: Bool, reader: Bool) throws {
      guard let rows else { return }
      let region = BottomTerminalRegion(window: window, rows: rows)
      guard rows > 0 else { throw region.error("The row count must be positive.") }
      guard primary else { throw region.error("Only the primary window owns the terminal.") }
      if !reader {
        try region.validate(
          controller: PlatformTerminalController.make(), input: 0, output: 1,
          environment: currentProcessEnvironment())
      }
    }
  }

  /// A terminal resize can reflow the normal buffer even if the last size in a
  /// burst equals the first. Browser wakes must never retire the reservation.
  final class TerminalResizeCounter: Sendable {
    private let value = Mutex<UInt64>(0)
    var revision: UInt64 { value.withLock { $0 } }
    func advance() { value.withLock { $0 &+= 1 } }
  }

  extension HostMetricsProvider {
    /// Follow the reader even in text mode, when queued grid input must be rejected.
    var bottomRegionForInput: BottomTerminalRegion? {
      if let shared = self as? SharedSceneHost { return shared.terminal.bottomRegionForInput }
      if let reader = self as? TerminalReaderHost { return reader.terminal.bottomRegionForInput }
      return (self as? POSIXTerminalHost)?.bottomRegion
    }
  }

  /// The local offer, the shared scene and the physical device have distinct
  /// bounds. Only the device knows where the last physical row is.
  struct BottomTerminalGeometry: Equatable {
    var physical: CellSize
    var revision: UInt64
    var offer: CellSize
    var grid: CellSize
    var pixels: PixelSize?

    var top: Int { physical.height - offer.height }
    var origin: Int { physical.height - grid.height }

    func absolute(_ point: CellPoint) -> CellPoint? {
      guard point.x >= 0, point.x < grid.width, point.y >= 0, point.y < grid.height
      else { return nil }
      return CellPoint(x: point.x, y: point.y + origin)
    }

    func local(_ point: Point) -> Point? {
      let y = point.y - Double(origin)
      guard point.x >= 0, point.x < Double(grid.width), y >= 0, y < Double(grid.height)
      else { return nil }
      return Point(x: point.x, y: y)
    }

    func local(_ pointer: PointerLocation) -> PointerLocation? {
      guard let point = local(pointer.location) else { return nil }
      var copy = pointer
      copy.location = point
      copy.cell = point.containingCell
      return copy
    }

    func local(_ drop: DropContext) -> DropContext? {
      var copy = drop
      if let pointer = drop.pointer {
        guard let translated = local(pointer) else { return nil }
        copy.pointer = translated
      }
      if let point = drop.location {
        guard let translated = local(point) else { return nil }
        copy.location = translated
      }
      return copy
    }

    func cursor(_ row: Int) -> String {
      TerminalEscapeSequences.cursor(to: CellPoint(x: 0, y: row))
    }

    var reservation: String {
      cursor(physical.height - 1) + String(repeating: "\r\n", count: offer.height)
    }

    var clear: String {
      var output = TerminalEscapeSequences.resetStyle
      for row in top..<physical.height {
        output += cursor(row) + TerminalEscapeSequences.eraseToEndOfLine
      }
      return output + cursor(top)
    }

    func drawing(_ surface: RasterSurface, renderer: TerminalSurfaceRenderer) -> String {
      var output = TerminalEscapeSequences.hideCursor + TerminalEscapeSequences.resetStyle
      for row in top..<physical.height {
        output += cursor(row) + TerminalEscapeSequences.eraseToEndOfLine
        let y = row - origin
        guard y >= 0, y < surface.size.height, y < surface.cells.count else { continue }
        let cells = surface.cells[y]
        var end = min(grid.width, surface.size.width, cells.count)
        // Never send the lead cell of a glyph cut by the right edge.
        while end > 0 && cells[end - 1].isContinuation { end -= 1 }
        if end > 0 && cells[end - 1].spanWidth > min(grid.width, surface.size.width) - (end - 1) {
          end -= 1
        }
        output += renderer.renderRow(Array(cells.prefix(end)), terminalRow: row)
      }
      return output
    }
  }

  /// A single synchronous, deadline-bounded write commits a small grid and
  /// its cursor together. There is no queued absolute output to outlive a resize.
  final class BottomTerminalRegion {
    let window: WindowIdentifier
    private let rows: Int
    var requestedRows: Int { rows }
    let resizes = TerminalResizeCounter()
    private(set) var geometry: BottomTerminalGeometry?
    private(set) var generation: UInt64 = 0
    private(set) var presented: UInt64?
    private(set) var ownsRows = false
    var frameCursor: CellPoint?
    var rendering: UInt64?
    private var needsFreshLine = false

    init(window: WindowIdentifier, rows: Int) {
      self.window = window
      self.rows = rows
    }

    func error(_ reason: String) -> TerminalPlacementError {
      TerminalPlacementError(window: window, reason: reason)
    }

    func validate(
      controller: any TerminalControlling, input: Int32, output: Int32,
      environment: [String: String]
    ) throws {
      #if os(macOS) || os(Linux)
        guard controller.isATTY(input), controller.isATTY(output) else {
          throw error("Standard input and output must be interactive terminals.")
        }
        let term = environment["TERM"]?.lowercased() ?? ""
        guard
          TerminalFamily.resolve(term) != nil || ["linux", "vt100", "vt220", "ansi"].contains(term)
        else { throw error("TERM must identify a terminal with absolute cursor addressing.") }
        guard measure(controller: controller, output: output) != nil else {
          throw error("The terminal must report positive dimensions.")
        }
      #else
        throw error("Bottom placement requires macOS or Linux.")
      #endif
    }

    /// Never infer ownership from the full-screen fallback or a capped height.
    @discardableResult
    func measure(controller: any TerminalControlling, output: Int32) -> BottomTerminalGeometry? {
      let revision = resizes.revision
      // recovery-ok: an unavailable measurement explicitly revokes drawing and input.
      guard let physical = try? controller.measuredWindowSize(of: output),
        var offer = POSIXTerminalHost.boundedSize(physical), rows > 0
      else {
        reset()
        return nil
      }
      offer.height = min(offer.height, rows)
      if geometry?.physical != physical || geometry?.revision != revision {
        reset()
        geometry = BottomTerminalGeometry(
          physical: physical, revision: revision, offer: offer, grid: offer)
      }
      return geometry
    }

    func setGrid(_ size: CellSize, pixels: PixelSize?) {
      guard var current = geometry else { return }
      current.grid = CellSize(
        width: max(0, min(size.width, current.offer.width)),
        height: max(0, min(size.height, current.offer.height)))
      current.pixels = pixels
      if geometry != current {
        geometry = current
        invalidate()
      }
    }

    func reset() {
      geometry = nil
      ownsRows = false
      invalidate()
    }

    func invalidate() {
      generation &+= 1
      presented = nil
    }

    func ownedGeometry(controller: any TerminalControlling, output: Int32)
      -> BottomTerminalGeometry?
    {
      guard let current = measure(controller: controller, output: output), ownsRows else {
        return nil
      }
      return current
    }

    func release(controller: any TerminalControlling, output: Int32) -> String {
      defer {
        reset()
        needsFreshLine = false
      }
      let previouslyOwned = ownsRows
      if let current = ownedGeometry(controller: controller, output: output) {
        return current.clear
      }
      guard previouslyOwned || needsFreshLine else { return "" }
      return (geometry.map { $0.cursor($0.physical.height - 1) } ?? "") + "\r\n"
    }

    func present(
      _ surface: RasterSurface, renderer: TerminalSurfaceRenderer,
      controller: any TerminalControlling, output: Int32
    ) throws -> HostOutputMetrics {
      guard let current = measure(controller: controller, output: output),
        rendering == nil || rendering == generation
      else { return .init() }
      var bytes = ownsRows ? "" : current.reservation
      bytes += current.drawing(surface, renderer: renderer)
      bytes += TerminalEscapeSequences.cursorFocus(to: frameCursor.flatMap(current.absolute))
      // Rasterization and text conversion can straddle a window change.
      guard measure(controller: controller, output: output) == current else { return .init() }
      needsFreshLine = true
      do {
        try controller.write(
          bytes, to: output, budget: TerminalWriteBudget(deadline: .now + .milliseconds(250)))
      } catch {
        reset()
        throw error
      }
      guard measure(controller: controller, output: output) == current else { return .init() }
      ownsRows = true
      presented = generation
      return HostOutputMetrics(
        bytesWritten: bytes.utf8.count, linesTouched: current.offer.height,
        cellsChanged: current.offer.width * current.offer.height, strategy: .fullRepaint)
    }

    func admitted(_ stamp: UInt64?) -> BottomTerminalGeometry? {
      guard stamp == generation, presented == generation, geometry?.revision == resizes.revision
      else { return nil }
      return geometry
    }
  }
#endif

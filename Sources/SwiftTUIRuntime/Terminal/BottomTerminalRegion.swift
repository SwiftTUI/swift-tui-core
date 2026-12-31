#if !canImport(WASILibc)
  import SwiftTUICore
  import Synchronization

  /// Separate from AppLaunchError so adding a host policy doesn't change its cases.
  package struct TerminalPlacementError: Error, CustomStringConvertible {
    let window: WindowIdentifier
    let isInline: Bool
    let reason: String

    package var description: String {
      let placement = isInline ? "inline" : "bottom"
      return "Window \(window.rawValue) cannot use \(placement) terminal rows. \(reason)"
    }
  }

  extension TerminalPlacement {
    package func validate(window: WindowIdentifier, primary: Bool, reader: Bool) throws {
      guard let rows else { return }
      let region = BottomTerminalRegion(window: window, rows: rows, isInline: isInline)
      guard rows > 0 else { throw region.error("The row count must be positive.") }
      guard primary else { throw region.error("Only the primary window owns the terminal.") }
      if !reader {
        try region.validate(
          controller: PlatformTerminalController.make(), input: 0, output: 1,
          environment: currentProcessEnvironment())
      }
    }

    /// A session has no source that reports every resize of the physical
    /// terminal, so it cannot prove which rows it still owns. It must not take
    /// the whole screen instead.
    func requireFullScreen(window: WindowIdentifier) throws {
      guard let rows else { return }
      throw BottomTerminalRegion(window: window, rows: rows, isInline: isInline)
        .error("A TerminalSession and App.run(on:) support only full-screen placement.")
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
    var isInline = false
    /// Zero-based row *before* scrolling. A partial last line inserts at H.
    /// No answer, or any physical reflow, needs a completely fresh reservation.
    var insertion: Int?

    var top: Int { min(insertion ?? physical.height, physical.height - offer.height) }
    var origin: Int { isInline ? top : physical.height - grid.height }
    var reservedRows: Range<Int> { top..<(top + offer.height) }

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
      let deficit = (insertion ?? physical.height) - top
      guard deficit > 0 else { return "" }
      return cursor(physical.height - 1) + String(repeating: "\r\n", count: deficit)
    }

    var clear: String {
      var output = TerminalEscapeSequences.resetStyle
      for row in reservedRows {
        output += cursor(row) + TerminalEscapeSequences.eraseToEndOfLine
      }
      return output + cursor(top)
    }

    /// A final CUP clears pending wrap even after a wide glyph in the last
    /// column. Hidden cursors have a known position too.
    func focus(_ point: CellPoint?) -> (bytes: String, cursor: TerminalRegionFrame.Cursor) {
      if let point, let physicalPoint = absolute(point) {
        return (
          TerminalEscapeSequences.cursorFocus(to: physicalPoint),
          .init(offset: point, visible: true)
        )
      }
      return (
        cursor(origin) + TerminalEscapeSequences.hideCursor, .init(offset: .zero, visible: false)
      )
    }

    func drawing(_ surface: RasterSurface, renderer: TerminalSurfaceRenderer)
      -> (bytes: String, widths: [Int])
    {
      var output = TerminalEscapeSequences.hideCursor + TerminalEscapeSequences.resetStyle
      var widths = Array(repeating: 0, count: offer.height)
      for row in reservedRows {
        output += cursor(row) + TerminalEscapeSequences.eraseToEndOfLine
        let y = row - origin
        guard y >= 0, y < grid.height, y < surface.size.height, y < surface.cells.count else {
          continue
        }
        let rendered = renderer.renderBoundedRow(
          surface.cells[y], terminalRow: row, limit: min(grid.width, surface.size.width))
        widths[row - top] = rendered.width
        output += rendered.bytes
      }
      return (output, widths)
    }
  }

  /// Evidence only. Neither cursor reports nor the last successful frame can
  /// confer write authority on coordinates that may now contain shell history.
  struct TerminalRegionFrame: Equatable {
    struct Cursor: Equatable {
      var offset: CellPoint
      let visible: Bool
    }

    enum Reservation: String {
      case bottom, inline, unknownOrigin, growth, shrinkage, reflow, roundTrip, uncertainWrite
    }

    let geometry: BottomTerminalGeometry
    let generation: UInt64
    let rowWidths: [Int]
    let reservation: Reservation
    var cursor: Cursor?
  }

  /// A single synchronous, deadline-bounded write commits a small grid and
  /// its cursor together. There is no queued absolute output to outlive a resize.
  final class BottomTerminalRegion {
    let window: WindowIdentifier
    let isInline: Bool
    private let rows: Int
    var requestedRows: Int { rows }
    let resizes = TerminalResizeCounter()
    let resize = TerminalResizeSchedule()
    private(set) var geometry: BottomTerminalGeometry?
    private(set) var lastValidOffer: CellSize?
    private(set) var committed: TerminalRegionFrame?
    private(set) var generation: UInt64 = 0
    private(set) var presented: UInt64?
    private(set) var ownsRows = false
    var frameCursor: CellPoint?
    var rendering: UInt64?
    private var needsFreshLine = false
    private var probedInsertion = false

    init(window: WindowIdentifier, rows: Int, isInline: Bool = false) {
      self.window = window
      self.rows = rows
      self.isInline = isInline
    }

    func error(_ reason: String) -> TerminalPlacementError {
      TerminalPlacementError(window: window, isInline: isInline, reason: reason)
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
        throw error("Use an interactive terminal on macOS or Linux.")
      #endif
    }

    /// Never infer ownership from the full-screen fallback or a capped height.
    @discardableResult
    func measure(controller: any TerminalControlling, output: Int32) -> BottomTerminalGeometry? {
      let revision = resizes.revision
      // recovery-ok: an unavailable measurement explicitly revokes drawing and input.
      let physical = try? controller.measuredWindowSize(of: output)
      resize.observe(physical: physical, revision: revision)
      guard let physical, var offer = POSIXTerminalHost.boundedSize(physical), rows > 0,
        resizes.revision == revision
      else {
        if geometry != nil { revokeGeometry() }
        return nil
      }
      offer.height = min(offer.height, rows)
      lastValidOffer = offer
      if geometry?.physical != physical || geometry?.revision != revision {
        revokeGeometry()
        geometry = BottomTerminalGeometry(
          physical: physical, revision: revision, offer: offer, grid: offer, isInline: isInline)
      }
      return geometry
    }

    // The query itself can move the cursor before a failed read or a cancelled launch.
    func beginInsertionProbe() {
      probedInsertion = true
    }

    /// Only entry into a new visual session can establish an inline origin.
    /// A subsequent CPR might identify an old caret above unowned rows.
    func locateInsertion(at point: CellPoint?, measured: BottomTerminalGeometry) {
      guard isInline, !needsFreshLine, measured == geometry, measured.revision == resizes.revision,
        let point, point.x >= 0, point.x < measured.physical.width,
        point.y >= 0, point.y < measured.physical.height
      else { return }
      // A one-column terminal cannot distinguish column one from pending wrap.
      let fresh = point.x == 0 && measured.physical.width > 1
      geometry?.insertion = point.y + (fresh ? 0 : 1)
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
      resize.cancel()
      lastValidOffer = nil
      needsFreshLine = false
      probedInsertion = false
      // Leave any acquired rendering token stale until the run loop captures
      // a new one. Only direct sinks that never acquired a token may omit it.
      frameCursor = nil
      forgetFrame()
    }

    /// A failed or unknown write can have moved the cursor and scrolled.
    func forgetFrame() {
      committed = nil
      revokeGeometry()
    }

    private func revokeGeometry() {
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
      defer { reset() }
      let previouslyOwned = ownsRows
      if let current = ownedGeometry(controller: controller, output: output) {
        let clear = current.clear
        // Formatting up to 1,024 absolute erases can straddle a resize.
        if ownedGeometry(controller: controller, output: output) == current { return clear }
      }
      if !needsFreshLine, let geometry, let insertion = geometry.insertion,
        insertion < geometry.physical.height
      {
        return geometry.cursor(insertion)
      }
      guard previouslyOwned || needsFreshLine || probedInsertion else { return "" }
      // With no valid size use a clamped downward move, never a stale CUP.
      return (geometry.map { $0.cursor($0.physical.height - 1) } ?? "\u{1B}[65535B") + "\r\n"
    }

    /// Direct cursor moves do not change visibility. A supplemental focus
    /// update does, and must leave the same evidence as a complete frame.
    enum Adjustment {
      case clear
      case move(CellPoint)
      case focus(CellPoint?)
    }

    func apply(_ adjustment: Adjustment, controller: any TerminalControlling, output: Int32)
      throws
    {
      guard let current = ownedGeometry(controller: controller, output: output) else { return }
      let bytes: String
      var cursor = committed?.cursor
      switch adjustment {
      case .clear:
        invalidate()
        committed = nil
        bytes = current.clear
      case .move(let point):
        guard presented == generation, let absolute = current.absolute(point) else { return }
        cursor?.offset = point
        bytes = TerminalEscapeSequences.cursor(to: absolute)
      case .focus(let point):
        guard presented == generation else { return }
        (bytes, cursor) = current.focus(point)
      }
      guard measure(controller: controller, output: output) == current else { return }
      do {
        try controller.write(
          bytes, to: output, budget: TerminalWriteBudget(deadline: .now + .milliseconds(250)))
      } catch {
        forgetFrame()
        throw error
      }
      let unchanged = measure(controller: controller, output: output) == current
      committed?.cursor = unchanged ? cursor : nil
    }

    /// Only an uninterrupted physical lease proves ownership. Even equal
    /// dimensions can hide a collapse to one row followed by regrowth.
    private func reservation(for current: BottomTerminalGeometry) -> TerminalRegionFrame.Reservation
    {
      guard let committed else {
        if needsFreshLine && !ownsRows { return .uncertainWrite }
        if !isInline { return .bottom }
        return current.insertion == nil ? .unknownOrigin : .inline
      }
      if ownsRows { return committed.reservation }
      let previous = committed.geometry.physical
      if previous.width != current.physical.width { return .reflow }
      if previous.height < current.physical.height { return .growth }
      if previous.height > current.physical.height { return .shrinkage }
      return .roundTrip
    }

    func present(
      _ surface: RasterSurface, renderer: TerminalSurfaceRenderer,
      controller: any TerminalControlling, output: Int32,
      canSynchronize: Bool = false, synchronizedWrite: (Bool) -> Void = { _ in }
    ) throws -> HostOutputMetrics {
      guard let current = measure(controller: controller, output: output),
        resize.canPresent,
        rendering == nil || rendering == generation
      else { return .init() }
      let reason = reservation(for: current)
      let drawing = current.drawing(surface, renderer: renderer)
      let focus = current.focus(frameCursor)
      var profile = renderer.capabilityProfile
      if !canSynchronize { profile.supportsSynchronizedOutput = false }
      let (bytes, synchronized) = TerminalEscapeSequences.frameOutput(
        (ownsRows ? "" : current.reservation) + drawing.bytes, cursorOutput: focus.bytes,
        plan: .fullRepaint(surfaceSize: current.offer), capabilityProfile: profile)
      // Rasterization and text conversion can straddle a window change.
      try Task.checkCancellation()
      if synchronized { synchronizedWrite(true) }
      guard measure(controller: controller, output: output) == current else {
        if synchronized { synchronizedWrite(false) }
        return .init()
      }
      needsFreshLine = true
      do {
        try controller.write(
          bytes, to: output, budget: TerminalWriteBudget(deadline: .now + .milliseconds(250)))
      } catch {
        // A prefix may have enabled synchronization. Keep its inverse
        // registered for both orderly and emergency cleanup.
        forgetFrame()
        throw error
      }
      if synchronized { synchronizedWrite(false) }
      guard measure(controller: controller, output: output) == current else {
        committed?.cursor = nil
        return .init()
      }
      if !ownsRows {
        RunLog.current.noteForDebugRun(
          "terminal: \(reason.rawValue) reservation at row \(current.top + 1), \(current.offer.height) rows"
        )
      }
      ownsRows = true
      presented = generation
      committed = TerminalRegionFrame(
        geometry: current, generation: generation, rowWidths: drawing.widths, reservation: reason,
        cursor: focus.cursor)
      resize.didPresent()
      return HostOutputMetrics(
        bytesWritten: bytes.utf8.count, linesTouched: current.offer.height,
        cellsChanged: current.offer.width * current.offer.height, strategy: .fullRepaint,
        usedSynchronizedOutput: synchronized)
    }

    func admitted(_ stamp: UInt64?) -> BottomTerminalGeometry? {
      guard stamp == generation, presented == generation, geometry?.revision == resizes.revision
      else { return nil }
      return geometry
    }
  }
#endif

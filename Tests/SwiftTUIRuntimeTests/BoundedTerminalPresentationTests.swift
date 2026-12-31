#if os(macOS) || os(Linux)
  import SwiftTUICore
  @_spi(Testing) import SwiftTUITestSupport
  import Testing

  @_spi(Host) @_spi(Testing) @testable import SwiftTUIRuntime

  @Suite @MainActor
  struct BoundedTerminalPresentationTests {
    private let csi = "\u{1B}["
    private let da = "\u{1B}[?1;2c"

    private func device(
      _ controller: ProtocolMockTerminalController, _ placement: TerminalPlacement
    ) -> POSIXTerminalHost {
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .zero,
        controller: controller, environment: ["TERM": "xterm-kitty", "LANG": "en_US.UTF-8"])
      host.capabilityProbe.hasProbedAppearance = true
      host.configurePlacement(placement, window: "prompt")
      return host
    }

    @Test("Inline starts at the insertion line and scrolls only the deficit")
    func inlineEntry() throws {
      // DSR is sent one row down. The final row report is ambiguous.
      for (report, top, feeds) in [
        ("2;1R", 0, 0), ("6;1R", 4, 0), ("6;5R", 5, 0), ("6;80R", 5, 0),
        ("22;1R", 18, 2), ("23;8R", 18, 4), ("24;1R", 18, 6), ("", 18, 6),
      ] {
        let controller = ProtocolMockTerminalController(readResponses: [
          Array(da.utf8), Array(((report.isEmpty ? "" : csi + report) + da).utf8),
        ])
        let host = device(controller, .inline(rows: 6))
        try host.enterSession()
        let region = try #require(host.bottomRegion)
        let full = RasterSurface(size: host.surfaceSize, lines: ["Hello"])
        try host.present(full)
        let initial = try #require(controller.writes.last)
        #expect(initial.utf8.filter { $0 == 10 }.count == feeds)
        #expect(initial.contains("\(csi)\(top + 1);1H\(csi)KHello"))
        #expect(region.geometry?.reservedRows == top..<(top + 6))
        let old = try #require(region.presented)
        let smaller = CellSize(width: 60, height: 4)
        region.setGrid(smaller, pixels: nil)
        #expect(region.admitted(old) == nil)
        try host.present(.init(size: smaller, lines: ["Edit"]))
        let shrunk = try #require(controller.writes.last)
        #expect(!shrunk.contains("\r\n"))
        #expect(shrunk.contains("\(csi)\(top + 1);1H\(csi)KEdit"))
        let geometry = try #require(region.admitted(region.presented))
        #expect(geometry.local(Point(x: 3.25, y: Double(top) + 3.75)) == Point(x: 3.25, y: 3.75))
        #expect(geometry.local(Point(x: 3, y: Double(top + 4))) == nil)
        #expect(geometry.local(Point(x: 60, y: Double(top))) == nil)
        region.setGrid(host.surfaceSize, pixels: nil)
        try host.present(full)
        #expect(controller.writes.last?.contains("\r\n") == false)
        try host.exitSession()
        let clear = try #require(controller.writes.last)
        #expect(clear.hasPrefix(geometry.clear))
        #expect(!clear.contains("\r\n"))
        #expect(!clear.contains("\(csi)\(top + 7);1H"))
        #expect(!controller.writes.joined().contains("?1049"))
        #expect(region.committed == nil && !region.ownsRows)
      }
    }

    @Test("CUD before the first frame is undone without erasing a shell line")
    func exitBeforePaint() throws {
      for (reply, expected) in [("5;7R", "5;1H"), ("5;1R", "4;1H"), ("24;1R", "24;1H\r\n")] {
        let controller = ProtocolMockTerminalController(readResponses: [
          Array(da.utf8), Array((csi + reply + da).utf8),
        ])
        let host = device(controller, .inline(rows: 3))
        try host.enterSession()
        try host.exitSession()
        let reset = try #require(controller.writes.last)
        #expect(reset.hasPrefix(csi + expected))
        #expect(!reset.contains(csi + "K"))
      }
    }

    @Test("A resize during a query revokes its report, even after a round trip")
    func staleQuery() throws {
      let counter = LockedBox<TerminalResizeCounter?>(nil)
      let controller = ProtocolMockTerminalController(
        readResponses: [Array(da.utf8), Array((csi + "5;1R" + da).utf8)]
      ) { bytes in
        if bytes.contains("\u{1B}[6n") { counter.value?.advance() }
      }
      let host = device(controller, .inline(rows: 3))
      let region = try #require(host.bottomRegion)
      counter.value = region.resizes
      try host.enterSession()
      try host.present(.init(size: host.surfaceSize, lines: ["new"]))
      #expect(region.committed?.reservation == .unknownOrigin)
      #expect(region.geometry?.top == 21)
      #expect(controller.writes.last?.hasPrefix(csi + "24;1H\r\n\r\n\r\n") == true)
      try host.exitSession()
    }

    @Test(
      "Re-entry rejects raster work acquired before the shell handoff", arguments: [false, true])
    func reentry(inline: Bool) throws {
      let controller = ProtocolMockTerminalController()
      let host = device(controller, inline ? .inline(rows: 6) : .bottom(rows: 6))
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      let old = RasterSurface(size: host.surfaceSize, lines: ["prior"])
      region.rendering = region.generation
      try host.present(old)
      let stamp = try #require(region.presented)
      try host.exitSession()
      try host.enterSession()
      let before = controller.writes.count
      try host.present(old)
      #expect(controller.writes.count == before)
      #expect(region.committed == nil && region.admitted(stamp) == nil)
      region.rendering = region.generation
      try host.present(.init(size: host.surfaceSize, lines: ["current"]))
      #expect(controller.writes.last?.contains("current") == true)
      #expect(region.presented == region.generation)
      try host.exitSession()
    }

    @Test("Frame evidence follows real caret writes, pending wrap and complete glyph spans")
    func cursorEvidence() throws {
      let controller = ProtocolMockTerminalController()
      controller.size.value = .init(width: 4, height: 7)
      let host = device(controller, .bottom(rows: 4))
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      let frame = RasterSurface(
        size: host.surfaceSize, lines: ["ab界", "abc界", "  ", ""],
        styleRuns: [.init(x: 1, y: 2, length: 1, style: ResolvedTextStyle(emphasis: .bold))])
      try host.present(frame)
      let parked = try #require(region.committed)
      #expect(parked.rowWidths == [4, 3, 2, 0])
      #expect(parked.cursor == .init(offset: .zero, visible: false))
      let bytes = try #require(controller.writes.last)
      #expect(bytes.contains("ab界") && !bytes.contains("abc界"))
      #expect(bytes.hasSuffix("\(csi)4;1H\(csi)?25l"))
      let caret = CellPoint(x: 3, y: 1)
      _ = try host.withCursorFocus(at: caret) { try host.present(frame) }
      #expect(region.committed?.cursor == .init(offset: caret, visible: true))
      #expect(controller.writes.last?.hasSuffix("\(csi)5;4H\(csi)?25h") == true)
      let focus = CellPoint(x: 2, y: 3)
      try host.presentAccessibilityCursorFocus(at: focus)
      #expect(region.committed?.cursor == .init(offset: focus, visible: true))
      try host.moveCursor(to: .zero)
      #expect(region.committed?.cursor == .init(offset: .zero, visible: true))
      try host.presentAccessibilityCursorFocus(at: nil)
      #expect(region.committed?.cursor == parked.cursor)
      try host.exitSession()
    }

    @Test("An observed size is not a committed frame", arguments: [false, true])
    func rememberedFrame(inline: Bool) throws {
      let controller = ProtocolMockTerminalController(readResponses: [
        Array(da.utf8), Array((csi + "6;1R" + da).utf8),
      ])
      let host = device(controller, inline ? .inline(rows: 6) : .bottom(rows: 6))
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      try host.present(.init(size: host.surfaceSize, lines: ["first"]))
      let original = try #require(region.committed)
      let count = controller.writes.count
      for size in [
        CellSize(width: 40, height: 1), .zero, .init(width: 80, height: 24),
      ] {
        controller.size.value = size
        _ = host.surfaceSize
        #expect(!region.ownsRows && region.presented == nil)
        #expect(region.admitted(original.generation) == nil)
        #expect(region.committed == original)
        try host.clearScreen()
        try host.moveCursor(to: .zero)
        try host.presentAccessibilityCursorFocus(at: .zero)
      }
      #expect(controller.writes.count == count)
      try host.present(.init(size: host.surfaceSize, lines: ["second"]))
      #expect(region.committed?.reservation == .roundTrip)
      #expect(region.geometry?.top == 18)
      #expect(
        controller.writes.last?.hasPrefix(csi + "24;1H" + String(repeating: "\r\n", count: 6))
          == true)
      region.resizes.advance()
      try host.exitSession()
      let reset = try #require(controller.writes.last)
      #expect(reset.hasPrefix(csi + "24;1H\r\n"))
      #expect(!reset.contains(csi + "K"))
      #expect(region.committed == nil && region.resize.nextWake == nil)
    }

    @Test("Only mutable, reset mode 2026 wraps the whole reservation and cursor")
    func synchronizedOutput() throws {
      for mode in 0...4 {
        let controller = ProtocolMockTerminalController(readResponses: [
          Array(("\(csi)?2026;\(mode)$y" + da).utf8)
        ])
        let host = device(controller, .bottom(rows: 3))
        var resets = [String]()
        host.crashResetChanged = { resets.append(String(decoding: $0, as: UTF8.self)) }
        try host.enterSession()
        let metrics = try host.withCursorFocus(at: .zero) {
          try host.present(.init(size: host.surfaceSize, lines: ["first"]))
        }
        let bytes = try #require(controller.writes.last)
        let start = TerminalEscapeSequences.beginSynchronizedOutput
        let stop = TerminalEscapeSequences.endSynchronizedOutput
        #expect(metrics.usedSynchronizedOutput == (mode == 2))
        #expect(metrics.bytesWritten == bytes.utf8.count)
        #expect(bytes.hasPrefix(start + csi + "24;1H\r\n\r\n\r\n") == (mode == 2))
        #expect(bytes.hasSuffix("\(csi)22;1H\(csi)?25h" + stop) == (mode == 2))
        #expect(resets.contains { $0.contains(stop) } == (mode == 2))
        #expect(resets.allSatisfy { $0.utf8.count <= 256 })
        #expect(resets.last?.contains(stop) == false)
        try host.exitSession()
        #expect(controller.writes.last?.contains(stop) == false)
      }
    }

    @Test("A partial frame retains a bounded emergency reset", arguments: [false, true])
    func failedWrite(inline: Bool) throws {
      let controller = ProtocolMockTerminalController(readResponses: [
        Array((csi + "?2026;2$y" + da).utf8), Array((csi + "6;1R" + da).utf8),
      ])
      let host = device(controller, inline ? .inline(rows: 3) : .bottom(rows: 3))
      var crash = ""
      host.crashResetChanged = { crash = String(decoding: $0, as: UTF8.self) }
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      let frame = RasterSurface(size: host.surfaceSize, lines: ["draw"])
      try host.present(frame)
      #expect(region.ownsRows)
      controller.failNextFrame.value = true
      #expect(throws: (any Error).self) { try host.present(frame) }
      #expect(controller.writes.last == TerminalEscapeSequences.beginSynchronizedOutput)
      #expect(!region.ownsRows && region.committed == nil && region.presented == nil)
      #expect(crash.contains(TerminalEscapeSequences.endSynchronizedOutput))
      #expect(crash.utf8.count <= 256 && !crash.contains("1049") && !crash.contains("2J"))
      try host.exitSession()
      let reset = try #require(controller.writes.last)
      #expect(reset.contains(TerminalEscapeSequences.endSynchronizedOutput))
      #expect(reset.contains(TerminalEscapeSequences.showCursor))
      #expect(!reset.contains(csi + "K"))
      #expect(crash.isEmpty)
    }

    @Test("A resize inside the write cannot publish the cursor or admit hits")
    func writeRace() throws {
      let counter = LockedBox<TerminalResizeCounter?>(nil)
      let controller = ProtocolMockTerminalController(
        readResponses: [Array((csi + "?2026;2$y" + da).utf8)]
      ) { bytes in
        if bytes.contains("race") { counter.value?.advance() }
      }
      let host = device(controller, .bottom(rows: 3))
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      counter.value = region.resizes
      try host.present(.init(size: host.surfaceSize, lines: ["first"]))
      let original = try #require(region.committed)
      try host.present(.init(size: host.surfaceSize, lines: ["race"]))
      #expect(region.committed?.generation == original.generation)
      #expect(region.committed?.cursor == nil)
      #expect(region.admitted(original.generation) == nil)
      #expect(
        controller.writes.last?.hasSuffix(TerminalEscapeSequences.endSynchronizedOutput) == true)
      try host.exitSession()
      #expect(controller.writes.last?.contains(csi + "K") == false)
    }

    @Test("A cancelled render acquires no rows or synchronization mode")
    func cancellation() async throws {
      let task = Task { @MainActor in
        let controller = ProtocolMockTerminalController(readResponses: [
          Array((csi + "?2026;2$y" + da).utf8)
        ])
        let host = device(controller, .bottom(rows: 3))
        try host.enterSession()
        let before = controller.writes.count
        #expect(throws: CancellationError.self) {
          try host.present(.init(size: host.surfaceSize, lines: ["cancelled"]))
        }
        #expect(controller.writes.count == before)
        try host.exitSession()
        #expect(
          controller.writes.last?.contains(TerminalEscapeSequences.endSynchronizedOutput) == false)
      }
      task.cancel()
      try await task.value
    }
  }
#endif

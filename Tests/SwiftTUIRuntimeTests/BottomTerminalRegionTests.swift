#if os(macOS) || os(Linux)
  import SwiftTUICore
  @_spi(Testing) import SwiftTUITestSupport
  import SwiftTUIViews
  import Testing

  @_spi(Host) @_spi(Testing) @testable import SwiftTUIRuntime

  @Suite @MainActor
  struct BottomTerminalRegionTests {
    private func terminal(
      _ controller: ProtocolMockTerminalController, rows: Int = 6, term: String = "xterm-256color"
    ) -> POSIXTerminalHost {
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .init(width: 80, height: 24),
        controller: controller, environment: ["TERM": term, "LANG": "en_US.UTF-8"])
      host.capabilityProbe.hasProbedAppearance = true
      host.configurePlacement(.bottom(rows: rows), window: "prompt")
      return host
    }

    @Test("Reserve once, redraw and restore only the physical rows the app owns")
    func boundedOutput() throws {
      let controller = ProtocolMockTerminalController(readResponses: [
        Array("\u{1B}[4;384;640t\u{1B}[?1004;2$y\u{1B}[?62;4c".utf8)
      ])
      let host = terminal(controller)
      var crash = [UInt8]()
      host.crashResetChanged = { crash = $0 }
      try host.enterSession()
      #expect(host.surfaceSize == .init(width: 80, height: 6))
      #expect(host.cellPixelSize == .init(width: 8, height: 16))
      let reset = String(decoding: crash, as: UTF8.self)
      #expect(crash.count <= 256)
      #expect(reset.contains("\u{1B}[?1004l"))
      #expect(!reset.contains("1049") && !reset.contains("[2J") && !reset.contains("2026l"))
      let surface = RasterSurface(size: host.surfaceSize, lines: ["a·b❤️c👩‍💻d"])
      _ = try host.withCursorFocus(at: .init(x: 4, y: 1)) { try host.present(surface) }
      let first = try #require(controller.writes.last)
      #expect(first.hasPrefix("\u{1B}[24;1H" + String(repeating: "\r\n", count: 6)))
      #expect(first.contains("a·\u{1B}[19;3Hb❤️\u{1B}[19;6Hc👩‍💻\u{1B}[19;9Hd"))
      #expect(first.hasSuffix("\u{1B}[20;5H\u{1B}[?25h"))
      try host.present(surface)
      let redraw = try #require(controller.writes.last)
      #expect(!redraw.contains("\r\n"))
      #expect(redraw.contains("\u{1B}[24;1H\u{1B}[K"))
      try host.presentAccessibilityCursorFocus(at: .init(x: 2, y: 5))
      #expect(controller.writes.last == "\u{1B}[24;3H\u{1B}[?25h")
      try host.moveCursor(to: .zero)
      #expect(controller.writes.last == "\u{1B}[19;1H")
      try host.clearScreen()
      #expect(controller.writes.last?.hasSuffix("\u{1B}[19;1H") == true)
      try host.exitSession()
      let output = controller.writes.joined()
      for forbidden in ["?1049", "[2J", "[3J", "[6n", "[1;1H", "_Ga="] {
        #expect(!output.contains(forbidden))
      }
      #expect(crash.isEmpty)
    }

    @Test("A clamped offer retains the request and uses uncapped coordinates")
    func resize() throws {
      let controller = ProtocolMockTerminalController()
      let host = terminal(controller)
      try host.enterSession()
      let region = try #require(host.bottomRegion)
      for (height, expected) in [(24, 6), (30, 6), (4, 4), (1, 1), (24, 6), (400, 6)] {
        controller.size.value = .init(width: 1024, height: height)
        #expect(host.surfaceSize == .init(width: 1024, height: expected))
        let previous = region.presented
        let surface = RasterSurface(size: host.surfaceSize, lines: ["same"])
        try host.present(surface)
        let output = try #require(controller.writes.last)
        #expect(
          output.hasPrefix("\u{1B}[\(height);1H" + String(repeating: "\r\n", count: expected)))
        #expect(output.contains("\u{1B}[\(height - expected + 1);1H\u{1B}[Ksame"))
        #expect(region.admitted(previous) == nil)
      }
      controller.size.value = .zero
      let before = controller.writes.count
      try host.present(.init(size: .init(width: 20, height: 1), lines: ["stale"]))
      #expect(controller.writes.count == before)
      #expect(region.presented == nil)
      try host.exitSession()
      #expect(controller.writes.last?.contains("[K") == false)
      #expect(throws: TerminalPlacementError.self) { try host.enterSession() }
      controller.size.value = .init(width: 2048, height: 800)
      #expect(terminal(controller, rows: .max).surfaceSize == .init(width: 1024, height: 256))
      #expect(throws: TerminalPlacementError.self) {
        try terminal(controller, term: "dumb").enterSession()
      }
    }

    @Test("A failed negotiation never pops the alternate screen, including on retry")
    func rollback() throws {
      let controller = ProtocolMockTerminalController(readResponses: [
        Array("\u{1B}[?0u\u{1B}[?62;4c".utf8)
      ])
      controller.failNextPush.value = true
      let host = terminal(controller)
      #expect(throws: (any Error).self) { try host.enterSession() }
      #expect(!host.hasInteractiveSession)
      #expect(controller.writes.joined().contains("\u{1B}[<u"))
      try host.enterSession()
      try host.exitSession()
      #expect(!controller.writes.joined().contains("1049"))
    }

    @Test("Input keeps its first byte's generation across reads and coalescing")
    func inputEpoch() throws {
      var parser = TerminalInputParser()
      parser.terminalGeneration = 3
      let prefix: [InputEvent] = parser.feed(Array("\u{1B}[<35;1;".utf8))
      #expect(prefix.isEmpty)
      parser.terminalGeneration = 4
      let events: [InputEvent] = parser.feed(Array("21M\u{1B}[<35;2;21M".utf8))
      let stamps = coalescedInputEvents(events).compactMap { event -> UInt64? in
        if case .mouse(let mouse) = event { return mouse.terminalGeneration }
        return nil
      }
      #expect(stamps == [3, 4])
    }

    @Test(
      "A shared four-row scene moves its terminal hits independently of browser hits",
      arguments: [false, true])
    func sharedGrid(inline: Bool) throws {
      let controller = ProtocolMockTerminalController()
      let device = terminal(controller)
      if inline { device.configurePlacement(.inline(rows: 6), window: "prompt") }
      let reader = TerminalReaderHost(terminal: device, enabled: false)
      let shared = SharedSceneHost(terminal: reader, terminalIsAttached: true)
      let browser = NativeRasterHost(
        surfaceSize: .init(width: 60, height: 4), appearance: .fallback, onFrame: { _ in })
      shared.attachBrowser(browser, isConnected: { true })
      try shared.enterSession()
      let region = try #require(device.bottomRegion)
      if inline {
        let geometry = try #require(region.geometry)
        region.locateInsertion(at: .init(x: 0, y: 4), measured: geometry)
      }
      let id = testIdentity("BoundedButton")
      let drops = LockedBox<[Point]>([])
      let taps = LockedBox(0)
      let loop = RunLoop(
        rootIdentity: id, host: shared, terminalInputReader: InputReader(),
        sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [id]),
        focusTracker: FocusTracker(invalidationIdentities: [id]),
        viewBuilder: { _, _ in
          Button("Add") { taps.withLock { $0 += 1 } }
            .dropDestination { _, context in
              if let location = context.pointer?.location { drops.withLock { $0.append(location) } }
              return true
            }
        })
      let clock = VirtualFrameClock()
      loop.frameClock = { clock.now }
      var frames = 0
      func render() throws {
        loop.scheduler.requestInvalidation(of: [id])
        try loop.renderPendingFramesSync(acquiredFrames: &frames)
      }
      try render()
      #expect(shared.surfaceSize == .init(width: 60, height: 4))
      let point = try #require(loop.focusTracker.focusRegions.first?.rect.origin)
      let first = try #require(region.presented)
      func mouse(_ kind: MouseEvent.Kind, _ offset: Int, _ stamp: UInt64?, browser: Bool = false) {
        var event = MouseEvent(
          kind: kind, location: .cellFallback(.init(x: point.x, y: point.y + offset)))
        event.terminalGeneration = stamp
        loop.handle(.input(.mouse(event), origin: browser ? .browser : .terminal))
      }
      let old = inline ? 4 : 20
      let moved = inline ? 24 : 26
      #expect(region.geometry?.origin == old)
      mouse(.down(.primary), old, first)
      mouse(.up(.primary), old, first)
      #expect(taps.value == 1)
      mouse(.down(.primary), old, first)
      controller.size.value.height = 30
      mouse(.up(.primary), old, first)
      try render()
      #expect(taps.value == 1)
      #expect(region.presented == nil)
      clock.advance(by: TerminalResizeSchedule.quiet)
      try loop.renderPendingFramesSync(acquiredFrames: &frames)
      let next = try #require(region.presented)
      #expect(first != next)
      #expect(region.geometry?.origin == moved)
      mouse(.down(.primary), moved, first)
      mouse(.up(.primary), moved, first)
      #expect(taps.value == 1)
      mouse(.down(.primary), moved, next)
      mouse(.dragged(.primary), 0, next)
      mouse(.up(.primary), moved, next)
      #expect(taps.value == 1)
      mouse(.down(.primary), 0, nil, browser: true)
      controller.size.value.height = 31
      try render()
      // Neither an old stamp nor an unpresented generation can steal the
      // browser press, even over an otherwise valid terminal target.
      for kind: MouseEvent.Kind in [
        .down(.primary), .dragged(.primary), .moved, .scrolled(deltaX: 0, deltaY: 1), .up(.primary),
      ] {
        for stamp in [next, region.generation] { mouse(kind, moved + 1, stamp) }
      }
      #expect(loop.pointerInputOrigin == .browser)
      mouse(.up(.primary), 0, nil, browser: true)
      #expect(taps.value == 2)
      clock.advance(by: TerminalResizeSchedule.quiet)
      try loop.renderPendingFramesSync(acquiredFrames: &frames)
      let metrics = CellPixelMetrics(width: 8, height: 16, source: .reported)
      let origin = moved + 1
      let pointer = PointerLocation.subCell(
        location: .init(x: 1.25, y: Double(origin) + 0.75), source: .terminalPixels,
        metrics: metrics)
      let drop = try #require(region.geometry?.local(DropContext(pointer: pointer)))
      #expect(drop.pointer?.location == Point(x: 1.25, y: 0.75))
      #expect(region.geometry?.local(DropContext(location: .init(x: 60, y: 28))) == nil)
      let hit = PointerLocation.subCell(
        location: .init(x: Double(point.x) + 0.25, y: Double(point.y + origin) + 0.75),
        source: .terminalPixels, metrics: metrics)
      var event = RuntimeEvent.input(
        .drop(paths: ["fixture"], context: .init(pointer: hit)), origin: .terminal)
      event.terminalDropGeneration = next
      loop.handle(event)
      #expect(drops.value.isEmpty)
      event.terminalDropGeneration = region.presented
      loop.handle(event)
      #expect(drops.value == [Point(x: Double(point.x) + 0.25, y: Double(point.y) + 0.75)])
      shared.attachBrowser(browser, isConnected: { false })
      try render()
      #expect(shared.surfaceSize == .init(width: 80, height: 6))
      #expect(region.geometry?.origin == 25)
      #expect(controller.writes.last?.contains("\r\n") == false)
      shared.attachBrowser(browser, isConnected: { true })
      try render()
      #expect(shared.surfaceSize == .init(width: 60, height: 4))
      #expect(region.geometry?.origin == origin)
      #expect(controller.writes.last?.contains("\r\n") == false)
      try shared.exitSession()
    }
  }
#endif

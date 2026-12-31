#if os(macOS) || os(Linux)
  import SwiftTUICore
  @_spi(Testing) import SwiftTUITestSupport
  import SwiftTUIViews
  import Testing

  @_spi(Host) @_spi(Testing) @testable import SwiftTUIRuntime

  private final class Browser: SemanticFrameHost {
    let surfaceSize = CellSize(width: 60, height: 4)
    private(set) var lastFrame: SemanticFrame?
    func present(_ frame: SemanticFrame) throws -> HostOutputMetrics {
      lastFrame = frame
      return .rasterHostMetrics(for: frame.raster, damage: frame.rasterDamage)
    }
  }

  @Suite @MainActor
  struct TerminalResizeScheduleTests {
    private func device(
      _ controller: ProtocolMockTerminalController, inline: Bool, rows: Int = 6
    ) -> POSIXTerminalHost {
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .init(width: 80, height: 24),
        controller: controller, environment: ["TERM": "xterm-256color", "LANG": "en_US.UTF-8"])
      host.capabilityProbe.hasProbedAppearance = true
      host.configurePlacement(inline ? .inline(rows: rows) : .bottom(rows: rows), window: "prompt")
      return host
    }

    @Test(
      "Each drag reserves once after 200 ms of quiet, even across a long series of resizes",
      arguments: [false, true])
    func settledReservation(inline: Bool) throws {
      let tty = ProtocolMockTerminalController()
      let terminal = device(tty, inline: inline, rows: 8)
      let host = SharedSceneHost(terminal: terminal, terminalIsAttached: true)
      try host.enterSession()
      let region = try #require(terminal.bottomRegion)
      let clock = VirtualFrameClock()
      let id = testIdentity("SettledReservation")
      let loop = RunLoop(
        rootIdentity: id, host: host, terminalInputReader: InjectedTerminalInputReader(),
        sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [id]),
        focusTracker: FocusTracker(invalidationIdentities: [id]),
        viewBuilder: { _, _ in Text("Same") })
      loop.frameClock = { clock.now }
      var frames = 0
      func render() throws {
        try loop.renderPendingFramesSync(acquiredFrames: &frames)
      }
      func change(_ width: Int, _ height: Int = 24) throws {
        tty.size.value = .init(width: width, height: height)
        region.resizes.advance()
        loop.handle(.signal(.windowChange))
        try render()
      }
      func reservations() -> Int { tty.writes.filter { $0.contains("\r\n") }.count }

      // A capability query can measure the device before the driver starts.
      // A move before the first frame cannot invalidate any displayed rows.
      _ = terminal.surfaceSize
      region.resizes.advance()
      loop.scheduler.requestInvalidation(of: [id])
      try render()
      let original = try #require(region.presented)
      #expect(reservations() == 1)
      for width in [40, 40, 80, 80] {
        clock.advance(by: .milliseconds(50))
        try change(width)
        #expect(region.admitted(original) == nil)
        #expect(region.presented == nil)
        // Other work (including a companion wake) cannot bypass the wait.
        loop.scheduler.requestInput()
        loop.scheduler.requestSignal(.windowChange)
        try render()
      }
      clock.advance(by: .milliseconds(199))
      try render()
      #expect(reservations() == 1)
      #expect(
        loop.scheduler.nextWakeInstant(after: clock.now) == clock.now.advanced(by: .milliseconds(1))
      )
      clock.advance(by: .milliseconds(1))
      try render()
      #expect(region.presented != original)
      #expect(region.committed?.reservation == .roundTrip)
      #expect(reservations() == 2)
      // A two-second drag and ten slower steps used to reserve 7 and 10 times.
      for (steps, interval) in [(40, 50), (10, 125)] {
        let before = reservations()
        for step in 1...steps {
          clock.advance(by: .milliseconds(interval))
          try change(80 - step)
          #expect(region.presented == nil)
          #expect(reservations() == before)
        }
        clock.advance(by: .milliseconds(199))
        loop.scheduler.requestInput()
        try render()
        #expect(reservations() == before)
        clock.advance(by: .milliseconds(1))
        try render()
        #expect(region.committed?.geometry.physical.width == 80 - steps)
        #expect(reservations() == before + 1)
        clock.advance(by: .milliseconds(75))
        try render()
        #expect(region.resize.nextWake == nil)
        #expect(reservations() == before + 1)
      }

      // The signal can precede the final ioctl value. The verification wake
      // notices the new size with no additional signal, key or animation.
      try change(70)
      clock.advance(by: .milliseconds(200))
      try render()
      tty.size.value = .init(width: 60, height: 30)
      clock.advance(by: .milliseconds(75))
      try render()
      #expect(region.presented == nil)
      clock.advance(by: .milliseconds(200))
      try render()
      #expect(region.committed?.geometry.physical == .init(width: 60, height: 30))
      #expect(reservations() == 6)
      try change(0, 0)
      clock.advance(by: .milliseconds(75))
      try render()
      #expect(region.presented == nil)
      #expect(reservations() == 6)
      tty.size.value = .init(width: 80, height: 1)
      clock.advance(by: .milliseconds(75))
      try render()
      clock.advance(by: .milliseconds(200))
      try render()
      #expect(region.committed?.geometry.offer == .init(width: 80, height: 1))
      #expect(reservations() == 7)
      clock.advance(by: .milliseconds(75))
      try render()
      #expect(loop.scheduler.nextWakeInstant(after: clock.now) == nil)
      // The first observation of a later ioctl can be a rejected packet.
      // No signal or accepted input remains to drive the settlement frame.
      var stale = MouseEvent(kind: .moved, location: .cellFallback(.zero))
      stale.terminalGeneration = region.presented
      tty.size.value = .init(width: 80, height: 24)
      loop.handle(.input(.mouse(stale), origin: .terminal))
      #expect(region.presented == nil)
      #expect(
        loop.scheduler.nextWakeInstant(after: clock.now)
          == clock.now.advanced(by: .milliseconds(200)))
      clock.advance(by: .milliseconds(200))
      try render()
      #expect(reservations() == 8)
      try change(80)
      try host.exitSession()
      #expect(region.resize.nextWake == nil)
      #expect(region.presented == nil)
      #expect(tty.writes.last?.contains("\u{1B}[K") == false)
    }

    @Test(
      "Editing and browser frames continue during a drag, including one-row collapse",
      arguments: [false, true])
    func editorDuringReflow(inline: Bool) async throws {
      let tty = ProtocolMockTerminalController()
      let terminal = device(tty, inline: inline, rows: 8)
      let reader = TerminalReaderHost(terminal: terminal, enabled: false)
      let host = SharedSceneHost(terminal: reader, terminalIsAttached: true)
      let browser = Browser()
      host.attachBrowser(browser, isConnected: { true })
      try host.enterSession()
      let region = try #require(terminal.bottomRegion)
      let text = LockedBox("")
      let clock = VirtualFrameClock()
      let id = testIdentity("ResizeEditor")
      let field = testIdentity("BoundedSearch")
      let loop = RunLoop(
        rootIdentity: id, host: host, terminalInputReader: InjectedTerminalInputReader(),
        sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [id]),
        focusTracker: FocusTracker(invalidationIdentities: [id]),
        viewBuilder: { _, _ in
          TextField("Search", text: Binding(get: { text.value }, set: { text.value = $0 }))
            .id(field)
        })
      loop.frameClock = { clock.now }
      loop.renderMode = .async
      loop.installFocusTrackerInvalidator()
      var frames = 0
      func render() async throws {
        _ = try await loop.renderPendingFramesAsync(acquiredFrames: &frames)
      }
      loop.scheduler.requestInvalidation(of: [id])
      try await render()
      _ = loop.focusTracker.setFocus(to: field)
      loop.scheduler.requestInvalidation(of: [id])
      try await render()
      loop.handle(.input(.paste(.init(content: "ab")), origin: .terminal))
      loop.handle(.input(.key(KeyPress(.arrowLeft, modifiers: .shift)), origin: .terminal))
      try await render()
      let before = tty.writes.count
      for (width, height) in [(40, 24), (40, 1), (80, 30)] {
        clock.advance(by: .milliseconds(150))
        tty.size.value = .init(width: width, height: height)
        region.resizes.advance()
        loop.handle(.signal(.windowChange))
        try await render()
        #expect(loop.focusTracker.currentFocusIdentity == field)
        #expect(region.presented == nil)
      }
      loop.handle(.input(.key(.character("X")), origin: .terminal))
      loop.handle(.input(.paste(.init(content: "yz")), origin: .terminal))
      try await render()
      #expect(text.value == "aXyz")
      #expect(tty.writes.count == before)
      let edited = try #require(browser.lastFrame)
      #expect(edited.raster.lines.joined().contains("aXyz"))
      #expect(edited.focusedIdentity == field)
      #expect(
        edited.semantics.accessibilityNodes.contains {
          $0.identity == field && $0.role == .textField
        })
      clock.advance(by: .milliseconds(200))
      try await render()
      #expect(region.committed?.cursor?.visible == true)
      #expect(region.presented == region.generation)
      #expect(tty.writes.last?.contains("aXyz") == true)
      #expect(tty.writes.dropFirst(before).filter { $0.contains("\r\n") }.count == 1)
      try host.exitSession()
    }

    @Test("A physical change inside the write retires its map, even at identical dimensions")
    func writeRace() throws {
      let revision = LockedBox<TerminalResizeCounter?>(nil)
      let tty = ProtocolMockTerminalController(onWrite: { bytes in
        if bytes.contains("Race") { revision.value?.advance() }
      })
      let terminal = device(tty, inline: false)
      try terminal.enterSession()
      let region = try #require(terminal.bottomRegion)
      let clock = VirtualFrameClock()
      region.resize.start(clock: { clock.now })
      let surface = RasterSurface(size: terminal.surfaceSize, lines: ["Race"])
      try terminal.present(surface)
      let first = try #require(region.presented)
      revision.value = region.resizes
      region.resizes.advance()
      _ = terminal.surfaceSize
      clock.advance(by: .milliseconds(200))
      try terminal.present(surface)
      #expect(region.admitted(first) == nil)
      #expect(region.presented == nil)
      #expect(!region.resize.canPresent)
      #expect(region.resize.nextWake == clock.now.advanced(by: .milliseconds(200)))
      revision.value = nil
      clock.advance(by: .milliseconds(200))
      try terminal.present(surface)
      #expect(region.presented == region.generation)
      // The captured rendering token cannot authorize a newer physical map.
      region.rendering = region.generation
      region.resizes.advance()
      let before = tty.writes.count
      try terminal.present(surface)
      clock.advance(by: .milliseconds(200))
      try terminal.present(surface)
      #expect(tty.writes.count == before)
      #expect(region.presented == nil)
      try terminal.exitSession()
    }
  }
#endif

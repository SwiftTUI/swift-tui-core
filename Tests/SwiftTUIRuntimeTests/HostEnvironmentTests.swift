import SwiftTUICore
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

@_spi(Host) @_spi(Testing) @testable import SwiftTUIRuntime

/// What a view learns about each kind of host: the colours, the theme, the cell
/// pixel size and the pointer input.
///
/// Only a terminal host has a colour profile and graphics protocols. The colours,
/// the cell size and the pointer of an in-memory or web host reach the view through
/// its layout configuration.
@MainActor
@Suite struct HostEnvironmentTests {
  private nonisolated static let paper = TerminalAppearance(
    foregroundColor: try! .hex("#102030"),
    backgroundColor: try! .hex("#F0E8D8"),
    tintColor: try! .hex("#A01050"),
    source: .override)
  private nonisolated static let night = TerminalAppearance(
    foregroundColor: try! .hex("#E0E0F0"),
    backgroundColor: try! .hex("#101018"),
    tintColor: try! .hex("#60C0FF"),
    source: .override)
  private nonisolated static let brand = Theme(
    background: try! .hex("#203040"), tint: try! .hex("#FFB000"))
  private nonisolated static let finePointer = PointerInputCapabilities(
    precision: .subCell(
      source: .webPixels, metrics: .init(width: 9, height: 21, source: .reported)),
    supportsHover: true, supportsPreciseScroll: true)

  private func reading(on host: any HostMetricsProvider) throws
    -> HostEnvironmentReading
  {
    try #require(try HostEnvironmentReading.afterOneFrame(on: host))
  }

  // MARK: - Terminal hosts

  @Test("a POSIX terminal gives its detected colours and its reported cell size")
  func posixTerminal() throws {
    let host = POSIXTerminalHost(
      inputFileDescriptor: 0, outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24),
      controller: FixedTerminalController(),
      environment: ["TERM": "xterm-256color", "COLORFGBG": "0;15"])
    let reading = try reading(on: host)
    #expect(reading.size == .init(width: 30, height: 4))
    #expect(reading.appearance == host.appearance)
    #expect(reading.glyphTier == host.capabilityProfile.glyphTier)
    #expect(reading.colorLevel == host.capabilityProfile.colorLevel)
    #expect(reading.appearance.source == .environmentHeuristics)
    #expect(reading.theme == nil)
    #expect(reading.cellPixelMetrics == .init(width: 7, height: 15, source: .reported))
    #expect(reading.pointer == host.pointerInputCapabilities)
    #expect(reading.backgroundInk == host.appearance.backgroundColor)
    // The ink of a light terminal is not its synthesized tint: it is the ink of
    // any terminal host that states the same colours.
    let stated = try self.reading(
      on: StatedTerminal(capabilityProfile: host.capabilityProfile, appearance: host.appearance))
    #expect(reading.tintInk == stated.tintInk)
    #expect(reading.backgroundInk == stated.backgroundInk)
  }

  @Test("a terminal host's own values reach the view")
  func terminalWithStatedValues() throws {
    let host = StatedTerminal(
      capabilityProfile: .trueColor, appearance: Self.paper, theme: Self.brand,
      graphicsCapabilities: .init(
        supportedProtocols: [.kitty], cellPixelSize: .init(width: 11, height: 23)),
      pointerInputCapabilities: Self.finePointer)
    let reading = try reading(on: host)
    #expect(reading.appearance == Self.paper)
    #expect(reading.theme == Self.brand)
    #expect(reading.cellPixelMetrics == .init(width: 11, height: 23, source: .reported))
    #expect(reading.pointer == Self.finePointer)
    #expect(reading.tintInk == Self.brand.tint)
    #expect(reading.backgroundInk == Self.brand.background)
  }

  @Test("a terminal host writes colours at the level of its profile")
  func terminalColourOutput() throws {
    func output(_ profile: TerminalCapabilityProfile) throws -> String {
      let host = StatedTerminal(capabilityProfile: profile, appearance: Self.paper)
      let result = try reading(on: host)
      #expect(result.colorLevel == profile.colorLevel)
      return host.output
    }
    let trueColor = try output(.trueColor)
    #expect(trueColor.contains("38;2;160;16;80"))
    let ansi256 = try output(.ansi256)
    #expect(ansi256.contains("38;5;"))
    #expect(!ansi256.contains("38;2;"))
    let plain = try output(.previewUnicode)
    #expect(!plain.contains("38;"))
  }

  @Test("the terminal profile reaches the view through the reader", arguments: GlyphTier.allCases)
  func terminalTier(tier: GlyphTier) throws {
    let env = ["LANG": "C", "SWIFTTUI_GLYPHS": tier.rawValue]
    let profile = TerminalCapabilityProfile.detect(environment: env, isTTY: true)
    let terminal = StatedTerminal(capabilityProfile: profile, appearance: Self.paper)
    let host = TerminalReaderHost(terminal: terminal, enabled: false)
    let reading = try reading(on: host)
    #expect(reading.glyphTier == tier)
  }

  @Test("the snapshot renderer carries the requested tier into the style and the view")
  func snapshotTier() {
    struct ReadTier: View {
      @Environment(\.glyphTier) private var tier
      @Environment(\.styleEnvironmentSnapshot) private var style
      var body: some View { Text("\(tier.rawValue) \(style.glyphTier.rawValue)") }
    }
    let renderer = ViewTestRenderer()
    #expect(ViewTestContext().glyphTier == .standard)
    #expect(GlyphTier.allCases.reversed().sorted() == [.ascii, .basic, .standard, .legacy])
    for tier in GlyphTier.allCases {
      let frame = renderer.render(ReadTier(), context: .init(glyphTier: tier))
      #expect(frame.rasterSurface.lines == ["\(tier.rawValue) \(tier.rawValue)"])
    }
  }

  // MARK: - The in-memory raster host

  @Test("an in-memory raster host gives its style, its cell size and its pointer")
  func nativeRasterHost() throws {
    let host = NativeRasterHost(
      surfaceSize: .init(width: 20, height: 3), appearance: Self.paper, theme: Self.brand,
      onFrame: { _ in })
    var reading = try reading(on: host)
    #expect(reading.size == .init(width: 20, height: 3))
    #expect(reading.appearance == Self.paper)
    #expect(reading.theme == Self.brand)
    #expect(reading.cellPixelMetrics == .estimated)
    #expect(reading.pointer == .cellOnly)
    #expect(reading.tintInk == Self.brand.tint)
    #expect(reading.backgroundInk == Self.brand.background)

    host.updateSurfaceCapabilities(
      cellPixelSize: .init(width: 9, height: 21), pointerInputCapabilities: Self.finePointer)
    host.updateAppearance(Self.night)
    host.updateTheme(nil)
    reading = try self.reading(on: host)
    #expect(reading.appearance == Self.night)
    #expect(reading.theme == nil)
    #expect(reading.cellPixelMetrics == .init(width: 9, height: 21, source: .reported))
    #expect(reading.pointer == Self.finePointer)
    #expect(reading.tintInk == Self.night.synthesizedTheme().tint)
    #expect(reading.backgroundInk == Self.night.backgroundColor)
  }

  @Test("an in-memory raster host states no geometry and no accessibility preference")
  func nativeRasterHostLayoutConfiguration() {
    let host = NativeRasterHost(
      surfaceSize: .init(width: 20, height: 3), appearance: Self.paper, onFrame: { _ in })
    let configuration = host.hostLayoutConfiguration()
    #expect(configuration.geometry == nil)
    #expect(configuration.glyphTier == .standard)
    #expect(configuration.accessibilityPreferences == .init())
    #expect(!host.supportsUserExit)
  }

  @Test("the runtime can override the raster host's default tier", arguments: GlyphTier.allCases)
  func rasterTier(tier: GlyphTier) throws {
    let host = NativeRasterHost(
      surfaceSize: .init(width: 20, height: 3), appearance: Self.paper, onFrame: { _ in })
    let configuration = RuntimeConfiguration.detect(
      environment: ["SWIFTTUI_GLYPHS": tier.rawValue], isStdoutTTY: false)
    let reading = try #require(
      try HostEnvironmentReading.afterOneFrame(on: host, configuration: configuration))
    #expect(reading.glyphTier == tier)
  }

  // MARK: - A terminal with a browser companion

  @Test("a shared frame uses the common tier until the terminal detaches")
  func sharedTier() throws {
    let terminal = StatedTerminal(capabilityProfile: .previewASCII, appearance: Self.paper)
    let browser = NativeRasterHost(
      surfaceSize: .init(width: 20, height: 3), appearance: Self.night, onFrame: { _ in })
    let shared = SharedSceneHost(terminal: terminal, terminalIsAttached: true)
    shared.attachBrowser(BrowserStandIn(browser), isConnected: { true })
    let common = try reading(on: shared)
    #expect(common.glyphTier == .ascii)
    #expect(common.colorLevel == .none)
    try shared.setTerminalAttached(false)
    let detached = try reading(on: shared)
    #expect(detached.glyphTier == .standard)
    #expect(detached.colorLevel == .trueColor)
  }

  @Test("a shared host takes colours and pointer from a connected browser, cells from its terminal")
  func sharedHost() throws {
    let terminal = StatedTerminal(
      capabilityProfile: .trueColor, appearance: Self.paper,
      graphicsCapabilities: .init(cellPixelSize: .init(width: 11, height: 23)))
    let browser = NativeRasterHost(
      surfaceSize: .init(width: 20, height: 3), appearance: Self.night, theme: Self.brand,
      onFrame: { _ in })
    browser.updateSurfaceCapabilities(
      cellPixelSize: .init(width: 9, height: 21), pointerInputCapabilities: Self.finePointer)
    let shared = SharedSceneHost(terminal: terminal, terminalIsAttached: true)
    var connected = false
    shared.attachBrowser(BrowserStandIn(browser), isConnected: { connected })

    let terminalCells = CellPixelMetrics(width: 11, height: 23, source: .reported)
    let browserCells = CellPixelMetrics(width: 9, height: 21, source: .reported)

    // Attached terminal, no browser: the terminal states everything.
    var reading = try reading(on: shared)
    #expect(reading.appearance == Self.paper)
    #expect(reading.theme == nil)
    #expect(reading.cellPixelMetrics == terminalCells)
    #expect(reading.pointer == .cellOnly)

    // Both: one frame for two screens. Colours and pointer are the browser's.
    connected = true
    reading = try self.reading(on: shared)
    #expect(reading.appearance == Self.night)
    #expect(reading.theme == Self.brand)
    #expect(reading.cellPixelMetrics == terminalCells)
    #expect(reading.pointer == Self.finePointer)

    // The browser alone.
    try shared.setTerminalAttached(false)
    reading = try self.reading(on: shared)
    #expect(reading.appearance == Self.night)
    #expect(reading.theme == Self.brand)
    #expect(reading.cellPixelMetrics == browserCells)
    #expect(reading.pointer == Self.finePointer)

    // Neither: the detached terminal's values stay.
    connected = false
    reading = try self.reading(on: shared)
    #expect(reading.appearance == Self.paper)
    #expect(reading.cellPixelMetrics == terminalCells)
    #expect(reading.pointer == .cellOnly)
  }

  // MARK: - The sequential reader

  @Test("a reader gives its terminal's values", arguments: [false, true])
  func readerHost(isReading: Bool) throws {
    let terminal = StatedTerminal(
      capabilityProfile: .trueColor, appearance: Self.paper, theme: Self.brand,
      graphicsCapabilities: .init(
        supportedProtocols: [.kitty], cellPixelSize: .init(width: 11, height: 23)),
      pointerInputCapabilities: Self.finePointer)
    let reading = try reading(on: TerminalReaderHost(terminal: terminal, enabled: isReading))
    #expect(reading.appearance == Self.paper)
    #expect(reading.theme == Self.brand)
    #expect(reading.cellPixelMetrics == .init(width: 11, height: 23, source: .reported))
    #expect(reading.pointer == Self.finePointer)
  }

  // MARK: - A host that states only its size

  @Test("a host that states only its size gets the fallback colours and the estimated cell")
  func sizeOnlyHost() throws {
    let host = SizeOnlyHost()
    let reading = try reading(on: host)
    #expect(reading.size == .init(width: 12, height: 2))
    #expect(reading.appearance == .fallback)
    #expect(reading.theme == nil)
    #expect(reading.cellPixelMetrics == .estimated)
    #expect(reading.pointer == .cellOnly)
    #expect(reading.backgroundInk == TerminalAppearance.fallback.backgroundColor)
    #expect(!host.supportsUserExit)
  }

  // MARK: - A scene session

  @Test("the first frame of a scene session has the host's values")
  func sceneSession() async throws {
    let host = StatedTerminal(
      capabilityProfile: .trueColor, appearance: Self.paper, theme: Self.brand,
      graphicsCapabilities: .init(cellPixelSize: .init(width: 11, height: 23)))
    var readings: [HostEnvironmentReading] = []
    _ = try await runTestSceneSession(
      scene: WindowGroup("Probe") { HostEnvironmentProbe { readings.append($0) } },
      sessionName: "probe", host: host, inputReader: ClosedKeyboard())
    let first = try #require(readings.first)
    #expect(first.appearance == Self.paper)
    #expect(first.theme == Self.brand)
    #expect(first.cellPixelMetrics == .init(width: 11, height: 23, source: .reported))
    #expect(readings.allSatisfy { $0 == first })
  }
}

private final class StatedTerminal: TerminalHost {
  let surfaceSize = CellSize(width: 24, height: 4)
  let capabilityProfile: TerminalCapabilityProfile
  let appearance: TerminalAppearance
  let theme: Theme?
  let graphicsCapabilities: TerminalGraphicsCapabilities
  let pointerInputCapabilities: PointerInputCapabilities
  private(set) var output = ""

  init(
    capabilityProfile: TerminalCapabilityProfile, appearance: TerminalAppearance,
    theme: Theme? = nil, graphicsCapabilities: TerminalGraphicsCapabilities = .none,
    pointerInputCapabilities: PointerInputCapabilities = .cellOnly
  ) {
    self.capabilityProfile = capabilityProfile
    self.appearance = appearance
    self.theme = theme
    self.graphicsCapabilities = graphicsCapabilities
    self.pointerInputCapabilities = pointerInputCapabilities
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func writeInvalidatingBaseline(_ output: String) throws { self.output += output }
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}
}

/// An in-memory raster host in the role that a browser transport has.
private final class BrowserStandIn: SemanticFrameHost, LayoutConfigurationHost {
  private let host: NativeRasterHost

  init(_ host: NativeRasterHost) { self.host = host }

  var surfaceSize: CellSize { host.surfaceSize }

  func captureHostLayoutConfiguration() -> HostLayoutConfiguration {
    host.captureHostLayoutConfiguration()
  }

  func present(_ frame: SemanticFrame) throws -> HostOutputMetrics {
    .rasterHostMetrics(for: frame.raster, damage: frame.rasterDamage)
  }
}

private final class SizeOnlyHost: SemanticFrameHost {
  let surfaceSize = CellSize(width: 12, height: 2)

  func present(_ frame: SemanticFrame) throws -> HostOutputMetrics {
    .rasterHostMetrics(for: frame.raster, damage: frame.rasterDamage)
  }
}

private struct FixedTerminalController: TerminalControlling {
  func isATTY(_: Int32) -> Bool { true }
  func enterRawMode(input _: Int32, output _: Int32) throws -> TerminalModeSnapshot {
    TerminalModeSnapshot()
  }
  func restore(_: TerminalModeSnapshot, input _: Int32, output _: Int32) throws {}
  func windowSize(of _: Int32) throws -> CellSize { CellSize(width: 30, height: 4) }
  func cellPixelSize(of _: Int32) throws -> PixelSize? { PixelSize(width: 7, height: 15) }
  func write(_: String, to _: Int32) throws {}
  func read(from _: Int32, maxBytes _: Int, timeoutMilliseconds _: Int) throws -> [UInt8] { [] }
}

private final class ClosedKeyboard: InputReading {
  func events() -> AsyncStream<KeyPress> { AsyncStream { $0.finish() } }
}

extension HostEnvironmentTests {
  @Test("Focus and theme notices refresh the wrapped host and the committed environment")
  func desktopNotifications() throws {
    let session = "\u{1B}[?1004;2$y\u{1B}[?2031;2$y\u{1B}[?62;4c"
    let controller = ProtocolMockTerminalController(readResponses: [
      Array(session.utf8), Array("\u{1B}]10;rgb:00/00/00\u{7}".utf8),
      Array("\u{1B}]11;rgb:ff/ff/ff\u{7}".utf8),
    ])
    let device = POSIXTerminalHost(
      inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .init(width: 80, height: 24),
      controller: controller, environment: ["TERM": "xterm-256color", "LANG": "en_US.UTF-8"],
      keyboardReporting: .classic)
    device.capabilityProbe.hasProbedAppearance = true
    let host = SharedSceneHost(
      terminal: TerminalReaderHost(terminal: device, enabled: false), terminalIsAttached: true)
    try host.enterSession()
    defer { try? host.exitSession() }
    let root = Identity(components: ["WindowAppearance"])
    var readings: [HostEnvironmentReading] = []
    let loop = SwiftTUIRuntime.RunLoop(
      rootIdentity: root, host: host, terminalInputReader: InputReader(),
      sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [root]),
      focusTracker: FocusTracker(invalidationIdentities: [root]),
      viewBuilder: .init { _ in HostEnvironmentProbe { readings.append($0) } })
    defer { loop.endManuallyDrivenSession() }
    var frames = 0
    loop.scheduler.requestInvalidation(of: [root])
    try loop.renderPendingFramesSync(acquiredFrames: &frames)
    let initial = try #require(readings.last)
    var parser = TerminalInputParser()
    func replay(_ bytes: String) throws -> HostEnvironmentReading {
      let events = bytes.utf8.flatMap { parser.feed([$0]) }
      try #require(events.count == 1)
      for event in events { loop.handle(.input(event, origin: .terminal)) }
      try loop.renderPendingFramesSync(acquiredFrames: &frames)
      return try #require(readings.last)
    }
    let inactive = try replay("\u{1B}[O")
    let ordinary = initial.appearance.synthesizedTheme()
    #expect(inactive.theme?.tint == ordinary.tint.mixed(with: ordinary.background, amount: 0.45))
    #expect(
      inactive.theme?.selection == ordinary.selection.mixed(with: ordinary.background, amount: 0.45)
    )
    let active = try replay("\u{1B}[I")
    #expect(active.theme == initial.theme)
    let changed = try replay("\u{1B}[?997;2n")
    #expect(changed.appearance.backgroundColor == .white)
    #expect(changed.appearance != initial.appearance)
    #expect(controller.writes.contains("\u{1B}]11;?\u{7}"))
    try host.exitSession()
    let cleanup = try #require(controller.writes.last)
    #expect(cleanup.contains("\u{1B}[?2031l"))
    #expect(cleanup.contains("\u{1B}[?1004l"))
  }
}

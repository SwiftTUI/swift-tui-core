import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime

#if canImport(Darwin) || canImport(Glibc)
  import Dispatch
  @_spi(Testing) import SwiftTUITestSupport
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Host-side Kitty keyboard protocol enablement, including the probe
/// (`CSI ? u` piggybacking `CSI c`), the flag push after entering the
/// alternate screen, and the pop before leaving it.
@MainActor
@Suite
struct TerminalKittyKeyboardProtocolTests {
  @Test("Modified F12 and Control+Command never become reader mode or reader exit commands")
  func readerGuards() throws {
    let controller = ProtocolMockTerminalController()
    let terminal = makeHost(controller: controller)
    let host = TerminalReaderHost(terminal: terminal, enabled: false)
    let input = TerminalReaderInput(source: InputReader(), host: host)
    let modified = InputEvent.key(.functionKey(12), modifiers: .command)
    #expect(try input.process(modified).events == [modified])
    #expect(!host.isReading)
    _ = try input.process(.key(.functionKey(12)))
    #expect(host.isReading)
    for modifier in [EventModifiers.command, .meta, .hyper, .shift, .alt] {
      let result = try input.process(.key(.character("c"), modifiers: [.ctrl, modifier]))
      #expect(!result.exit && result.events.isEmpty)
    }
    #expect(try input.process(.key(.character("c"), modifiers: .ctrl)).exit)
  }

  @Test("reader commands use base letters only when the primary chord is unbound")
  func readerBaseLetters() throws {
    let host = TerminalReaderHost(
      terminal: makeHost(controller: ProtocolMockTerminalController()), enabled: true)
    let input = TerminalReaderInput(source: InputReader(), host: host)
    func control(_ primary: Character, _ base: Character) -> InputEvent {
      .key(
        KeyPress(.character(primary), modifiers: .ctrl, metadata: .init(baseKey: .character(base))))
    }
    _ = try input.process(.key(.character("ф")))
    #expect(host.commandIsBeingTyped)
    #expect(try !input.process(control("в", "d")).exit)
    #expect(try !input.process(control("г", "u")).exit)
    #expect(!host.commandIsBeingTyped)
    #expect(try !input.process(control("u", "c")).exit)
    #expect(try input.process(control("в", "d")).exit)
    #expect(try input.process(control("с", "c")).exit)
  }

  @Test("reader mode retains terminal history, suppresses probes and restores normal input on exit")
  func readerMode() throws {
    let controller = ProtocolMockTerminalController(readResponses: [])
    let host = makeHost(controller: controller)
    host.readerMode = true
    try host.enterSession()
    try host.exitSession()
    let output = controller.writes.joined()
    #expect(output.contains("\u{001B}[?2004h"))
    #expect(output.contains("\u{001B}[?2004l"))
    #expect(!output.contains("1049") && !output.contains("1002") && !output.contains("[2J"))
    #expect(!output.contains("[?u"))
  }

  private static func report(_ flags: Int) -> [UInt8] {
    Array("\u{1B}[?\(flags)u\u{1B}[?62;4c".utf8)
  }
  private static let query = "\u{1B}[?u\u{1B}[c"
  private static let outputQuery =
    TerminalInputCapabilityQuery.sessionQueries + TerminalInputCapabilityQuery.widthQueries
  private static let push5 = "\u{1B}[>5u"
  private static let push1 = "\u{1B}[>1u"
  private static let pop = "\u{1B}[<u"
  private static let flagsReportWithDeviceAttributes = Array(
    "\u{001B}[?1u\u{001B}[?62;4c".utf8
  )
  private static let deviceAttributesOnly = Array("\u{001B}[?62;4c".utf8)

  @Test("A bytewise startup exchange reaches the last reply and preserves interleaved keys")
  func bytewiseSessionReports() throws {
    let reply =
      "a\u{1B}P>|rex 1.0.1\u{1B}\\\u{1B}P1+r524742=38\u{1B}\\"
      + "\u{1B}[?2026;2$y\u{1B}[?2027;1$y\u{1B}[?2031;2$y\u{1B}[?1004;2$y"
      + "\u{1B}[6;16;8t\u{1B}[4;384;640t\u{1B}[?1006;2$y\u{1B}[?1016;2$y"
      + "\u{1B}[2;2R\u{1B}[3;3R\u{1B}[4;3Rb\u{1B}[?0u\u{1B}[?62;22c"
    let pixelReport = "\u{1B}[?1016;2$y"
    let controller = ProtocolMockTerminalController(
      readResponses: (reply + pixelReport).utf8.map { [$0] })
    let host = makeHost(controller: controller)
    let bytes = host.inputCapabilityReply(
      to: .session(includingKeyboardFlags: true, measureWidths: true))
    #expect(bytes == Array(reply.utf8))
    let reports = try #require(parseSessionReports(from: bytes))
    #expect(reports.terminalVersionReply?.name == "rex")
    #expect(reports.supportsDirectColor == true)
    #expect(reports.cellPixelSize == PixelSize(width: 8, height: 16))
    #expect(reports.textAreaPixelSize == PixelSize(width: 640, height: 384))
    #expect(reports.modeReplies[1006] == .reset)
    #expect(reports.modeReplies[1016] == .reset)
    #expect(reports.widthReplies == [2: 1, 3: 2, 4: 2])
    #expect(reports.keyboardFlagsReply == 0)
    var live = TerminalInputParser()
    #expect(live.feed(bytes) == [.key(.character("a")), .key(.character("b"))])
    #expect(host.inputCapabilityReply(to: .decPrivateMode(mode: 1016)) == Array(pixelReport.utf8))
  }

  @Test("Startup only trusts well-formed, top-level geometry and mode replies before DA1")
  func framedGeometryAndMouse() throws {
    let fake =
      "\u{1B}[6;16;8t\u{1B}[4;384;640t\u{1B}[?1006;2$y\u{1B}[?1016;2$y"
      + "\u{1B}P1+r524742=38\u{1B}\\"
    for reply in [
      "\u{1B}[200~" + fake + "\u{1B}[201~", "\u{1B}]0;" + fake, "\u{1B}[?62;4c" + fake,
      "\u{1B}[6;0;8t\u{1B}[6;1;1025t\u{1B}[6;1;;2t\u{1B}[4;65536;1t\u{1B}[4;20;20;20t",
      "\u{1B}[?1006;22$y\u{1B}[?1016;5$y\u{1B}P1+r524742=38",
    ] {
      let bytes = Array(reply.utf8)
      let reports = try #require(parseSessionReports(from: bytes))
      #expect(reports.cellPixelSize == nil)
      #expect(reports.textAreaPixelSize == nil)
      #expect(reports.modeReplies[1006] == nil)
      #expect(parseDECPrivateModeReport(from: bytes, mode: 1016) == nil)
      #expect(reports.supportsDirectColor == nil)
    }
    let request = TerminalInputCapabilityQuery.session(
      includingKeyboardFlags: false, measureWidths: false, includingMouse: false
    ).request
    #expect(!request.contains("?1006$p") && !request.contains("?1016$p"))
    #expect(request.contains("\u{1B}[16t\u{1B}[14t") && request.contains("\u{1B}P+q524742\u{1B}\\"))
  }

  @Test("The RGB reply must name the requested capability and describe direct color")
  func directColorReports() throws {
    let cases: [(String, Bool?)] = [
      ("1+r524742", true), ("1+r524742=38", true), ("1+r524742=382f382F38", true),
      ("1+r524742=353f36", nil), ("1+r524742=352F362F35", false), ("0+r524742", false),
      ("1+r524742=", nil), ("1+r524742=38FF", nil), ("1+r524742=383", nil),
      ("1+r524742=382F38", nil), ("1+r524741=38", nil), ("0+r", nil),
    ]
    for (payload, expected) in cases {
      let bytes = Array("\u{1B}P\(payload)\u{1B}\\".utf8)
      let reports = try #require(parseSessionReports(from: bytes))
      #expect(reports.supportsDirectColor == expected, "\(payload)")
    }
  }

  @Test("A gap in a local reply preserves the terminal's refusal of passive motion")
  func partialLocalSessionReply() throws {
    let first = Array("\u{1B}[?1006;2$y\u{1B}[?100".utf8)
    let last = Array("3;4$y".utf8) + Self.deviceAttributesOnly
    let controller = ProtocolMockTerminalController(readResponses: [first, [], last])
    let host = makeHost(controller: controller)
    let bytes = host.inputCapabilityReply(
      to: .session(includingKeyboardFlags: true, measureWidths: false))
    let reports = try #require(parseSessionReports(from: bytes))
    #expect(reports.modeReplies[1006]?.canEnable == true)
    #expect(reports.modeReplies[1003]?.canEnable == false)
    #expect(controller.readTimeouts.value == [60, 20, 20])
  }

  @Test("Remote startup and keyboard readback both tolerate an empty first poll")
  func remoteSessionTimeouts() {
    let controller = ProtocolMockTerminalController(
      readResponses: [[], Self.report(0), [], Self.report(5)])
    let host = makeHost(controller: controller, environment: ["SSH_TTY": "/dev/pts/1"])
    let first = host.inputCapabilityReply(
      to: .session(includingKeyboardFlags: true, measureWidths: false))
    #expect(first == Self.report(0))
    #expect(host.inputCapabilityReply(to: .kittyKeyboardFlags) == Self.report(5))
    #expect(controller.readTimeouts.value == [250, 20, 250, 20])
  }

  @Test("A live pane refines mouse support and supplies missing PTY cell metrics before input")
  func sessionMouseResolution() throws {
    let cell = "\u{1B}[6;16;8t"
    let area = "\u{1B}[4;384;640t"
    let sgr = "\u{1B}[?1006;2$y"
    let pixels = "\u{1B}[?1016;2$y"
    let kitty = "\u{1B}P>|kitty(0.45.0)\u{1B}\\"
    let cases: [(String, String, Bool, Bool)] = [
      ("unknown", sgr + pixels + cell, true, true),
      ("unknown", pixels + area, true, true),
      ("unknown", kitty + cell, true, true),
      ("unknown", sgr + pixels, true, false),
      ("unknown", sgr + pixels + "\u{1B}[4;385;640t", true, false),
      ("xterm-kitty", cell + "\u{1B}[?1016;4$y", true, false),
      ("xterm-kitty", cell + "\u{1B}[?1006;0$y", false, false),
      ("tmux-256color", kitty + cell, true, false),
      ("tmux-256color", cell + sgr + pixels, true, true),
    ]
    for (term, reply, mouse, pixel) in cases {
      let controller = ProtocolMockTerminalController(
        readResponses: [Array(reply.utf8) + Self.deviceAttributesOnly])
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .zero,
        controller: controller, environment: ["TERM": term], keyboardReporting: .classic)
      host.capabilityProbe.hasProbedAppearance = true
      try host.enterSession()
      let pointer = host.captureHostLayoutConfiguration().pointer
      #expect(host.capabilityProfile.supportsMouseReporting == mouse)
      #expect(pointer.supportsHover == mouse)
      #expect(pointer.supportsSubCellLocation == pixel)
      if pixel {
        #expect(
          host.resolvedInputCapabilities.mouseCoordinateMode
            == .pixels(
              metrics: .init(width: 8, height: 16, source: .reported), source: .terminalPixels))
      }
      #expect(controller.readTimeouts.value == [60])
      try host.exitSession()
      let output = controller.writes.joined()
      #expect(output.contains("\u{1B}[?1006h") == mouse)
      #expect(output.contains("\u{1B}[?1016h") == pixel)
      #expect(output.contains("\u{1B}[?1016l") == pixel)
      #expect(host.graphicsCapabilities.cellPixelSize == nil)
    }
  }

  @Test("Hover and pixel precision require independent evidence")
  func mouseMotionPolicy() throws {
    for supported in [false, true] {
      let reply =
        "\u{1B}[?1003;4$y\u{1B}[?1006;2$y\u{1B}[6;16;8t"
        + (supported ? "\u{1B}[?1016;2$y" : "")
      let controller = ProtocolMockTerminalController(
        readResponses: [Array(reply.utf8) + Self.deviceAttributesOnly])
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1, fallbackSize: .zero,
        controller: controller, environment: ["TERM": "xterm-kitty"],
        pointerPrecisionPolicy: .useHostSubCellWhenAvailable)
      host.capabilityProbe.hasProbedAppearance = true
      try host.setPointerHoverEnabled(true)
      try host.enterSession()
      #expect(host.pointerInputCapabilities.supportsSubCellLocation == supported)
      #expect(!host.pointerInputCapabilities.supportsHover)
      try host.setPointerHoverEnabled(false)
      try host.setPointerHoverEnabled(true)
      try host.exitSession()
      let output = controller.writes.joined()
      #expect(output.contains("\u{1B}[?1003$p"))
      #expect(output.contains("\u{1B}[?1002h"))
      #expect(!output.contains("\u{1B}[?1003h") && !output.contains("\u{1B}[?1003l"))
    }
  }

  @Test("Direct color upgrades only an enabled palette and keeps launch preferences")
  func liveColorPolicy() throws {
    let rgb = try #require(parseSessionReports(from: Array("\u{1B}P1+r524742=38\u{1B}\\".utf8)))
    let unsupported = try #require(
      parseSessionReports(from: Array("\u{1B}P0+r524742\u{1B}\\".utf8)))
    let disabled = TerminalCapabilityProfile.detect(
      environment: ["TERM": "xterm", "NO_COLOR": "1"], isTTY: true)
    for profile in [disabled, .ansi256.applying(.init(color: .never)), .previewUnicode] {
      #expect(profile.negotiated(rgb, measuredWidths: false, environment: [:]) == profile)
    }
    for profile in [TerminalCapabilityProfile.ansi16, .ansi256] {
      let live = profile.negotiated(rgb, measuredWidths: false, environment: [:])
      #expect(live.colorLevel == .trueColor)
      #expect(profile.negotiated(unsupported, measuredWidths: false, environment: [:]) == profile)
    }
  }

  @Test("Desktop capability replies share one startup budget and restore only newly enabled modes")
  func desktopSessionReports() throws {
    let reply =
      "\u{1B}P>|ghostty 1.2.1\u{1B}\\"
      + "\u{1B}[?2027;2$y\u{1B}[?2031;1$y\u{1B}[?1004;2$y"
      + "\u{1B}[2;2R\u{1B}[3;3R\u{1B}[4;5R"
    let controller = ProtocolMockTerminalController(
      readResponses: [Array(reply.utf8) + Self.deviceAttributesOnly])
    let host = POSIXTerminalHost(
      inputFileDescriptor: 0, outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24), controller: controller,
      environment: ["TERM": "xterm-256color", "LANG": "en_US.UTF-8"], keyboardReporting: .classic)
    host.capabilityProbe.hasProbedAppearance = true
    let initial = host.capabilityProfile
    try host.enterSession()
    let profile = host.capabilityProfile
    #expect(profile.terminalName == "ghostty")
    #expect(profile.terminalVersion == "1.2.1")
    #expect(profile.supportsHyperlinks && profile.supportsSynchronizedOutput)
    #expect(profile.canvasGlyphs == .octants)
    #expect(profile.glyphTier == .legacy)
    #expect(profile.graphemeClustering == true)
    #expect(profile.reportsWindowFocus && profile.reportsThemeChanges)
    #expect(profile.ambiguousCharacterWidth == 1)
    #expect(profile.variationSequenceWidth == 2)
    #expect(profile.joinedEmojiWidth == 4)
    #expect(controller.readTimeouts.value == [60])
    let startup = controller.writes.joined()
    #expect(startup.contains("\u{1B}[>q"))
    #expect(startup.split(separator: "\u{1B}[6n\u{1B}[2K").count == 4)
    #expect(startup.contains("\u{1B}[?2027h\u{1B}[?1004h"))
    #expect(!startup.contains("\u{1B}[?2031h"))
    try host.exitSession()
    let reset = try #require(controller.writes.last)
    #expect(reset.contains("\u{1B}[?2027l\u{1B}[?1004l"))
    #expect(!reset.contains("\u{1B}[?2031l"))
    #expect(host.capabilityProfile == initial)
  }

  @Test("Identification and CPR respect envelopes, DA1, unsupported modes and silence")
  func framedSessionReports() throws {
    let initial = TerminalCapabilityProfile.detectPOSIXTerminal(
      environment: ["TERM": "xterm-256color", "LANG": "en_US.UTF-8"], isTTY: true)
    func profile(_ reply: String) throws -> TerminalCapabilityProfile {
      let reports = try #require(parseSessionReports(from: Array(reply.utf8)))
      return initial.negotiated(reports, measuredWidths: true, environment: [:])
    }
    #expect(try profile("") == initial)
    let fake = "\u{1B}P>|rex 1.0.1\u{1B}\\\u{1B}[2;3R\u{1B}[?2027;2$y"
    #expect(try profile("\u{1B}[200~" + fake + "\u{1B}[201~") == initial)
    #expect(try profile("\u{1B}[?62;4c" + fake) == initial)
    let rex = try profile(fake)
    #expect(rex.terminalName == "rex")
    #expect(rex.supportsHyperlinks && rex.supportsSynchronizedOutput)
    #expect(rex.ambiguousCharacterWidth == 2)
    #expect(rex.variationSequenceWidth == nil)
    let kitty = try profile("\u{1B}P>|kitty(0.45.0)\u{1B}\\\u{1B}[?2027;0$y\u{1B}[4;3R")
    #expect(kitty.terminalVersion == "0.45.0")
    #expect(kitty.canvasGlyphs == .sextants)
    #expect(kitty.graphemeClustering == false)
    #expect(kitty.joinedEmojiWidth == 2)
  }

  @Test("The session's mode 2026 reply overrides only the synchronized-output heuristic")
  func synchronizedOutputNegotiation() throws {
    let cases: [(term: String, reply: String, supported: Bool)] = [
      ("xterm-256color", "\u{1B}[?2026;2$y", true),
      ("xterm-256color", "\u{1B}[?2026;1$y", true),
      ("xterm-256color", "\u{1B}[?2026;3$y", true),
      ("xterm-kitty", "\u{1B}[?2026;0$y", false),
      ("xterm-kitty", "\u{1B}[?2026;4$y", false),
      ("xterm-kitty", "", true),
      ("xterm-256color", "", false),
      ("xterm-256color", "\u{1B}[?1016;2$y", false),
      ("xterm-256color", "\u{1B}[?2026;12$y", false),
      ("xterm-256color", "\u{1B}[200~\u{1B}[?2026;2$y\u{1B}[201~", false),
      ("xterm-256color", "\u{1B}]0;\u{1B}[?2026;2$y\u{7}", false),
      ("xterm-256color", "\u{1B}[?62;4c\u{1B}[?2026;2$y", false),
    ]
    for (term, reply, supported) in cases {
      let controller = ProtocolMockTerminalController(
        readResponses: reply.isEmpty ? [] : [Array(reply.utf8) + Self.deviceAttributesOnly])
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1,
        fallbackSize: .init(width: 80, height: 24), controller: controller,
        environment: ["TERM": term], keyboardReporting: .classic)
      host.capabilityProbe.hasProbedAppearance = true
      let initial = host.capabilityProfile
      try host.enterSession()
      defer { try? host.exitSession() }
      #expect(controller.writes.contains(Self.outputQuery + "\u{1B}[c"))
      // A DA1 response and complete silence both end the first poll.
      #expect(controller.readTimeouts.value == [60])
      #expect(host.capabilityProfile.supportsSynchronizedOutput == supported)
      #expect(host.capabilityProfile.supportsHyperlinks == initial.supportsHyperlinks)
      let metrics = try host.present(
        RasterSurface(size: .init(width: 4, height: 1), lines: ["test"]))
      try host.drainPendingOutput()
      #expect(metrics.usedSynchronizedOutput == supported)
      let output = try #require(controller.writes.last)
      #expect(output.hasPrefix(TerminalEscapeSequences.beginSynchronizedOutput) == supported)
      #expect(output.hasSuffix(TerminalEscapeSequences.endSynchronizedOutput) == supported)
      try host.exitSession()
      #expect(host.capabilityProfile == initial)
    }
  }

  @Test("One startup exchange per screen handles split replies, silence and a new terminal")
  func synchronizedOutputReentry() throws {
    let reply = Array("\u{1B}[?2026;2$y".utf8) + Self.deviceAttributesOnly
    let controller = ProtocolMockTerminalController(readResponses: reply.map { [$0] } + [[]])
    let host = POSIXTerminalHost(
      inputFileDescriptor: 0, outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24), controller: controller,
      environment: ["TERM": "xterm-256color"])
    host.capabilityProbe.hasProbedAppearance = true
    try host.enterSession()
    defer { try? host.exitSession() }
    #expect(host.capabilityProfile.supportsSynchronizedOutput)
    try host.setReaderMode(true)
    #expect(!host.capabilityProfile.supportsSynchronizedOutput)
    try host.setReaderMode(false)
    #expect(!host.capabilityProfile.supportsSynchronizedOutput)
    #expect(
      controller.writes.filter { $0.contains(Self.outputQuery) }
        == Array(repeating: Self.outputQuery + Self.query, count: 2))
  }

  @Test("Explicit capabilities, reader mode and dumb terminals skip the mode 2026 query")
  func synchronizedOutputOptOut() throws {
    let cases: [(String, TerminalCapabilityProfile?, Bool)] = [
      ("xterm-256color", .previewUnicode, false),
      ("dumb", nil, false), ("xterm-256color", nil, true),
    ]
    for (term, profile, reader) in cases {
      let controller = ProtocolMockTerminalController()
      let host = POSIXTerminalHost(
        inputFileDescriptor: 0, outputFileDescriptor: 1,
        fallbackSize: .init(width: 80, height: 24), controller: controller,
        capabilityProfile: profile, environment: ["TERM": term])
      host.readerMode = reader
      host.capabilityProbe.hasProbedAppearance = true
      try host.enterSession()
      try host.exitSession()
      #expect(!controller.writes.joined().contains(Self.outputQuery))
    }
  }

  @Test("Supporting terminals get the enhancement push after the alternate screen")
  func supportingTerminalGetsPush() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.report(0), Self.report(5)]
    )
    let host = makeHost(controller: controller)

    try host.enterSession()
    #expect(host.keyboardFlags == 5)
    #expect(host.resolvedInputCapabilities.keyboardProtocol == .kitty)
    try host.exitSession()
    #expect(host.resolvedInputCapabilities.keyboardProtocol == .classic)

    let output = controller.writes.joined()
    let altScreenRange = try #require(output.firstLiteralRange(of: "\u{001B}[?1049h"))
    let pushRange = try #require(output.firstLiteralRange(of: Self.push5))
    #expect(altScreenRange.upperBound <= pushRange.lowerBound)
  }

  @Test("Disabling raw mode pops the enhancement before leaving the alternate screen")
  func exitSessionPopsBeforeAlternateScreenExit() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.report(0), Self.report(5)]
    )
    let host = makeHost(controller: controller)

    try host.enterSession()
    try host.exitSession()

    let output = controller.writes.joined()
    let popRange = try #require(output.firstLiteralRange(of: "\u{001B}[<u"))
    let exitRange = try #require(output.firstLiteralRange(of: "\u{001B}[?1049l"))
    #expect(popRange.upperBound <= exitRange.lowerBound)
  }

  @Test("Terminals without the protocol get no push and no pop")
  func unsupportingTerminalGetsNoPush() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.deviceAttributesOnly]
    )
    let host = makeHost(controller: controller)

    try host.enterSession()
    try host.exitSession()

    let output = controller.writes.joined()
    // The probe itself ran (DA-terminated), but no flags were pushed.
    #expect(output.contains("\u{001B}[?u"))
    #expect(!output.contains(Self.push5))
    #expect(!output.contains("\u{001B}[<u"))
  }

  @Test("SWIFTTUI_KITTY_KEYBOARD=0 suppresses the probe entirely")
  func killSwitchSuppressesProbe() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.report(0), Self.report(5)]
    )
    let host = makeHost(
      controller: controller,
      environment: ["TERM": "xterm-kitty", "SWIFTTUI_KITTY_KEYBOARD": "0"]
    )

    try host.enterSession()
    try host.exitSession()

    let output = controller.writes.joined()
    #expect(!output.contains("\u{001B}[?u"))
    #expect(!output.contains(Self.push5))
  }

  @Test("Terminal multiplexers suppress the probe (tmux owns the panes)")
  func multiplexerSuppressesProbe() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.report(0), Self.report(5)]
    )
    let host = makeHost(
      controller: controller,
      environment: ["TERM": "xterm-kitty", "TMUX": "/tmp/tmux-1000/default,42,0"]
    )

    try host.enterSession()
    try host.exitSession()

    let output = controller.writes.joined()
    #expect(!output.contains("\u{001B}[?u"))
    #expect(!output.contains(Self.push5))
  }

  @Test(
    "Orderly exit ends synchronized output only after an incomplete frame", arguments: [0, 1, 2])
  func synchronizedOutputCleanup(failure: Int) throws {
    let controller = ProtocolMockTerminalController()
    let host = POSIXTerminalHost(
      inputFileDescriptor: 0, outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24), controller: controller,
      capabilityProfile: .init(
        glyphLevel: .unicode, colorLevel: .none, emitsStyleEscapeSequences: false,
        supportsSynchronizedOutput: true),
      environment: ["TERM": "xterm-kitty"], keyboardReporting: .classic)
    host.capabilityProbe.hasProbedAppearance = true
    try host.enterSession()
    defer { try? host.exitSession() }
    let frame = RasterSurface(size: .init(width: 4, height: 1), lines: ["test"])
    controller.failNextFrame.value = failure != 0
    _ = try host.present(frame)
    if failure != 0 {
      #expect(throws: TerminalHostError.self) { try host.drainPendingOutput() }
    }
    if failure == 2 { _ = try host.present(frame) }
    try host.exitSession()
    let reset = try #require(controller.writes.last)
    #expect(reset.contains(TerminalEscapeSequences.exitAlternateScreen))
    #expect(reset.contains(TerminalEscapeSequences.endSynchronizedOutput) == (failure == 1))
    if failure == 0 {
      let endings = controller.writes.filter {
        $0.hasSuffix(TerminalEscapeSequences.endSynchronizedOutput)
      }
      #expect(endings.count == 1)
    }
  }

  @Test("Crash-path reset bytes include the pop while pushed")
  func processExitResetIncludesPop() {
    let reset = TerminalEscapeSequences.processExitReset(
      mouseCoordinateMode: .cells,
      hoverEnabled: false,
      kittyKeyboardPushed: true
    )
    let popRange = reset.firstLiteralRange(of: "\u{001B}[<u")
    #expect(reset.hasPrefix(TerminalEscapeSequences.endSynchronizedOutput))
    let exitRange = reset.firstLiteralRange(of: "\u{001B}[?1049l")
    #expect(popRange != nil)
    #expect(exitRange != nil)
    if let popRange, let exitRange {
      #expect(popRange.upperBound <= exitRange.lowerBound)
    }

    let unpushed = TerminalEscapeSequences.processExitReset(
      mouseCoordinateMode: .cells,
      hoverEnabled: false,
      kittyKeyboardPushed: false
    )
    #expect(!unpushed.contains("\u{001B}[<u"))
  }

  @Test("Flags report parsing tolerates the piggybacked device attributes")
  func flagsReportParsing() {
    #expect(parseKittyKeyboardFlagsReport(from: Self.flagsReportWithDeviceAttributes) == 1)
    #expect(parseKittyKeyboardFlagsReport(from: Self.deviceAttributesOnly) == nil)
    #expect(parseKittyKeyboardFlagsReport(from: []) == nil)
    // DA arriving before the flags report must not mask it.
    #expect(
      parseKittyKeyboardFlagsReport(
        from: Array("\u{001B}[?62;4c\u{001B}[?5u".utf8)
      ) == 5
    )
  }

  @Test("Readback confirms a subset, retries one insufficient reply, or restores on timeout")
  func confirmFlags() throws {
    let query = Self.query
    let push5 = Self.push5
    let push1 = Self.push1
    let pop = Self.pop
    let first = query + push5 + query + pop
    let retry = first + push1 + query + pop
    let cases: [([Int], Int?, String)] = [
      ([], nil, query), ([0], nil, first), ([5, 1], 1, first), ([0, 5], 5, first),
      ([0, 4, 1], 1, retry), ([0, 4, 4], nil, retry), ([1, 0], nil, retry),
    ]
    for (replies, expected, trace) in cases {
      let controller = ProtocolMockTerminalController(readResponses: replies.map(Self.report))
      let host = makeHost(controller: controller)
      try host.enterSession()
      #expect(host.keyboardFlags == expected)
      #expect(
        host.resolvedInputCapabilities.keyboardProtocol == (expected == nil ? .classic : .kitty))
      try host.exitSession()
      #expect(keyboardTraffic(controller) == trace)
    }
  }

  @Test("A probe never starts inside queued paste or OSC bytes from a previous query")
  func pendingProbeInput() throws {
    let escape = "\u{1B}"
    for (start, end) in [
      ("\(escape)[200~", "\(escape)[201~"),
      ("\(escape)]5522;", "\(escape)\\"),
    ] {
      let controller = ProtocolMockTerminalController(readResponses: [
        Self.report(0), Self.report(5),
      ])
      let host = makeHost(controller: controller)
      let reader = InputReader()
      host.inputSuspensionGate = reader
      reader.replayProbeInput(Array(start.utf8))
      try host.enterSession()
      #expect(host.keyboardFlags == nil)
      try host.exitSession()
      #expect(keyboardTraffic(controller).isEmpty)
      reader.replayProbeInput(Self.report(0) + Array(end.utf8))
      // Complete queued input no longer prevents a fresh session's query.
      try host.enterSession()
      #expect(host.keyboardFlags == 5)
      try host.exitSession()
      #expect(keyboardTraffic(controller) == Self.query + Self.push5 + Self.query + Self.pop)
    }
  }

  @Test("A flags reply followed by a partial paste cannot start a speculative push")
  func pendingPasteBeforeReadback() throws {
    let controller = ProtocolMockTerminalController(readResponses: [
      Self.report(0) + Array("\u{1B}[200~".utf8), Self.report(5),
    ])
    let host = makeHost(controller: controller)
    let reader = InputReader()
    host.inputSuspensionGate = reader
    try host.enterSession()
    #expect(host.keyboardFlags == nil)
    try host.exitSession()
    #expect(keyboardTraffic(controller) == Self.query)
    #expect(reader.hasIncompleteEnvelope)
  }

  @Test("A hint only selects the decoder and never changes the terminal")
  func hintsAndClassic() throws {
    for hint in [nil, TerminalKeyboardProtocol.kitty, .xterm, .classic] {
      let controller = ProtocolMockTerminalController(readResponses: [Self.report(0)])
      let host = makeHost(controller: controller)
      host.keyboardReporting = hint == nil ? .classic : .kitty
      host.keyboardProtocolHint = hint
      try host.enterSession()
      #expect(host.resolvedInputCapabilities.keyboardProtocol == (hint ?? .classic))
      try host.exitSession()
      #expect(keyboardTraffic(controller).isEmpty)
    }
  }

  @Test("Multiplexers require an explicit pane-local query and a positive response")
  func multiplexerOptIn() throws {
    for environment in [["STY": "1234.session"], ["TERM": "tmux"], ["TERM": "screen-256color"]] {
      let controller = ProtocolMockTerminalController(readResponses: [
        Self.deviceAttributesOnly, Self.report(0), Self.report(5),
      ])
      let host = makeHost(controller: controller, environment: environment)
      try host.enterSession()
      try host.exitSession()
      #expect(keyboardTraffic(controller).isEmpty)
      host.keyboardReporting = .kitty
      try host.enterSession()
      #expect(host.keyboardFlags == nil)
      try host.exitSession()
      #expect(keyboardTraffic(controller) == Self.query)
      try host.enterSession()
      #expect(host.keyboardFlags == 5)
      try host.exitSession()
      #expect(
        keyboardTraffic(controller) == Self.query + Self.query + Self.push5 + Self.query + Self.pop)
      #expect(!controller.writes.joined().contains("\u{1B}P"))
    }
  }

  @Test("Reader switches restore the old screen and reprobe each new screen")
  func readerSwitch() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [0, 5, 0, 1].flatMap { Self.report($0).map { [$0] } })
    let host = makeHost(controller: controller)
    try host.enterSession()
    #expect(host.keyboardFlags == 5)
    try host.setReaderMode(true)
    #expect(host.keyboardFlags == nil)
    #expect(host.resolvedInputCapabilities.keyboardProtocol == .classic)
    let session = Self.query + Self.push5 + Self.query + Self.pop
    #expect(keyboardTraffic(controller) == session)
    try host.setReaderMode(false)
    #expect(host.keyboardFlags == 1)
    try host.exitSession()
    #expect(keyboardTraffic(controller) == session + session)
  }

  @Test("A failed push still restores its screen, a failed attribute restore never pops twice")
  func rollback() throws {
    let controller = ProtocolMockTerminalController(
      readResponses: [Self.report(0), Self.report(0), Self.report(5)])
    let host = makeHost(controller: controller)
    var crashPlans: [String] = []
    host.crashResetChanged = { crashPlans.append(String(decoding: $0, as: UTF8.self)) }
    controller.failNextPush.value = true
    #expect(throws: KittyMockFailure.self) { try host.enterSession() }
    #expect(keyboardTraffic(controller) == Self.query + Self.push5 + Self.pop)
    #expect(crashPlans.contains { $0.contains(Self.pop) })
    #expect(host.keyboardFlags == nil)
    try host.enterSession()
    controller.failNextRestore.value = true
    #expect(throws: KittyMockFailure.self) { try host.exitSession() }
    #expect(crashPlans.last?.isEmpty == true)
    try host.exitSession()
    let first = Self.query + Self.push5 + Self.pop
    #expect(keyboardTraffic(controller) == first + Self.query + Self.push5 + Self.query + Self.pop)
  }

  @Test("A query can only be answered outside another terminal envelope")
  func queryDemultiplexing() {
    let fake = "\u{1B}[?5u\u{1B}[?62;4c"
    for sample in [
      "\u{1B}[200~\(fake)\u{1B}[201~", "\u{1B}]5522;\(fake)\u{7}", "\u{1B}P\(fake)\u{1B}\\",
    ] {
      #expect(parseKittyKeyboardFlagsReport(from: Array(sample.utf8)) == nil)
      #expect(parseKittyKeyboardFlagsReport(from: Array(sample.utf8) + Self.report(0)) == 0)
    }
  }

  #if canImport(Darwin) || canImport(Glibc)
    @Test(
      "A real PTY replays keyboard and clipboard probe input once in wire order",
      .timeLimit(.minutes(1)))
    func interleavedPTY() async throws {
      var master: Int32 = -1
      var slave: Int32 = -1
      try #require(unsafe openpty(&master, &slave, nil, nil, nil) == 0)
      defer {
        _ = close(master)
        _ = close(slave)
      }
      var original = termios()
      try #require(unsafe tcgetattr(slave, &original) == 0)
      let environment = ["TERM": "xterm-256color", "LANG": "en_US.UTF-8"]
      let profile = TerminalCapabilityProfile.detect(environment: environment, isTTY: true)
        .applying(RuntimeConfiguration(glyphs: .ascii))
      let host = POSIXTerminalHost(
        inputFileDescriptor: slave, outputFileDescriptor: slave,
        detectedCapabilityProfile: profile, environment: environment)
      #expect(!host.capabilityProfile.supportsSynchronizedOutput)
      host.capabilityProbe.hasProbedAppearance = true
      let reader = InputReader(fileDescriptor: slave)
      host.inputSuspensionGate = reader
      let stream = reader.inputEvents()
      let received = LockedBox<[InputEvent]>([])
      let inputDone = AsyncEvent()
      let readDone = AsyncEvent()
      let writeDone = AsyncEvent()
      let collector = Task.detached {
        for await event in stream {
          received.withLock { $0.append(event) }
          if event == .key(.character("q")) { inputDone.fire() }
          if event == .key(.character("r")) { readDone.fire() }
          if event == .key(.character("s")) { writeDone.fire() }
        }
      }
      let drained = AsyncEvent()
      reader.setReadSourcesDrainedHandlerForTesting { drained.fire() }
      let peerDone = AsyncEvent()
      do {
        let peerReady = AsyncEvent()
        let startup = LockedBox("")
        let query = Self.query
        let osc = "\u{1B}]5522;"
        let st = "\u{1B}\\"
        let mime = "dGV4dC9wbGFpbg=="
        let read = "\(osc)type=read;\(mime)\(st)"
        let writeEnd = "\(osc)type=wdata\(st)"
        let replies = [
          (
            query,
            "a\u{1B}[1;9D\u{1B}P>|rex 1.0.1\u{1B}\\\u{1B}P1+r524742=38\u{1B}\\"
              + "\u{1B}[6;16;8t\u{1B}[?1006;2$y\u{1B}[?1016;2$y"
              + "\u{1B}[?2026;2$y\u{1B}[?0u\u{1B}[?62;4c"
          ),
          (query, "\u{1B}]5522;ignored\u{7}b\u{1B}[1;9C\u{1B}[?5u\u{1B}[?62;4c"),
          ("\u{1B}[?5522$p", "\u{1B}[1;9A\u{1B}[?5522;2$y"),
          (
            read,
            "\(osc)type=read:status=OK\(st)r"
              + "\(osc)type=read:status=DATA:mime=\(mime);eA==\(st)"
              + "\(osc)type=read:status=DONE\(st)"
          ),
          (writeEnd, "\(osc)type=write:status=DONE\(st)s"),
        ]
        DispatchQueue.global().async { [master] in
          defer { peerDone.fire() }
          peerReady.fire()
          for (marker, reply) in replies {
            guard let observed = Self.readPTY(master, through: marker) else { return }
            if marker == query { startup.withLock { $0 += observed } }
            var bytes = Array(reply.utf8)
            guard unsafe write(master, &bytes, bytes.count) == bytes.count else { return }
          }
        }
        await peerReady.wait()
        try host.enterSession()
        defer { try? host.exitSession() }
        // A newly opened PTY can report zero rows and columns. Width samples
        // need four rows and six columns to avoid wrapping.
        let size = host.surfaceSize
        let prefix =
          size.height >= 4 && size.width >= 6
          ? Self.outputQuery : TerminalInputCapabilityQuery.sessionQueries
        let mouse = "\u{1B}[?1006h\u{1B}[?1016h\u{1B}[?1002h"
        #expect(startup.value.hasSuffix(prefix + query + mouse + Self.push5 + query))
        #expect(host.capabilityProfile.supportsSynchronizedOutput)
        #expect(host.capabilityProfile.supportsHyperlinks)
        #expect(host.captureHostLayoutConfiguration().colorLevel == .trueColor)
        #expect(host.pointerInputCapabilities.supportsSubCellLocation)
        #expect(host.capabilityProfile.glyphLevel == .ascii)
        try #require(host.keyboardFlags == 5)
        var raw = termios()
        try #require(unsafe tcgetattr(slave, &raw) == 0)
        #expect(raw.c_iflag & tcflag_t(IXON | IXOFF) == 0)
        #expect(raw.c_lflag & tcflag_t(ISIG) == 0)
        var bytes = Array("\u{1B}[1;10D\u{1B}[200~line\r\u{1B}[1;9A\u{1B}[201~\u{1B}[?1uq".utf8)
        try #require(unsafe write(master, &bytes, bytes.count) == bytes.count)
        await inputDone.wait()
        try #require(try host.readClipboard() == "x")
        await readDone.wait()
        try #require(try host.writeEditorClipboard("x") == .confirmed)
        await peerDone.wait()
        await writeDone.wait()
        let cell = RasterCell(
          character: "X", style: .init(foregroundColor: .init(red: 0.2, green: 0.5, blue: 0.9)),
          hyperlink: "https://example.com")
        let metrics = try host.present(
          RasterSurface(size: .init(width: 1, height: 1), cells: [[cell]]))
        try host.drainPendingOutput()
        let frame = try #require(
          Self.readPTY(master, through: TerminalEscapeSequences.endSynchronizedOutput))
        #expect(metrics.usedSynchronizedOutput)
        #expect(frame.contains("38;2;"))
        #expect(frame.contains("\u{1B}]8;;https://example.com\u{1B}\\"))
        #expect(
          received.value == [
            .key(.character("a")), .key(.character("b")), .key(.arrowRight, modifiers: .command),
            .key(.arrowLeft, modifiers: [.shift, .command]),
            .paste(PasteEvent(content: "line\r\u{1B}[1;9A")), .key(.character("q")),
            .key(.arrowUp, modifiers: .command), .key(.character("r")), .key(.character("s")),
          ])
        try host.exitSession()
        let reset = try #require(Self.readPTY(master, through: "\u{1B}[?1049l"))
        #expect(
          reset.hasSuffix(
            TerminalEscapeSequences.processExitReset(
              mouseCoordinateMode: .pixels(
                metrics: .init(width: 8, height: 16, source: .reported), source: .terminalPixels),
              hoverEnabled: false, kittyKeyboardPushed: true,
              endingSynchronizedOutput: false)))
        var restored = termios()
        try #require(unsafe tcgetattr(slave, &restored) == 0)
        #expect(restored.c_iflag == original.c_iflag && restored.c_lflag == original.c_lflag)
      } catch {
        await peerDone.wait()
        collector.cancel()
        await drained.wait()
        throw error
      }
      collector.cancel()
      await drained.wait()
    }

    private nonisolated static func readPTY(_ peer: Int32, through marker: String) -> String? {
      var text = ""
      var bytes = [UInt8](repeating: 0, count: 1024)
      while !text.hasSuffix(marker) && text.utf8.count < 8_192 {
        var readiness = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
        guard unsafe poll(&readiness, 1, 1_000) == 1 else { return nil }
        let count = unsafe read(peer, &bytes, bytes.count)
        guard count > 0 else { return nil }
        text += String(decoding: bytes.prefix(count), as: UTF8.self)
      }
      return text
    }
  #endif

  private func keyboardTraffic(_ controller: ProtocolMockTerminalController) -> String {
    controller.writes.compactMap { write -> String? in
      if [Self.query, Self.push1, Self.push5].contains(write) { return write }
      return write.contains(Self.pop) ? Self.pop : nil
    }.joined()
  }

  private func makeHost(
    controller: ProtocolMockTerminalController,
    environment: [String: String] = ["TERM": "xterm-kitty"]
  ) -> POSIXTerminalHost {
    let host = POSIXTerminalHost(
      inputFileDescriptor: 0,
      outputFileDescriptor: 1,
      fallbackSize: .init(width: 80, height: 24),
      controller: controller,
      capabilityProfile: .trueColor,
      environment: environment
    )
    // The appearance detection's OSC queries run before the keyboard
    // probe and would consume the queued read responses; mark it probed
    // so the queue lines up with the keyboard flags query.
    host.capabilityProbe.hasProbedAppearance = true
    return host
  }
}

private enum KittyMockFailure: Error { case failure }

/// Minimal TTY mock for keyboard-protocol tests. Reports no cell pixel
/// metrics so `enterSession` skips the SGR-pixels mode probe and the
/// queued read responses line up with the keyboard flags query.
final class ProtocolMockTerminalController: TerminalControlling {
  private let queuedReadResponsesStorage: LockedBox<[[UInt8]]>
  let readTimeouts = LockedBox<[Int]>([])
  let size = LockedBox(CellSize(width: 80, height: 24))
  let failNextPush = LockedBox(false)
  let failNextFrame = LockedBox(false)
  let failNextRestore = LockedBox(false)
  private let writesStorage = LockedBox<[String]>([])

  private(set) var writes: [String] {
    get { writesStorage.value }
    set { writesStorage.value = newValue }
  }

  private let onWrite: (@Sendable (String) -> Void)?

  init(readResponses: [[UInt8]] = [], onWrite: (@Sendable (String) -> Void)? = nil) {
    self.onWrite = onWrite
    queuedReadResponsesStorage = LockedBox(readResponses)
  }

  func isATTY(_: Int32) -> Bool {
    true
  }

  func enterRawMode(input _: Int32, output _: Int32) throws -> TerminalModeSnapshot {
    TerminalModeSnapshot()
  }

  func restore(_: TerminalModeSnapshot, input _: Int32, output _: Int32) throws {
    if failNextRestore.value {
      failNextRestore.value = false
      throw KittyMockFailure.failure
    }
  }

  func windowSize(of _: Int32) throws -> CellSize { size.value }

  func cellPixelSize(of _: Int32) throws -> PixelSize? {
    nil
  }

  func write(_ output: String, to _: Int32) throws {
    if output.hasPrefix(TerminalEscapeSequences.beginSynchronizedOutput), failNextFrame.value {
      failNextFrame.value = false
      writesStorage.withLock { $0.append(TerminalEscapeSequences.beginSynchronizedOutput) }
      throw KittyMockFailure.failure
    }
    writesStorage.withLock { $0.append(output) }
    onWrite?(output)
    if output == "\u{1B}[>5u", failNextPush.value {
      failNextPush.value = false
      throw KittyMockFailure.failure
    }
  }

  func read(
    from _: Int32,
    maxBytes _: Int,
    timeoutMilliseconds: Int
  ) throws -> [UInt8] {
    readTimeouts.withLock { $0.append(timeoutMilliseconds) }
    return queuedReadResponsesStorage.withLock { queuedReadResponses in
      guard !queuedReadResponses.isEmpty else {
        return []
      }
      return queuedReadResponses.removeFirst()
    }
  }
}

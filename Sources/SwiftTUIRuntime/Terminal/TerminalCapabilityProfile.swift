public import SwiftTUIPrimitives

/// The terminal capabilities assumed when presenting a raster surface.
public struct TerminalCapabilityProfile: Equatable, Sendable {
  /// The glyph repertoire that the terminal output can use.
  public enum GlyphLevel: String, Equatable, Sendable {
    case ascii
    case unicode
  }

  /// The densest solid Canvas grid supported by this terminal. Unknown
  /// terminals and hand-built profiles use portable quadrant characters.
  package enum CanvasGlyphs: String, CaseIterable, Sendable {
    case quadrants, sextants, octants

    static func detect(term: String, environment: [String: String]) -> Self {
      if let value = environment[.canvasGlyphs], let forced = Self(rawValue: value) {
        return forced
      }
      // Some releases draw the octant range but omit the four single-corner
      // aliases in U+1CEA0...1CEAB. Require evidence for the whole repertoire.
      let program = environment["TERM_PROGRAM"]?.lowercased()
      switch TerminalFamily.resolve(term, program: program) {
      case .kitty: return .sextants
      case .ghostty:
        guard program == "ghostty", let version = environment["TERM_PROGRAM_VERSION"] else {
          return .sextants
        }
        let parts = version.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, let major = UInt(parts[0]), let minor = UInt(parts[1]) else {
          return .sextants
        }
        return (major, minor) >= (1, 2) ? .octants : .sextants
      default: return .quadrants
      }
    }
  }

  package var canvasGlyphs: CanvasGlyphs = .quadrants

  /// Name and version reported by XTVERSION. Absent on a silent terminal.
  public internal(set) var terminalName: String?
  public internal(set) var terminalVersion: String?
  /// Columns consumed by each startup sample before any mode changes.
  public internal(set) var ambiguousCharacterWidth: Int?
  public internal(set) var variationSequenceWidth: Int?
  public internal(set) var joinedEmojiWidth: Int?
  /// Whether mode 2027 is active. Silence leaves the existing grapheme default.
  public internal(set) var graphemeClustering: Bool?
  public internal(set) var reportsThemeChanges = false
  public internal(set) var reportsWindowFocus = false
  var hasExplicitTier = false
  var ambiguousWidth: RuntimeConfiguration.AmbiguousWidth = .probe

  var textWidthPolicy: TextWidthPolicy {
    // Unsupported DECRQM does not imply lack of clustering. Some terminals
    // cluster unconditionally. Prefer a measured advance to a negative reply.
    let joins = graphemeClustering == true || (joinedEmojiWidth.map { $0 <= 2 } ?? true)
    return TextWidthPolicy(
      wideAmbiguous: ambiguousWidth == .wide
        || (ambiguousWidth == .probe && ambiguousCharacterWidth == 2),
      joinsEmoji: joins, narrowVariation: variationSequenceWidth == 1)
  }

  /// Keep single-column control glyphs when Ambiguous characters draw wide.
  /// The terminal writer still preserves authored Unicode text.
  @_spi(Launch) public var layoutGlyphTier: GlyphTier {
    textWidthPolicy.wideAmbiguous ? .ascii : glyphTier
  }

  /// Scope one-shot measurement and rasterization to this terminal.
  @_spi(Launch) public func withTextMeasurement<Value>(_ body: () throws -> Value) rethrows -> Value
  {
    try TextWidthPolicy.$current.withValue(textWidthPolicy, operation: body)
  }

  /// The color repertoire that the terminal output can use.
  public typealias ColorLevel = HostColorLevel

  /// The host repertoire that views read before measurement. The default
  /// for a Unicode terminal is `.standard`. A user can choose another tier
  /// with `SWIFTTUI_GLYPHS` or with a runtime configuration.
  public var glyphTier: GlyphTier

  /// Whether the terminal writer must substitute non-ASCII characters.
  /// Setting this to `.unicode` restores the standard Unicode repertoire.
  public var glyphLevel: GlyphLevel {
    get { glyphTier == .ascii ? .ascii : .unicode }
    set { glyphTier = newValue == .ascii ? .ascii : .standard }
  }
  public var colorLevel: ColorLevel
  public var emitsStyleEscapeSequences: Bool
  public var supportsHyperlinks: Bool
  public var supportsMouseReporting: Bool
  // Older terminals may support SGR clicks and drags without passive motion.
  // Silence keeps the existing SGR fallback.
  var supportsMouseMotion = true
  public var supportsSynchronizedOutput: Bool
  /// Whether the terminal honors DECSTBM scroll regions with SU/SD (CSI r,
  /// CSI S, CSI T) — the vocabulary the verified scroll-region emission
  /// (R2.3) uses to translate a full-width band instead of repainting it.
  ///
  /// VT100-core, so detection defaults it **on** for any non-dumb TTY. Kept
  /// `package` (not public API): the explicit public initializer leaves it
  /// `false`, which keeps hand-built profiles — previews, fixtures, protocol
  /// stubs — byte-stable unless they opt in.
  package var supportsScrollRegions = false

  /// Creates a terminal capability profile explicitly.
  public init(
    glyphLevel: GlyphLevel,
    colorLevel: ColorLevel,
    emitsStyleEscapeSequences: Bool,
    supportsHyperlinks: Bool = false,
    supportsMouseReporting: Bool = false,
    supportsSynchronizedOutput: Bool = false
  ) {
    self.glyphTier = glyphLevel == .ascii ? .ascii : .standard
    self.colorLevel = colorLevel
    self.emitsStyleEscapeSequences = emitsStyleEscapeSequences
    self.supportsHyperlinks = supportsHyperlinks
    self.supportsMouseReporting = supportsMouseReporting
    self.supportsSynchronizedOutput = supportsSynchronizedOutput
  }

  /// A plain-text preview using the standard Unicode repertoire.
  public static let previewUnicode = Self(
    glyphLevel: .unicode,
    colorLevel: .none,
    emitsStyleEscapeSequences: false,
    supportsHyperlinks: false,
    supportsMouseReporting: false
  )

  /// A plain-text preview with ASCII output.
  ///
  /// To measure the ASCII control labels first, render the view with
  /// `ViewTestContext(glyphTier: TerminalCapabilityProfile.previewASCII.glyphTier)`.
  /// Applying the profile to an existing raster can only substitute within
  /// the columns the view has already occupied.
  public static let previewASCII = Self(
    glyphLevel: .ascii,
    colorLevel: .none,
    emitsStyleEscapeSequences: false,
    supportsHyperlinks: false,
    supportsMouseReporting: false
  )

  public static let ansi16 = Self(
    glyphLevel: .unicode,
    colorLevel: .ansi16,
    emitsStyleEscapeSequences: true,
    supportsHyperlinks: true,
    supportsMouseReporting: true
  )

  public static let ansi256 = Self(
    glyphLevel: .unicode,
    colorLevel: .ansi256,
    emitsStyleEscapeSequences: true,
    supportsHyperlinks: true,
    supportsMouseReporting: true
  )

  public static let trueColor = Self(
    glyphLevel: .unicode,
    colorLevel: .trueColor,
    emitsStyleEscapeSequences: true,
    supportsHyperlinks: true,
    supportsMouseReporting: true
  )

  /// Detects a capability profile from environment variables and TTY status.
  ///
  /// `SWIFTTUI_GLYPHS` selects `ascii`, `basic`, `standard` or `legacy` even
  /// when the locale does not declare UTF-8. `SWIFTTUI_ASCII=1` wins over it.
  ///
  /// On a TTY, set `SWIFTTUI_CANVAS_GLYPHS` to `quadrants`, `sextants`, or
  /// `octants` to override the densest supported solid grid. Kitty and Ghostty
  /// default to sextants. Ghostty reporting 1.2 or newer enables octants.
  /// Other terminals use quadrants. ASCII output always
  /// takes precedence. This only affects drawings on the two denser grids.
  ///
  /// A terminal session can refine the synchronized-output setting with a
  /// live mode 2026 query. This method performs no terminal I/O.
  ///
  /// On POSIX platforms detection reads `TERM`, `COLORTERM`, `NO_COLOR`,
  /// the locale, and emulator markers that refine a generic xterm
  /// `TERM` (`TERM_PROGRAM`, plus
  /// `VTE_VERSION` and `WT_SESSION` for hyperlinks)
  /// (`detectPOSIXTerminal(environment:isTTY:)`). On Windows the process
  /// talks to a console host the framework configures itself, so the
  /// platform carries the defaults and the environment only refines them
  /// (`detectWindowsConsole(environment:isTTY:)`).
  public static func detect(
    environment: [String: String],
    isTTY: Bool
  ) -> Self {
    #if os(Windows)
      var profile = detectWindowsConsole(environment: environment, isTTY: isTTY)
    #else
      var profile = detectPOSIXTerminal(environment: environment, isTTY: isTTY)
    #endif
    var reader = EnvironmentValueReader { environment[$0] }
    profile.ambiguousWidth =
      environment[.ambiguousWidth]
      .flatMap(RuntimeConfiguration.AmbiguousWidth.init(rawValue:)) ?? .probe
    if let tier = reader.glyphOverride()?.forcedTier {
      profile.glyphTier = tier
      profile.hasExplicitTier = true
    }
    return profile
  }

  /// The POSIX arm of ``detect(environment:isTTY:)``: capabilities inferred
  /// from the environment variables the terminal emulator exports. Kept
  /// platform-independent (and `package`-visible) so both arms stay
  /// exercisable from every platform's test run.
  package static func detectPOSIXTerminal(
    environment: [String: String],
    isTTY: Bool
  ) -> Self {

    let term = environment["TERM"]?.lowercased() ?? ""
    let colorTerm = environment["COLORTERM"]?.lowercased() ?? ""
    let localeValues = [
      environment["LC_ALL"],
      environment["LC_CTYPE"],
      environment["LANG"],
    ]

    // Locale categories are overrides, not independent positive hints.
    let locale = localeValues.compactMap { $0 }.first { !$0.isEmpty }?.lowercased() ?? ""
    let supportsUnicode = locale.contains("utf-8") || locale.contains("utf8")

    let glyphLevel: GlyphLevel = supportsUnicode ? .unicode : .ascii

    guard isTTY, term != "dumb" else {
      return Self(
        glyphLevel: glyphLevel,
        colorLevel: .none,
        emitsStyleEscapeSequences: false,
        supportsHyperlinks: false,
        supportsMouseReporting: false
      )
    }

    let colorLevel: ColorLevel
    if let noColor = environment["NO_COLOR"], !noColor.isEmpty {
      colorLevel = .none
    } else if colorTerm.contains("truecolor") || colorTerm.contains("24bit") {
      colorLevel = .trueColor
    } else if namesDirectColor(term) {
      colorLevel = .trueColor
    } else if term.contains("256color") {
      colorLevel = .ansi256
    } else {
      colorLevel = .ansi16
    }

    var profile = Self(
      glyphLevel: glyphLevel,
      colorLevel: colorLevel,
      emitsStyleEscapeSequences: colorLevel != .none,
      supportsHyperlinks: supportsHyperlinks(term: term, environment: environment),
      supportsMouseReporting: supportsMouseReporting(term: term),
      supportsSynchronizedOutput: supportsSynchronizedOutput(term: term, environment: environment)
    )
    // DECSTBM/SU/SD are VT100-core: default on for any non-dumb TTY (this
    // branch), independent of the rich-feature term list. The
    // `SWIFTTUI_SCROLL_REGION=0` kill switch remains for misbehaving
    // emulators.
    profile.supportsScrollRegions = true
    profile.canvasGlyphs = .detect(term: term, environment: environment)
    return profile
  }

  /// The Windows arm of ``detect(environment:isTTY:)``.
  ///
  /// The Windows console is not at the far end of a pty: the session
  /// controller configures the host directly — it enables virtual-terminal
  /// processing and switches both codepages to UTF-8
  /// (`WindowsTerminalController`) — and every console host at the declared
  /// platform floor (Windows 10 1809, the ConPTY line) renders 24-bit VT
  /// color once VT processing is on. So the platform, not the environment,
  /// carries the defaults: Unicode glyphs and true color. The environment
  /// refines the answer only where something set it deliberately: `NO_COLOR`
  /// wins; an explicit `TERM` names a foreign terminal (WezTerm exporting
  /// its own value, an ssh session into Windows) and is honored the way the
  /// POSIX arm honors it; `WT_SESSION` marks Windows Terminal, which adds
  /// the OSC 8 hyperlinks and synchronized-output handling bare conhost
  /// lacks, unless a nonempty `TERM_PROGRAM` names another emulator that
  /// inherited the marker. Kept platform-independent (and
  /// `package`-visible) so both arms stay exercisable from every platform's
  /// test run.
  package static func detectWindowsConsole(
    environment: [String: String],
    isTTY: Bool
  ) -> Self {

    let term = environment["TERM"]?.lowercased() ?? ""
    let colorTerm = environment["COLORTERM"]?.lowercased() ?? ""
    // The controller owns the console codepages; the locale never describes
    // the Windows console, so the glyph repertoire is unconditional.
    let glyphLevel: GlyphLevel = .unicode

    guard isTTY, term != "dumb" else {
      return Self(
        glyphLevel: glyphLevel,
        colorLevel: .none,
        emitsStyleEscapeSequences: false,
        supportsHyperlinks: false,
        supportsMouseReporting: false
      )
    }

    let colorLevel: ColorLevel
    if let noColor = environment["NO_COLOR"], !noColor.isEmpty {
      colorLevel = .none
    } else if colorTerm.contains("truecolor") || colorTerm.contains("24bit") {
      colorLevel = .trueColor
    } else if namesDirectColor(term) {
      colorLevel = .trueColor
    } else if term.contains("256color") {
      colorLevel = .ansi256
    } else if !term.isEmpty {
      // An explicit TERM describes a foreign terminal; land on the POSIX
      // arm's conservative default rung rather than the console-host floor.
      colorLevel = .ansi16
    } else {
      // The native console host: VT-enabled at the 1809 floor is 24-bit.
      colorLevel = .trueColor
    }

    // A nonempty TERM_PROGRAM names the emulator and outranks a WT_SESSION
    // inherited from an outer Windows Terminal, as on the POSIX arm
    // (`identifiesHyperlinkEmulator`); an empty one names nothing.
    let isWindowsTerminal =
      environment["WT_SESSION"] != nil
      && (term.isEmpty || TerminalFamily.isGenericXterm(term))
      && (environment["TERM_PROGRAM"] ?? "").isEmpty
    var profile = Self(
      glyphLevel: glyphLevel,
      colorLevel: colorLevel,
      emitsStyleEscapeSequences: colorLevel != .none,
      supportsHyperlinks: isWindowsTerminal
        || supportsHyperlinks(term: term, environment: environment),
      // The input pump owns mouse on the local console: conhost's
      // MOUSE_EVENT records and Windows Terminal's SGR bytes decode through
      // the same path. A foreign TERM is honored by the POSIX list.
      supportsMouseReporting: term.isEmpty || supportsMouseReporting(term: term),
      supportsSynchronizedOutput: isWindowsTerminal
        || supportsSynchronizedOutput(term: term, environment: environment)
    )
    // conhost documents DECSTBM with SU/SD; VT100-core here as on POSIX.
    profile.supportsScrollRegions = true
    profile.canvasGlyphs = .detect(term: term, environment: environment)
    return profile
  }

  // These protocols have different adoption histories. In particular, xterm's
  // SGR mouse support does not imply OSC 8 or synchronized output, and rxvt's
  // mouse protocol is not SGR. Match terminal families, never arbitrary substrings.
  /// terminfo's direct-color entries (`RGB`, `colors#0x1000000`) are named
  /// `<family>-direct` or `<family>-direct<N>` (`foot-direct`,
  /// `xterm-direct256`). No other ncurses entry declares 24-bit color, so the
  /// name alone carries it and `COLORTERM` is not required.
  private static func namesDirectColor(_ term: String) -> Bool {
    let components = term.split(separator: "-", omittingEmptySubsequences: false)
    guard components.count > 1, components[0].isEmpty == false,
      let last = components.last, last.hasPrefix("direct")
    else {
      return false
    }
    return last.dropFirst("direct".count).allSatisfy { ("0"..."9").contains($0) }
  }

  private static func supportsHyperlinks(term: String, environment: [String: String]) -> Bool {
    TerminalFamily.resolve(term, program: environment["TERM_PROGRAM"])?.supportsLinksAndSync == true
      || identifiesHyperlinkEmulator(term: term, environment: environment)
  }

  /// Emulators that keep a generic xterm `TERM`, announce themselves through
  /// their own variable, and render OSC 8: VS Code (`TERM_PROGRAM=vscode`;
  /// xterm.js 5.0, VS Code 1.72), Windows Terminal (`WT_SESSION`, which it
  /// forwards into WSL through `WSLENV`; since 1.4) and VTE terminals such as
  /// GNOME Terminal (`VTE_VERSION` 5000 and later, VTE 0.50), and Alacritty
  /// (`ALACRITTY_WINDOW_ID` when its terminfo entry is missing). They refine the
  /// hyperlink answer only. Like `TERM_PROGRAM` in `identifiedTerminal`, the
  /// markers survive inside a multiplexer, so only a generic xterm is refined;
  /// a non-empty `TERM_PROGRAM` names the emulator (tmux 3.2 and later export
  /// `tmux`) and outranks markers inherited from an outer terminal.
  private static func identifiesHyperlinkEmulator(
    term: String,
    environment: [String: String]
  ) -> Bool {
    guard TerminalFamily.isGenericXterm(term) else { return false }
    if let program = environment["TERM_PROGRAM"], !program.isEmpty {
      return ["vscode", "alacritty", "rex"].contains(program.lowercased())
    }
    if environment["WT_SESSION"] != nil || environment["ALACRITTY_WINDOW_ID"]?.isEmpty == false {
      return true
    }
    guard let vteVersion = environment["VTE_VERSION"].flatMap({ Int($0) }) else {
      return false
    }
    return vteVersion >= 5000
  }

  private static func supportsMouseReporting(term: String) -> Bool {
    TerminalFamily.resolve(term)?.supportsMouse == true
  }

  private static func supportsSynchronizedOutput(term: String, environment: [String: String])
    -> Bool
  {
    TerminalFamily.resolve(term, program: environment["TERM_PROGRAM"])?.supportsLinksAndSync == true
  }
}

extension TerminalCapabilityProfile {
  /// Returns a new profile with the user's explicit `RuntimeConfiguration`
  /// preferences applied on top of the detected profile.
  ///
  /// - `RuntimeConfiguration.color`:
  ///   - `.never`: forces `colorLevel = .none` and disables style escape
  ///     sequences. Wins regardless of TTY status.
  ///   - `.always`: forces `colorLevel` to at least `.ansi16` even when
  ///     the detected profile disables color, such as for a non-TTY output.
  ///   - `.auto`: preserves the detected level, except explicit accessibility
  ///     contrast and palette requests on ANSI palettes use terminal-default
  ///     text colors while retaining emphasis. `.always` opts into approximation.
  /// - `RuntimeConfiguration.glyphs`:
  ///   - `.ascii`: forces `glyphLevel = .ascii`.
  ///   - `.unicode`: preserves the detected tier, including an ASCII locale.
  ///   - `.basic`, `.standard`, `.legacy`: explicitly select a Unicode tier.
  ///
  /// Other `RuntimeConfiguration` fields (motion, output, web, debug) are not
  /// terminal capability inputs. This method ignores them.
  public func applying(_ configuration: RuntimeConfiguration) -> Self {
    var result = self
    result.ambiguousWidth = configuration.ambiguousWidth
    switch configuration.color {
    case .never:
      result.colorLevel = .none
      result.emitsStyleEscapeSequences = false
    case .always:
      if result.colorLevel == .none {
        result.colorLevel = .ansi16
        result.emitsStyleEscapeSequences = true
      }
    case .auto:
      let preferences = configuration.accessibilityPreferences
      if result.colorLevel == .ansi16 || result.colorLevel == .ansi256,
        preferences.contrast == .increased
          || (preferences.accessibilityPalette ?? .standard) != .standard
      {
        // An ANSI palette may be user-redefined; quantization cannot promise
        // the requested numerical pairs. Use the terminal's own text colors,
        // keeping emphasis/reverse-video focus cues. Explicit .always opts
        // into approximate palette colors; .never still disables all styling.
        result.colorLevel = .none
      }
    }
    if let tier = configuration.glyphs.forcedTier {
      result.glyphTier = tier
      result.hasExplicitTier = true
    }
    return result
  }
}

extension TerminalCapabilityProfile {
  func negotiated(
    _ reports: TerminalInputParser, measuredWidths: Bool, environment: [String: String]
  ) -> Self {
    var result = self
    if let identity = reports.terminalVersionReply {
      result.terminalName = identity.name
      result.terminalVersion = identity.version
      if let family = TerminalFamily.resolve(identity.name) {
        result.supportsHyperlinks = family.supportsLinksAndSync
        result.supportsSynchronizedOutput = family.supportsLinksAndSync
        result.supportsMouseReporting = family.supportsMouse
        var detected = environment
        detected["TERM_PROGRAM"] = identity.name
        detected["TERM_PROGRAM_VERSION"] = identity.version
        result.canvasGlyphs = .detect(term: family.rawValue, environment: detected)
        if !hasExplicitTier, glyphTier == .standard, result.canvasGlyphs == .octants {
          result.glyphTier = .legacy
        }
      }
    }
    if let synchronized = reports.synchronizedOutputReply {
      result.supportsSynchronizedOutput = synchronized
    }
    // A live report describes the active pane, even if its TERM is generic
    // or its environment was inherited from the terminal outside a multiplexer.
    if let sgr = reports.modeReplies[1006] {
      result.supportsMouseReporting = sgr.canEnable
    } else if reports.modeReplies[1016]?.canEnable == true {
      result.supportsMouseReporting = true
    }
    if let motion = reports.modeReplies[1003] {
      result.supportsMouseMotion = motion.canEnable
    }
    // Upgrade a palette when the terminal reports direct colour. An absent
    // entry doesn't disprove COLORTERM. Preserve disabled and default colours
    // chosen by NO_COLOR, launch options or accessibility preferences.
    if reports.supportsDirectColor == true, result.colorLevel != .none {
      result.colorLevel = .trueColor
    }
    result.graphemeClustering = reports.modeReplies[2027]?.canEnable
    result.reportsThemeChanges = reports.modeReplies[2031]?.canEnable == true
    result.reportsWindowFocus = reports.modeReplies[1004]?.canEnable == true
    if measuredWidths {
      result.ambiguousCharacterWidth = reports.widthReplies[2]
      result.variationSequenceWidth = reports.widthReplies[3]
      result.joinedEmojiWidth = reports.widthReplies[4]
    }
    return result
  }
}

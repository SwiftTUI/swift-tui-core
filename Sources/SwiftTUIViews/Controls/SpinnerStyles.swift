public import SwiftTUICore

/// An extensible spinner style.
///
/// A spinner style resolves a ``ResolvedSpinnerStyle`` — glyph frames,
/// cadence, and paint — from the spinner's render state. The `Spinner`
/// primitive owns its animation task, iteration state, cancellation
/// identity, stage semantics, and reduced-motion behavior; a style cannot
/// change them.
///
/// This is a value-style family: a conformance implements
/// ``resolveStyle(for:)`` and returns data, and the framework keeps the
/// composition because the cadence is the primitive's invariant. Apply a style
/// with `spinnerStyle(_:)`, which stores it in the environment for its
/// subtree; the nearest modifier wins, and a ``Spinner`` composed by another
/// style, such as ``CircularProgressViewStyle``, inherits it too.
///
/// The built-ins are ``GlyphSpinnerStyle`` values. The automatic spinner follows
/// the chrome glyphs. There are 39 further presets. A custom sequence usually needs no
/// conformance at all, just a ``GlyphSpinnerStyle`` with your frames; conform
/// when the resolved style depends on the configuration.
///
/// The standard and legacy tiers default to a Neutral braille loop. The ASCII
/// and basic tiers default to the `line` preset. Both `line` and `ellipsis` work
/// in every tier. On restricted tiers, named presets whose active frames
/// exceed the repertoire use the automatic frames. Custom styles retain their
/// authored frames.
///
/// ## Decorative presets
///
/// Choose these explicitly after checking the target terminal and font.
///
/// - `globe` and `moonPhase` use emoji. `glyphPulse`, `oghamPulse` and `diceRoll`
///   can require fallback fonts.
/// - `circleFill`, `halfCircle`, `shadeFade`, `dotChase`, `heavyArrowCompass`
///   and `asteriskCycle` mix width classes. Their frames can change width.
/// - `barRise`, `diamondPulse`, `boxCornerOrbit`, `arrowCompass`, `horizontalBarFill`,
///   `verticalBarFill` and `lineCompass` have Ambiguous width. The terminal
///   decides whether each glyph takes one or two cells.
/// - `circleOrbit`, `blockCorners` and `quadrantCorners` finish on an
///   Ambiguous glyph.
///
/// ## Validation
///
/// An invalid resolved style, meaning empty active frames, a non-positive
/// interval, or active frames of mixed cell width, reports
/// `style.invalidResolution` and renders the automatic style instead.
/// The spinner reports once per invalid style value per spinner, not once per
/// animated frame, and reports again when the style value changes.
///
/// A conformance is a value type; a class cannot conform.
///
/// ```swift
/// struct DotsSpinnerStyle: SpinnerStyle, Equatable {
///   func resolveStyle(
///     for configuration: SpinnerStyleConfiguration
///   ) -> ResolvedSpinnerStyle {
///     ResolvedSpinnerStyle(
///       activeFrames: ["•  ", " • ", "  •"],
///       interval: .milliseconds(120)
///     )
///   }
/// }
///
/// Spinner().spinnerStyle(DotsSpinnerStyle())
/// ```
///
/// See <doc:Style-System> and <doc:Authoring-Styles>.
public protocol SpinnerStyle {
  /// The label this style reports in snapshots, debug bundles, and style
  /// runtime issues.
  ///
  /// The default implementation reflects the conforming type's name; the
  /// presets pin their own, such as `"SpinnerStyle.dotChase"`. It is
  /// diagnostic text, not identity: do not branch on it.
  var snapshotLabel: String { get }

  /// Resolves the frames, cadence, and paint the spinner renders.
  ///
  /// Runs on the main actor for every resolve of the spinner, including each
  /// animation tick, so it should be cheap and free of side effects.
  ///
  /// - Parameter configuration: The spinner's stage, the reduced-motion
  ///   policy, and the style environment.
  /// - Returns: The resolved style to render. An invalid one reports
  ///   `style.invalidResolution` and the automatic style renders in
  ///   its place.
  func resolveStyle(
    for configuration: SpinnerStyleConfiguration
  ) -> ResolvedSpinnerStyle
}

extension SpinnerStyle {
  /// The reflected name of the conforming type, used unless the style pins a
  /// label of its own.
  public var snapshotLabel: String {
    String(reflecting: Self.self)
  }
}

/// The render state a spinner style may consult.
///
/// Everything here is read-only: the spinner's stage, the rendering policy for
/// motion, and the ambient style environment. A spinner has no focus stop, no
/// binding, and no routes.
public struct SpinnerStyleConfiguration {
  /// Which phase of work the spinner represents: `inactive`, `active`, or
  /// `finished`.
  ///
  /// It comes from the `Spinner(stage:)` declaration and decides which frame
  /// of the resolved style renders.
  public var stage: Spinner.Stage
  /// Whether motion is reduced for this resolve.
  ///
  /// It is `true` when the reduced-motion accessibility preference is set or
  /// when stable output is on, so a style sees the combined rendering policy
  /// rather than the accessibility preference alone. The primitive already
  /// collapses the animation to the first active frame and schedules no tick
  /// task under it, so a style need not branch on this flag, though it may
  /// return fewer frames or a different static glyph.
  public var accessibilityReduceMotion: Bool
  /// The `StyleEnvironmentSnapshot` for this resolve: the terminal
  /// appearance, the active theme, the ambient foreground and tint paints,
  /// the enabled state, and the cell metrics.
  ///
  /// Use it to derive ``ResolvedSpinnerStyle/foregroundStyle`` from the
  /// theme instead of hard-coding a color.
  public var styleEnvironment: StyleEnvironmentSnapshot

  /// The framework's construction path, exposed to test targets through
  /// `@_spi(StyleFixtures)` so a style resolves against a fixture without a
  /// live render.
  @_spi(StyleFixtures)
  public init(
    stage: Spinner.Stage,
    accessibilityReduceMotion: Bool,
    styleEnvironment: StyleEnvironmentSnapshot
  ) {
    self.stage = stage
    self.accessibilityReduceMotion = accessibilityReduceMotion
    self.styleEnvironment = styleEnvironment
  }
}

/// Resolved spinner rendering data.
///
/// All frames of one `activeFrames` sequence must share a single
/// terminal-cell width so the animation cannot change layout between ticks;
/// the inactive and finished frames may differ from that width, because a
/// stage change is an ordinary re-layout. An invalid resolved style — empty
/// frames, a non-positive interval, mixed active-frame widths — emits a
/// `style.invalidResolution` runtime issue and the automatic style
/// renders for that resolve.
public struct ResolvedSpinnerStyle: Sendable, Equatable {
  // Custom styles keep their authored frames and ordinary terminal substitutions.
  var usesBuiltinActiveFrames = false
  var usesBuiltinFinishedFrame = false

  /// The frames cycled while the spinner is active, one per tick, in order.
  ///
  /// Every frame must occupy the same number of terminal cells, and the list
  /// must not be empty. Stable output keeps the first frame. Reduce Motion
  /// uses the static working mark.
  public var activeFrames: [String] {
    didSet { if activeFrames != oldValue { usesBuiltinActiveFrames = false } }
  }
  /// A static indication of work under Reduce Motion. By default the knob is
  /// `●` on standard and legacy hosts and `*` on basic and ASCII hosts.
  public var reducedMotionFrame: String?
  /// The frame rendered for the `inactive` stage, a single space by default.
  ///
  /// It may differ in cell width from the active frames, and it is not
  /// validated.
  public var inactiveFrame: String
  /// The frame rendered for the `finished` stage, a single space by default.
  ///
  /// It may differ in cell width from the active frames, and it is not
  /// validated. Presets that end on a filled glyph set it, for example `●`
  /// for the circle fill.
  public var finishedFrame: String {
    didSet { if finishedFrame != oldValue { usesBuiltinFinishedFrame = false } }
  }
  /// The delay between active frames, 80 ms by default.
  ///
  /// It must be greater than zero. The primitive owns the clock, so the
  /// interval is the cadence request, not a guarantee about scheduling.
  public var interval: Duration
  /// Glyph paint. `nil` inherits the ambient foreground style.
  public var foregroundStyle: AnyShapeStyle?

  /// Creates a resolved spinner style.
  ///
  /// - Parameters:
  ///   - activeFrames: The frames cycled while the spinner is active. They
  ///     must be non-empty and of one cell width.
  ///   - reducedMotionFrame: Static mark for a user who requests reduced motion.
  ///   - inactiveFrame: The frame for the `inactive` stage; a space by
  ///     default, which renders as a blank cell.
  ///   - finishedFrame: The frame for the `finished` stage; a space by
  ///     default.
  ///   - interval: The delay between active frames; 80 ms by default, and it
  ///     must be positive.
  ///   - foregroundStyle: The glyph paint, or `nil` to inherit the ambient
  ///     foreground style.
  public init(
    activeFrames: [String],
    inactiveFrame: String = " ",
    reducedMotionFrame: String? = nil,
    finishedFrame: String = " ",
    interval: Duration = .milliseconds(80),
    foregroundStyle: AnyShapeStyle? = nil
  ) {
    self.activeFrames = activeFrames
    self.inactiveFrame = inactiveFrame
    self.reducedMotionFrame = reducedMotionFrame
    self.finishedFrame = finishedFrame
    self.interval = interval
    self.foregroundStyle = foregroundStyle
  }
}

/// A spinner style described entirely by its glyph frames and cadence.
///
/// Every built-in spinner style is a `GlyphSpinnerStyle` value with a
/// distinctive `snapshotLabel`; custom application styles use the public
/// initializer, whose label defaults to type reflection.
public struct GlyphSpinnerStyle: SpinnerStyle, Equatable, Sendable {
  private enum FrameSource: Sendable { case automatic, preset, custom }
  private var frameSource: FrameSource = .custom
  private var usesBuiltinFinishedFrame = false

  /// The frames cycled while the spinner is active, one per tick, in order.
  ///
  /// Replacing the frames of a preset makes the sequence independent of the glyph tier.
  public var activeFrames: [String] {
    didSet { if activeFrames != oldValue { frameSource = .custom } }
  }
  /// A static indication of work under Reduce Motion. By default the knob is
  /// `●` on standard and legacy hosts and `*` on basic and ASCII hosts.
  public var reducedMotionFrame: String?
  /// The frame rendered for the `inactive` stage.
  public var inactiveFrame: String
  /// The frame rendered for the `finished` stage.
  public var finishedFrame: String {
    didSet { if finishedFrame != oldValue { usesBuiltinFinishedFrame = false } }
  }
  /// The delay between active frames.
  public var interval: Duration
  /// The glyph paint, or `nil` to inherit the ambient foreground style.
  public var foregroundStyle: AnyShapeStyle?
  /// The label reported in snapshots and diagnostics.
  ///
  /// Unlike the other style families this is a stored property, so two glyph
  /// styles can share a type and still be told apart in a snapshot.
  public var snapshotLabel: String

  /// Creates a glyph spinner style from a frame sequence.
  ///
  /// Two glyph styles with equal stored properties compare equal, which is how
  /// the reuse gate tells one preset from another when the environment value
  /// is replaced.
  ///
  /// - Parameters:
  ///   - activeFrames: The frames cycled while the spinner is active. They
  ///     must be non-empty and of one cell width, or the spinner reports
  ///     `style.invalidResolution` and renders the automatic preset.
  ///   - reducedMotionFrame: Static mark for a user who requests reduced motion.
  ///   - inactiveFrame: The frame for the `inactive` stage; a space by
  ///     default.
  ///   - finishedFrame: The frame for the `finished` stage; a space by
  ///     default.
  ///   - interval: The delay between active frames; 80 ms by default, and it
  ///     must be positive.
  ///   - foregroundStyle: The glyph paint, or `nil` to inherit the ambient
  ///     foreground style.
  ///   - snapshotLabel: The diagnostic label. It defaults to this type's
  ///     reflected name, so every custom glyph style that does not pass one
  ///     reports the same label; pass a distinct string when a snapshot or a
  ///     runtime issue has to name the style.
  public init(
    activeFrames: [String],
    inactiveFrame: String = " ",
    reducedMotionFrame: String? = nil,
    finishedFrame: String = " ",
    interval: Duration = .milliseconds(80),
    foregroundStyle: AnyShapeStyle? = nil,
    snapshotLabel: String = String(reflecting: GlyphSpinnerStyle.self)
  ) {
    self.activeFrames = activeFrames
    self.inactiveFrame = inactiveFrame
    self.reducedMotionFrame = reducedMotionFrame
    self.finishedFrame = finishedFrame
    self.interval = interval
    self.foregroundStyle = foregroundStyle
    self.snapshotLabel = snapshotLabel
  }

  /// Chooses the automatic frames and any preset fallback before measurement.
  ///
  /// Custom sequences, including a preset's edited frames, stay as authored.
  public func resolveStyle(
    for configuration: SpinnerStyleConfiguration
  ) -> ResolvedSpinnerStyle {
    let environment = configuration.styleEnvironment
    let tier = environment.glyphTier
    func needsFallback(_ frame: String) -> Bool {
      tier < .standard
        && frame.unicodeScalars.contains {
          !$0.isASCII && !(tier == .basic && (0x2500...0x259F).contains($0.value))
        }
    }
    let usesChrome =
      frameSource == .automatic
      || (frameSource == .preset && activeFrames.contains(where: needsFallback))
    let replaceFinish = usesBuiltinFinishedFrame && needsFallback(finishedFrame)
    let lineCadence = frameSource == .automatic && tier < .standard && interval == .milliseconds(80)
    var resolved = ResolvedSpinnerStyle(
      activeFrames: usesChrome ? environment.chromeGlyphs.spinnerFrames : activeFrames,
      inactiveFrame: inactiveFrame,
      reducedMotionFrame: reducedMotionFrame.flatMap { needsFallback($0) || $0.isEmpty ? nil : $0 },
      finishedFrame: replaceFinish ? environment.metricCell(\.progressFill) : finishedFrame,
      interval: lineCadence ? Self.line.interval : interval,
      foregroundStyle: foregroundStyle
    )
    resolved.usesBuiltinActiveFrames = frameSource != .custom
    resolved.usesBuiltinFinishedFrame = usesBuiltinFinishedFrame
    return resolved
  }
}

private protocol AnySpinnerStyleBox: AnyStyleBox {
  var snapshotLabel: String { get }

  func resolveStyle(for configuration: SpinnerStyleConfiguration) -> ResolvedSpinnerStyle
}

extension ConcreteStyleBox: AnySpinnerStyleBox where S: SpinnerStyle {

  var snapshotLabel: String {
    style.snapshotLabel
  }

  func resolveStyle(for configuration: SpinnerStyleConfiguration) -> ResolvedSpinnerStyle {
    style.resolveStyle(for: configuration)
  }

}

/// A type-erased spinner style, the value the environment carries.
///
/// See ``SpinnerStyle`` for the decorative presets that depend on the
/// terminal’s width rules or available fonts.
public struct AnySpinnerStyle: CustomStringConvertible, CustomDebugStringConvertible {
  private let box: any AnySpinnerStyleBox

  /// Wraps a concrete spinner style for the environment.
  ///
  /// The generic `spinnerStyle(_:)` overload calls this for you.
  ///
  /// - Parameter style: The style to erase.
  public init<S: SpinnerStyle>(
    _ style: S
  ) {
    box = ConcreteStyleBox(style: style)
  }

  /// The wrapped style's `snapshotLabel`.
  public var description: String {
    box.snapshotLabel
  }

  /// The wrapped style's `snapshotLabel`, the same text ``description``
  /// reports, so printing an erased preset never dumps its whole frame list.
  public var debugDescription: String {
    box.snapshotLabel
  }

  package func resolveStyle(
    for configuration: SpinnerStyleConfiguration
  ) -> ResolvedSpinnerStyle {
    box.resolveStyle(for: configuration)
  }
}

extension AnySpinnerStyle: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else {
      return false
    }
    return box.isEqualForReuse(to: other.box)
  }
}

extension GlyphSpinnerStyle: SendableValueStyle {}

/// The built-in preset catalog: one `GlyphSpinnerStyle` value per retained
/// treatment, each pinning a `"SpinnerStyle.<name>"` snapshot label. Frames
/// run at 80 ms with inherited foreground unless the preset says otherwise.
extension GlyphSpinnerStyle {
  static func builtin(
    _ name: String,
    _ activeFrames: [String],
    inactive: String = " ",
    finished: String = " ",
    interval: Duration,
    automatic: Bool = false
  ) -> GlyphSpinnerStyle {
    var style = GlyphSpinnerStyle(
      activeFrames: activeFrames,
      inactiveFrame: inactive,
      finishedFrame: finished,
      interval: interval,
      snapshotLabel: "SpinnerStyle.\(name)"
    )
    if name == "oghamPulse" { style.reducedMotionFrame = "ᚁ" }
    if name == "ellipsis" { style.reducedMotionFrame = "..." }
    style.frameSource = automatic ? .automatic : .preset
    style.usesBuiltinFinishedFrame = true
    return style
  }
}

extension SpinnerStyle where Self == GlyphSpinnerStyle {
  /// The default spinner follows the chrome glyphs. The standard and legacy tiers
  /// use a braille loop at 80 ms. The ASCII and basic tiers use `line` at 100 ms.
  /// One frame every 80 ms.
  public static var automatic: GlyphSpinnerStyle {
    .builtin(
      "automatic", ChromeGlyphs.standard(for: .standard).spinnerFrames, interval: .milliseconds(80),
      automatic: true)
  }

  /// A rotating ASCII line at 100 ms, one cell wide in every tier.
  public static var line: GlyphSpinnerStyle {
    .builtin("line", ChromeGlyphs.standard(for: .ascii).spinnerFrames, interval: .milliseconds(100))
  }

  /// One, two and three ASCII dots at 300 ms. Padding reserves three cells
  /// at every tick and in the inactive and finished stages.
  public static var ellipsis: GlyphSpinnerStyle {
    .builtin(
      "ellipsis", [".  ", ".. ", "..."], inactive: "   ", finished: "   ",
      interval: .milliseconds(300))
  }

  /// An arc travelling around a circle, ◡ ◟ ◜ ◠ ◝ ◞, finishing on ○.
  /// Decorative. The finishing glyph has Ambiguous width.
  /// One frame every 100 ms.
  public static var circleOrbit: GlyphSpinnerStyle {
    .builtin(
      "circleOrbit", ["◡", "◟", "◜", "◠", "◝", "◞"], finished: "○", interval: .milliseconds(100))
  }

  /// A gap orbiting a filled braille cell, ⣾ ⣷ ⣯ ⣟ ⡿ ⢿ ⣽ ⣻, finishing on the
  /// full cell ⣿.
  /// One frame every 80 ms.
  public static var brailleRingFilled: GlyphSpinnerStyle {
    .builtin(
      "brailleRingFilled", ["⣾", "⣷", "⣯", "⣟", "⡿", "⢿", "⣽", "⣻"], finished: "⣿",
      interval: .milliseconds(80))
  }

  /// A braille cell filling from the top down, ⠉ ⠛ ⠿ ⣿, finishing full.
  /// One frame every 80 ms.
  public static var brailleBlockFill: GlyphSpinnerStyle {
    .builtin("brailleBlockFill", ["⠉", "⠛", "⠿", "⣿"], finished: "⣿", interval: .milliseconds(80))
  }

  /// A block bar growing in eight steps, ▁ ▂ ▃ ▄ ▅ ▆ ▇ █, finishing full.
  /// Identical to the `verticalBarFill` preset.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var barRise: GlyphSpinnerStyle {
    .builtin(
      "barRise", ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"], finished: "█",
      interval: .milliseconds(100))
  }

  /// A circle filling in five steps, ○ ◔ ◑ ◕ ●, finishing solid.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  /// One frame every 120 ms.
  public static var circleFill: GlyphSpinnerStyle {
    .builtin("circleFill", ["○", "◔", "◑", "◕", "●"], finished: "●", interval: .milliseconds(120))
  }

  /// A two-dot braille stroke sweeping around the cell, ⠉ ⠘ ⠰ ⢠ ⣀ ⡄ ⠆ ⠃,
  /// ending blank.
  /// One frame every 80 ms.
  public static var brailleSweep: GlyphSpinnerStyle {
    .builtin("brailleSweep", ["⠉", "⠘", "⠰", "⢠", "⣀", "⡄", "⠆", "⠃"], interval: .milliseconds(80))
  }

  /// A diamond pulsing hollow to solid and back, ◇ ◈ ◆ ◈, finishing on ◆.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 120 ms.
  public static var diamondPulse: GlyphSpinnerStyle {
    .builtin("diamondPulse", ["◇", "◈", "◆", "◈"], finished: "◆", interval: .milliseconds(120))
  }

  /// A single braille dot orbiting the cell, ⠁ ⠈ ⠐ ⠠ ⢀ ⡀ ⠄ ⠂, ending blank.
  /// One frame every 80 ms.
  public static var brailleDotOrbit: GlyphSpinnerStyle {
    .builtin(
      "brailleDotOrbit", ["⠁", "⠈", "⠐", "⠠", "⢀", "⡀", "⠄", "⠂"], interval: .milliseconds(80))
  }

  /// The ten-frame braille loop ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏, finishing on the filled
  /// ⣶ instead of a blank.
  /// One frame every 80 ms.
  public static var brailleLoopFilled: GlyphSpinnerStyle {
    .builtin(
      "brailleLoopFilled", ChromeGlyphs.standard(for: .standard).spinnerFrames, finished: "⣶",
      interval: .milliseconds(80))
  }

  /// A quadrant block hopping clockwise from the lower left, ▖ ▘ ▝ ▗, ending
  /// blank.
  /// One frame every 100 ms.
  public static var quadrantOrbit: GlyphSpinnerStyle {
    .builtin("quadrantOrbit", ["▖", "▘", "▝", "▗"], interval: .milliseconds(100))
  }

  /// A filled quadrant turning counterclockwise, ◷ ◶ ◵ ◴, ending blank.
  /// One frame every 100 ms.
  public static var clockFace: GlyphSpinnerStyle {
    .builtin("clockFace", ["◷", "◶", "◵", "◴"], interval: .milliseconds(100))
  }

  /// A half-filled circle rotating, ◓ ◑ ◒ ◐, ending blank.
  /// Decorative. Frames mix Neutral and Ambiguous widths. Use `clockFace` for Neutral frames.
  /// One frame every 100 ms.
  public static var halfCircle: GlyphSpinnerStyle {
    .builtin("halfCircle", ["◓", "◑", "◒", "◐"], interval: .milliseconds(100))
  }

  /// A small triangle pointing up, right, down, then left: ▴ ▸ ▾ ◂.
  /// One frame every 100 ms.
  public static var triangleCompass: GlyphSpinnerStyle {
    .builtin("triangleCompass", ["▴", "▸", "▾", "◂"], interval: .milliseconds(100))
  }

  /// A braille cell filling and emptying again, ⣀ ⣤ ⣶ ⣾ ⣿ ⣾ ⣶ ⣤, finishing
  /// full.
  /// One frame every 80 ms.
  public static var brailleRamp: GlyphSpinnerStyle {
    .builtin(
      "brailleRamp", ["⣀", "⣤", "⣶", "⣾", "⣿", "⣾", "⣶", "⣤"], finished: "⣿",
      interval: .milliseconds(80))
  }

  /// A braille line moving top, middle, bottom, middle: ⠉ ⠒ ⣀ ⠒.
  /// One frame every 80 ms.
  public static var brailleLinePulse: GlyphSpinnerStyle {
    .builtin("brailleLinePulse", ["⠉", "⠒", "⣀", "⠒"], interval: .milliseconds(80))
  }

  /// The six die faces in order, ⚀ ⚁ ⚂ ⚃ ⚄ ⚅, ending blank.
  /// Decorative. Die faces may need a fallback font.
  /// One frame every 120 ms.
  public static var diceRoll: GlyphSpinnerStyle {
    .builtin("diceRoll", ["⚀", "⚁", "⚂", "⚃", "⚄", "⚅"], interval: .milliseconds(120))
  }

  /// A box-drawing corner rotating clockwise, ┌ ┐ ┘ └, ending blank.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var boxCornerOrbit: GlyphSpinnerStyle {
    .builtin("boxCornerOrbit", ["┌", "┐", "┘", "└"], interval: .milliseconds(100))
  }

  /// A single braille dot walking down the right column and back up the left,
  /// ⠈ ⠐ ⠠ ⠄ ⠂ ⠁, ending blank.
  /// One frame every 80 ms.
  public static var brailleDotFade: GlyphSpinnerStyle {
    .builtin("brailleDotFade", ["⠈", "⠐", "⠠", "⠄", "⠂", "⠁"], interval: .milliseconds(80))
  }

  /// A braille two-dot line rotating around the cell, ⠘ ⠰ ⠤ ⠆ ⠃ ⠉, ending
  /// blank.
  /// One frame every 80 ms.
  public static var brailleLineSweep: GlyphSpinnerStyle {
    .builtin("brailleLineSweep", ["⠘", "⠰", "⠤", "⠆", "⠃", "⠉"], interval: .milliseconds(80))
  }

  /// A gap orbiting a filled braille cell, ⣾ ⣷ ⣯ ⣟ ⡿ ⢿ ⣽ ⣻: the
  /// `brailleRingFilled` frames, ending blank rather than on ⣿.
  /// One frame every 80 ms.
  public static var brailleRing: GlyphSpinnerStyle {
    .builtin("brailleRing", ["⣾", "⣷", "⣯", "⣟", "⡿", "⢿", "⣽", "⣻"], interval: .milliseconds(80))
  }

  /// A quarter arc rotating clockwise from the upper left, ◜ ◝ ◞ ◟, ending
  /// blank.
  /// One frame every 100 ms.
  public static var arcOrbit: GlyphSpinnerStyle {
    .builtin("arcOrbit", ["◜", "◝", "◞", "◟"], interval: .milliseconds(100))
  }

  /// The ten-frame braille loop ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏, the same sequence
  /// `automatic` renders, under its own label.
  /// One frame every 80 ms.
  public static var brailleLoop: GlyphSpinnerStyle {
    .builtin(
      "brailleLoop", ChromeGlyphs.standard(for: .standard).spinnerFrames,
      interval: .milliseconds(80))
  }

  /// A block fading through the shade glyphs, █ ▓ ▒ ░, finishing solid.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  /// One frame every 120 ms.
  public static var shadeFade: GlyphSpinnerStyle {
    .builtin("shadeFade", ["█", "▓", "▒", "░"], finished: "█", interval: .milliseconds(120))
  }

  /// Three cells with one dot moving along them, `∙∙∙` `●∙∙` `∙●∙` `∙∙●`,
  /// finishing `●●●`.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  /// One frame every 120 ms.
  public static var dotChase: GlyphSpinnerStyle {
    .builtin(
      "dotChase", ["∙∙∙", "●∙∙", "∙●∙", "∙∙●"], finished: "●●●", interval: .milliseconds(120))
  }

  /// The three globe emoji, 🌍 🌎 🌏, two cells wide, ending blank.
  /// Decorative. Color emoji may use a different font.
  /// One frame every 160 ms.
  public static var globe: GlyphSpinnerStyle {
    .builtin("globe", ["🌍", "🌎", "🌏"], interval: .milliseconds(160))
  }

  /// The eight moon phases, 🌑 🌒 🌓 🌔 🌕 🌖 🌗 🌘, two cells wide, finishing
  /// on the full moon.
  /// Decorative. Color emoji may use a different font.
  /// One frame every 160 ms.
  public static var moonPhase: GlyphSpinnerStyle {
    .builtin(
      "moonPhase", ["🌑", "🌒", "🌓", "🌔", "🌕", "🌖", "🌗", "🌘"], finished: "🌕",
      interval: .milliseconds(160))
  }

  /// A three-segment bar filling then emptying, ▱▱▱ to ▰▰▰ and back,
  /// finishing full. The inactive stage reserves the same three cells.
  /// One frame every 120 ms.
  public static var segmentedBar: GlyphSpinnerStyle {
    .builtin(
      "segmentedBar", ["▱▱▱", "▰▱▱", "▰▰▱", "▰▰▰", "▰▰▱", "▰▱▱", "▱▱▱"],
      inactive: "   ", finished: "▰▰▰", interval: .milliseconds(120))
  }

  /// A light arrow turning clockwise through the four cardinal directions, ← ↑ → ↓.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var arrowCompass: GlyphSpinnerStyle {
    .builtin("arrowCompass", ["←", "↑", "→", "↓"], interval: .milliseconds(100))
  }

  /// A decorative glyph pulsing between ᔐ and ᔑ through ᯇ, finishing on ᦟ.
  /// Decorative. These script characters can draw from multiple fallback fonts.
  /// One frame every 120 ms.
  public static var glyphPulse: GlyphSpinnerStyle {
    .builtin("glyphPulse", ["ᔐ", "ᯇ", "ᔑ", "ᯇ"], finished: "ᦟ", interval: .milliseconds(120))
  }

  /// A three-quarter block rotating, ▙ ▛ ▜ ▟, finishing on the full block █.
  /// Decorative. The finishing glyph has Ambiguous width.
  /// One frame every 100 ms.
  public static var blockCorners: GlyphSpinnerStyle {
    .builtin("blockCorners", ["▙", "▛", "▜", "▟"], finished: "█", interval: .milliseconds(100))
  }

  /// A cell filling left to right in eighths, ▏ ▎ ▍ ▌ ▋ ▊ ▉ █, finishing full.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var horizontalBarFill: GlyphSpinnerStyle {
    .builtin(
      "horizontalBarFill", ["▏", "▎", "▍", "▌", "▋", "▊", "▉", "█"], finished: "█",
      interval: .milliseconds(100))
  }

  /// A quadrant block hopping clockwise from the upper right, ▝ ▗ ▖ ▘,
  /// finishing on the full block █.
  /// Decorative. The finishing glyph has Ambiguous width.
  /// One frame every 100 ms.
  public static var quadrantCorners: GlyphSpinnerStyle {
    .builtin("quadrantCorners", ["▝", "▗", "▖", "▘"], finished: "█", interval: .milliseconds(100))
  }

  /// A block bar growing in eight steps, ▁ ▂ ▃ ▄ ▅ ▆ ▇ █, finishing full.
  /// Identical to the `barRise` preset.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var verticalBarFill: GlyphSpinnerStyle {
    .builtin(
      "verticalBarFill", ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"], finished: "█",
      interval: .milliseconds(100))
  }

  /// A double-stroke arrow turning clockwise through the eight compass points
  /// from ⇑, ending blank.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  /// One frame every 100 ms.
  public static var heavyArrowCompass: GlyphSpinnerStyle {
    .builtin(
      "heavyArrowCompass", ["⇑", "⇗", "⇒", "⇘", "⇓", "⇙", "⇐", "⇖"], interval: .milliseconds(100))
  }

  /// A line rotating through │ ╱ ─ ╲, finishing on the crossing ┼.
  /// Decorative. The active glyphs have Ambiguous width.
  /// One frame every 100 ms.
  public static var lineCompass: GlyphSpinnerStyle {
    .builtin("lineCompass", ["│", "╱", "─", "╲"], finished: "┼", interval: .milliseconds(100))
  }

  /// A four-glyph cycle of asterisk, middle dot, plus, and division sign,
  /// * · + ÷, at a slower 240 ms cadence.
  /// Decorative. Frames mix Narrow and Ambiguous widths. The asterisk can form an emoji keycap.
  public static var asteriskCycle: GlyphSpinnerStyle {
    .builtin("asteriskCycle", ["*", "·", "+", "÷"], interval: .milliseconds(240))
  }

  /// Twenty frames climbing and descending two ogham ladders, starting at ᚁ,
  /// with a blank between ladders and at the end, finishing on ᚔ. The first
  /// frame stays visibly active when accessibility reduces motion.
  /// Decorative. Ogham may need a fallback font.
  /// One frame every 120 ms.
  public static var oghamPulse: GlyphSpinnerStyle {
    .builtin(
      "oghamPulse",
      [
        "ᚁ", "ᚂ", "ᚃ", "ᚄ", "ᚅ", "ᚄ", "ᚃ", "ᚂ", "ᚁ", " ", "ᚆ", "ᚇ", "ᚈ", "ᚉ", "ᚊ", "ᚉ",
        "ᚈ", "ᚇ", "ᚆ", " ",
      ],
      finished: "ᚔ", interval: .milliseconds(120))
  }
}

extension AnySpinnerStyle {
  /// The erased default spinner, selected from the environment's chrome glyphs.
  public static var automatic: Self { Self(.automatic) }
  /// A rotating ASCII line at 100 ms.
  public static var line: Self { Self(.line) }
  /// One, two and three ASCII dots at 300 ms, padded to three cells.
  public static var ellipsis: Self { Self(.ellipsis) }
  /// The erased circle-orbit preset: an arc travelling around a circle,
  /// ◡ ◟ ◜ ◠ ◝ ◞, finishing on ○.
  /// Decorative. The finishing glyph has Ambiguous width.
  public static var circleOrbit: Self { Self(.circleOrbit) }
  /// The erased filled braille ring: a gap orbiting a filled cell,
  /// ⣾ ⣷ ⣯ ⣟ ⡿ ⢿ ⣽ ⣻, finishing on ⣿.
  public static var brailleRingFilled: Self { Self(.brailleRingFilled) }
  /// The erased braille block fill: ⠉ ⠛ ⠿ ⣿, finishing full.
  public static var brailleBlockFill: Self { Self(.brailleBlockFill) }
  /// The erased bar rise: ▁ ▂ ▃ ▄ ▅ ▆ ▇ █, finishing full. Identical to
  /// `verticalBarFill`.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var barRise: Self { Self(.barRise) }
  /// The erased circle fill: ○ ◔ ◑ ◕ ●, finishing solid.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  public static var circleFill: Self { Self(.circleFill) }
  /// The erased braille sweep: a two-dot stroke going around the cell,
  /// ⠉ ⠘ ⠰ ⢠ ⣀ ⡄ ⠆ ⠃.
  public static var brailleSweep: Self { Self(.brailleSweep) }
  /// The erased diamond pulse: ◇ ◈ ◆ ◈, finishing on ◆.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var diamondPulse: Self { Self(.diamondPulse) }
  /// The erased braille dot orbit: one dot circling the cell,
  /// ⠁ ⠈ ⠐ ⠠ ⢀ ⡀ ⠄ ⠂.
  public static var brailleDotOrbit: Self { Self(.brailleDotOrbit) }
  /// The erased filled braille loop: ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏, finishing on ⣶.
  public static var brailleLoopFilled: Self { Self(.brailleLoopFilled) }
  /// The erased quadrant orbit: a quadrant block hopping clockwise from the
  /// lower left, ▖ ▘ ▝ ▗.
  public static var quadrantOrbit: Self { Self(.quadrantOrbit) }
  /// The erased clock face: a filled quadrant turning counterclockwise,
  /// ◷ ◶ ◵ ◴.
  public static var clockFace: Self { Self(.clockFace) }
  /// The erased half circle: ◓ ◑ ◒ ◐.
  /// Decorative. Frames mix Neutral and Ambiguous widths. Use `clockFace` for Neutral frames.
  public static var halfCircle: Self { Self(.halfCircle) }
  /// The erased triangle compass: ▴ ▸ ▾ ◂.
  public static var triangleCompass: Self { Self(.triangleCompass) }
  /// The erased braille ramp: a cell filling and emptying,
  /// ⣀ ⣤ ⣶ ⣾ ⣿ ⣾ ⣶ ⣤, finishing full.
  public static var brailleRamp: Self { Self(.brailleRamp) }
  /// The erased braille line pulse: ⠉ ⠒ ⣀ ⠒.
  public static var brailleLinePulse: Self { Self(.brailleLinePulse) }
  /// The erased dice roll: the six die faces, ⚀ ⚁ ⚂ ⚃ ⚄ ⚅.
  /// Decorative. Die faces may need a fallback font.
  public static var diceRoll: Self { Self(.diceRoll) }
  /// The erased box-corner orbit: ┌ ┐ ┘ └.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var boxCornerOrbit: Self { Self(.boxCornerOrbit) }
  /// The erased braille dot fade: one dot down the right column and back up
  /// the left, ⠈ ⠐ ⠠ ⠄ ⠂ ⠁.
  public static var brailleDotFade: Self { Self(.brailleDotFade) }
  /// The erased braille line sweep: a two-dot line rotating, ⠘ ⠰ ⠤ ⠆ ⠃ ⠉.
  public static var brailleLineSweep: Self { Self(.brailleLineSweep) }
  /// The erased braille ring: the `brailleRingFilled` frames
  /// ⣾ ⣷ ⣯ ⣟ ⡿ ⢿ ⣽ ⣻, ending blank.
  public static var brailleRing: Self { Self(.brailleRing) }
  /// The erased arc orbit: a quarter arc rotating clockwise, ◜ ◝ ◞ ◟.
  public static var arcOrbit: Self { Self(.arcOrbit) }
  /// The erased braille loop: ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏, the frames `automatic`
  /// renders.
  public static var brailleLoop: Self { Self(.brailleLoop) }
  /// The erased shade fade: █ ▓ ▒ ░, finishing solid.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  public static var shadeFade: Self { Self(.shadeFade) }
  /// The erased dot chase: three cells with one dot moving along them,
  /// `∙∙∙` `●∙∙` `∙●∙` `∙∙●`, finishing `●●●`.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  public static var dotChase: Self { Self(.dotChase) }
  /// The erased globe: 🌍 🌎 🌏, two cells wide.
  /// Decorative. Color emoji may use a different font.
  public static var globe: Self { Self(.globe) }
  /// The erased moon phases: 🌑 🌒 🌓 🌔 🌕 🌖 🌗 🌘, two cells wide, finishing
  /// full.
  /// Decorative. Color emoji may use a different font.
  public static var moonPhase: Self { Self(.moonPhase) }
  /// The erased segmented bar: ▱▱▱ filling to ▰▰▰ and emptying again,
  /// finishing full.
  public static var segmentedBar: Self { Self(.segmentedBar) }
  /// The erased arrow compass: a light arrow turning clockwise, ← ↑ → ↓.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var arrowCompass: Self { Self(.arrowCompass) }
  /// The erased glyph pulse: ᔐ ᯇ ᔑ ᯇ, finishing on ᦟ.
  /// Decorative. These script characters can draw from multiple fallback fonts.
  public static var glyphPulse: Self { Self(.glyphPulse) }
  /// The erased block corners: ▙ ▛ ▜ ▟, finishing on █.
  /// Decorative. The finishing glyph has Ambiguous width.
  public static var blockCorners: Self { Self(.blockCorners) }
  /// The erased horizontal bar fill: ▏ ▎ ▍ ▌ ▋ ▊ ▉ █, finishing full.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var horizontalBarFill: Self { Self(.horizontalBarFill) }
  /// The erased quadrant corners: a quadrant block hopping clockwise from the
  /// upper right, ▝ ▗ ▖ ▘, finishing on █.
  /// Decorative. The finishing glyph has Ambiguous width.
  public static var quadrantCorners: Self { Self(.quadrantCorners) }
  /// The erased vertical bar fill: ▁ ▂ ▃ ▄ ▅ ▆ ▇ █, finishing full. Identical
  /// to `barRise`.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var verticalBarFill: Self { Self(.verticalBarFill) }
  /// The erased heavy arrow compass: a double-stroke arrow turning clockwise
  /// from ⇑.
  /// Decorative. Frames mix Neutral and Ambiguous widths.
  public static var heavyArrowCompass: Self { Self(.heavyArrowCompass) }
  /// The erased line compass: │ ╱ ─ ╲, finishing on ┼.
  /// Decorative. The active glyphs have Ambiguous width.
  public static var lineCompass: Self { Self(.lineCompass) }
  /// The erased asterisk cycle: * · + ÷ at a slower 240 ms cadence.
  /// Decorative. Frames mix Narrow and Ambiguous widths. The asterisk can form an emoji keycap.
  public static var asteriskCycle: Self { Self(.asteriskCycle) }
  /// The erased ogham pulse: twenty frames climbing and descending the ᚁ-to-ᚅ
  /// and ᚆ-to-ᚊ ladders, finishing on ᚔ.
  /// Decorative. Ogham may need a fallback font.
  public static var oghamPulse: Self { Self(.oghamPulse) }
}

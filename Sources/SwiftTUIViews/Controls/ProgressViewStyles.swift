public import SwiftTUICore

/// Defines the visual composition of a ``ProgressView``.
///
/// A progress style is body-producing: ``makeBody(configuration:)`` receives a
/// ``ProgressViewStyleConfiguration`` and returns the replacement body. The
/// configuration hands the style the optional completed fraction, the optional
/// authored label slots, the bar width, a live phase for indeterminate
/// progress, and the reduced-motion policy in force.
///
/// The primitive keeps the cadence and the accessibility role: it owns the
/// task that advances ``ProgressViewStyleConfiguration/indeterminatePhase``,
/// its cancellation, and the decision not to start it under reduced motion or
/// stable output. A progress view takes no focus and has no routes, so a
/// style composes only appearance.
///
/// The linear styles include ``ThinProgressViewStyle`` and ``GradientProgressViewStyle``.
/// ``LinearProgressViewStyle`` draws a header and a
/// horizontal track, ``AutomaticProgressViewStyle`` is a fixed alias of it,
/// and ``CircularProgressViewStyle`` draws a ring for determinate progress and
/// composes a ``Spinner`` for indeterminate progress. Apply one with
/// `progressViewStyle(_:)`, which stores the style in the environment
/// for its subtree; the nearest modifier wins.
///
/// A conformance is a `Sendable` value type; a class cannot conform.
///
/// Each control has its own copy of the `State` that a style declares, in the
/// style or in a view that `makeBody` returns, because the body of a style has
/// its own node. Two controls with the same style do not share that state.
///
/// ```swift
/// struct PercentProgressViewStyle: ProgressViewStyle, Equatable {
///   func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
///     HStack(spacing: 1) {
///       configuration.label
///       if let fraction = configuration.fractionCompleted {
///         Text("\(Int((fraction * 100).rounded()))%")
///       } else {
///         Text(String(repeating: "·", count: configuration.barWidth) + "…")
///       }
///     }
///   }
/// }
///
/// ProgressView("Sync", value: done, total: 4)
///   .progressViewStyle(PercentProgressViewStyle())
/// ```
public protocol ProgressViewStyle: Sendable {
  /// The view type ``makeBody(configuration:)`` returns.
  associatedtype Body: View
  /// The label this style reports in snapshots, debug bundles, and style
  /// runtime issues.
  ///
  /// The default implementation reflects the conforming type's name; the
  /// built-ins pin their own, such as `"AnyProgressViewStyle.circular"`. It is
  /// diagnostic text, not identity: do not branch on it.
  var snapshotLabel: String { get }

  /// Composes the captured content and progress state into the rendered body.
  ///
  /// Runs on the main actor once per resolve of the styled progress view, and
  /// again on every phase step while indeterminate progress animates.
  ///
  /// - Parameter configuration: The optional fraction, the optional label
  ///   slots, the bar width, the indeterminate phase, and the reduced-motion
  ///   policy.
  /// - Returns: The replacement body for the progress view.
  @ViewBuilder @MainActor
  func makeBody(configuration: ProgressViewStyleConfiguration) -> Body

  /// Value-type conformance guard; use its default implementation.
  @_documentation(visibility: internal)
  static var _progressViewStyleValueTypeWitness: Void { get }
}

extension ProgressViewStyle {
  /// The reflected name of the conforming type, used unless the style pins a
  /// label of its own.
  public var snapshotLabel: String { String(reflecting: Self.self) }

  @_documentation(visibility: internal)
  public static var _progressViewStyleValueTypeWitness: Void { () }
}

extension ProgressViewStyle where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message: "SwiftTUI styles must be value types; a class cannot conform to ProgressViewStyle"
  )
  public static var _progressViewStyleValueTypeWitness: Void { () }
}

/// Authored content and primitive-owned state supplied to a ``ProgressViewStyle``.
///
/// ``Label`` and ``CurrentValueLabel`` are captured authored slots, both
/// optional: placing one in the style body renders the authored content with
/// the state and scope it was declared in. The remaining members are read-only
/// render state for this resolve, including the completed fraction, the bar
/// width, the live indeterminate phase, and the reduced-motion policy.
///
/// A progress view has no binding, no focus stop, and no routes, so a style
/// only arranges and paints what it is given.
public struct ProgressViewStyleConfiguration: Sendable {
  /// The captured authored label.
  ///
  /// Place it in the style body to render the caption; the authored content
  /// keeps its own state and authoring scope wherever it is placed.
  public struct Label: View, Sendable {
    package let payload: CapturedSubviewPayload

    package init<V: View>(
      stateOwnerScope: StateOwnerScope?,
      accessibilityContext: ResolveContext? = nil,
      @ViewBuilder content: @escaping @MainActor () -> V
    ) {
      payload = CapturedSubviewPayload(stateOwnerScope: stateOwnerScope, content: content)
        .anchored(in: accessibilityContext, slotName: "AuthoredLabel")
    }

    /// Captures `content` as the authored label of a fixture-constructed
    /// configuration for a style test.
    @_spi(StyleFixtures)
    public init<V: View>(@ViewBuilder content: @escaping @MainActor () -> V) {
      payload = CapturedSubviewPayload(content: content)
    }

    /// The captured authored content.
    public var body: some View { CapturedSubviewView(payload: payload) }
  }

  /// The captured authored current-value label.
  ///
  /// The value initializers author it as the summary text `"value/total"`; a
  /// custom label supplied to the full initializer is captured verbatim.
  public struct CurrentValueLabel: View, Sendable {
    package let payload: CapturedSubviewPayload

    package init<V: View>(
      stateOwnerScope: StateOwnerScope?,
      accessibilityContext: ResolveContext? = nil,
      @ViewBuilder content: @escaping @MainActor () -> V
    ) {
      payload = CapturedSubviewPayload(stateOwnerScope: stateOwnerScope, content: content)
        .anchored(in: accessibilityContext, slotName: "AuthoredValue")
    }

    /// Captures `content` as the authored current-value label of a
    /// fixture-constructed configuration for a style test.
    @_spi(StyleFixtures)
    public init<V: View>(@ViewBuilder content: @escaping @MainActor () -> V) {
      payload = CapturedSubviewPayload(content: content)
    }

    /// The captured authored content.
    public var body: some View { CapturedSubviewView(payload: payload) }
  }

  /// The completed fraction in `0...1`, or `nil` for indeterminate progress.
  ///
  /// The live path divides the declared value by the total and clamps the
  /// result, substituting zero for a value that is not finite; a fixture may
  /// supply any `Double`, so a style that derives a cell count from it should
  /// clamp as the built-ins do.
  public var fractionCompleted: Double?
  /// The captured authored label, or `nil` when the declaration has none.
  ///
  /// An explicitly authored `EmptyView` label is also `nil` here, because the
  /// unlabeled initializers author one; the group-box rule that an authored
  /// `EmptyView` is a present slot does not apply to this family.
  public var label: Label?
  /// The captured authored current-value label, or `nil` when the declaration
  /// has none.
  ///
  /// The same rule applies as for ``label``: an explicitly authored
  /// `EmptyView` reads as absent.
  public var currentValueLabel: CurrentValueLabel?
  /// The track width in terminal cells, at least `1`.
  ///
  /// It comes from the declaration's `barWidth` argument, which defaults to
  /// `12`; the primitive raises a smaller authored value to `1`. A style may
  /// draw any width, and nothing requires it to draw a track at all.
  public var barWidth: Int
  /// The number of 120 ms intervals since this scene’s monotonic clock started,
  /// while indeterminate progress animates.
  ///
  /// It is `0` for determinate progress and whenever the animation is
  /// suppressed. Take it modulo a period to place a moving band; it wraps
  /// around at the end of `UInt64` rather than trapping.
  public var indeterminatePhase: UInt64
  /// Whether motion is reduced for this resolve.
  ///
  /// It is `true` when the reduced-motion accessibility preference is set or
  /// when stable output is on, so a style sees the combined rendering policy
  /// rather than the accessibility preference alone. The primitive schedules
  /// no phase task under it. The built-ins keep determinate values visible
  /// and use a static indicator for indeterminate work.
  public var accessibilityReduceMotion: Bool
  /// The `StyleEnvironmentSnapshot` for this resolve: the terminal
  /// appearance, the active theme, the ambient foreground and tint paints,
  /// the enabled state, and the cell metrics.
  public var styleEnvironment: StyleEnvironmentSnapshot

  /// Whether the work has no measurable fraction, that is whether
  /// ``fractionCompleted`` is `nil`.
  public var isIndeterminate: Bool { fractionCompleted == nil }

  /// Constructs a configuration for a style test.
  ///
  /// The arguments follow this type's stored-property declaration order.
  /// `indeterminatePhase` defaults to zero, the value a live determinate
  /// progress view supplies.
  @_spi(StyleFixtures)
  public init(
    fractionCompleted: Double?,
    label: Label?,
    currentValueLabel: CurrentValueLabel?,
    barWidth: Int,
    indeterminatePhase: UInt64 = 0,
    accessibilityReduceMotion: Bool,
    styleEnvironment: StyleEnvironmentSnapshot
  ) {
    self.fractionCompleted = fractionCompleted
    self.label = label
    self.currentValueLabel = currentValueLabel
    self.barWidth = barWidth
    self.indeterminatePhase = indeterminatePhase
    self.accessibilityReduceMotion = accessibilityReduceMotion
    self.styleEnvironment = styleEnvironment
  }
}

/// Type-erased storage for a concrete ``ProgressViewStyle``, the value the
/// environment carries.
public struct AnyProgressViewStyle: Sendable, CustomStringConvertible, CustomDebugStringConvertible
{
  package let snapshotLabel: String
  private let box: any AnyProgressViewStyleBox

  /// Wraps a concrete progress style for the environment.
  ///
  /// The generic `progressViewStyle(_:)` overload calls this for you.
  ///
  /// - Parameter style: The style to erase.
  public init<S: ProgressViewStyle>(_ style: S) {
    snapshotLabel = style.snapshotLabel
    box = ConcreteStyleBox(style: style)
  }

  /// The wrapped style's `snapshotLabel`.
  public var description: String { snapshotLabel }
  /// The wrapped style's `snapshotLabel`.
  public var debugDescription: String { snapshotLabel }

  /// The ``AutomaticProgressViewStyle`` treatment, a fixed alias of
  /// ``AnyProgressViewStyle/linear``.
  public static var automatic: Self {
    Self(AutomaticProgressViewStyle())
  }
  /// The ``LinearProgressViewStyle`` treatment: a header row above a
  /// horizontal track.
  public static var linear: Self {
    Self(LinearProgressViewStyle())
  }
  /// The ``CircularProgressViewStyle`` treatment: a five-step ring for
  /// determinate progress, a composed ``Spinner`` for indeterminate progress.
  public static var circular: Self {
    Self(CircularProgressViewStyle())
  }

  /// A light line with a heavy completed portion.
  public static var thin: Self { Self(ThinProgressViewStyle()) }
  /// A bar painted twice per cell.
  public static var gradient: Self { Self(GradientProgressViewStyle()) }

  @MainActor
  package func resolveBody(
    configuration: ProgressViewStyleConfiguration, in context: ResolveContext
  ) -> ResolveWork<ResolvedNode> {
    box.resolveBody(configuration: configuration, in: context)
  }
}

extension AnyProgressViewStyle: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else { return false }
    return box.isEqualForReuse(to: other.box)
  }
}

/// The `automatic` treatment for ``ProgressView``: a fixed alias of
/// ``LinearProgressViewStyle``.
///
/// It renders exactly what the linear style renders and exists so that
/// `.automatic` names one documented treatment rather than a hidden second
/// one. It reports its own snapshot label.
public struct AutomaticProgressViewStyle: ProgressViewStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyProgressViewStyle.automatic" }

  /// Composes the linear treatment's body: the header, then the track.
  ///
  /// - Parameter configuration: The progress view's captured content and state.
  /// - Returns: The same body ``LinearProgressViewStyle`` produces.
  @MainActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    LinearProgressViewStyleBody(configuration: configuration)
  }
}

extension ProgressViewStyle where Self == AutomaticProgressViewStyle {
  /// The automatic progress treatment, spelled `.automatic` wherever a
  /// ``ProgressViewStyle`` is expected.
  public static var automatic: AutomaticProgressViewStyle { .init() }
}

extension AutomaticProgressViewStyle: ReuseTransparentStyle {}

/// The `linear` treatment for ``ProgressView``: a header row above a
/// horizontal track.
///
/// The header places the label in the theme's accent border role and pushes
/// the current-value label to the trailing edge with a spacer, and is omitted
/// when the declaration has neither. Determinate progress draws its fill and
/// track from the environment's chrome glyphs. The standard tier uses `█` in
/// the tint paint, an eighth-block end and `─` in the separator paint. Indeterminate progress moves a band
/// of about a third of the width along the track, stepping with
/// ``ProgressViewStyleConfiguration/indeterminatePhase``. Under reduced motion
/// or stable output the track stays visible. Indeterminate progress shows
/// an empty track without the moving band.
public struct LinearProgressViewStyle: ProgressViewStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyProgressViewStyle.linear" }

  /// Composes the header and the determinate or moving track into a column.
  ///
  /// - Parameter configuration: The progress view's captured content and state.
  /// - Returns: The linear body for the progress view.
  @MainActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    LinearProgressViewStyleBody(configuration: configuration)
  }
}

extension ProgressViewStyle where Self == LinearProgressViewStyle {
  /// The linear progress treatment, spelled `.linear` wherever a
  /// ``ProgressViewStyle`` is expected.
  public static var linear: LinearProgressViewStyle { .init() }
}

extension LinearProgressViewStyle: ReuseTransparentStyle {}

/// A linear track that advances by half a cell, as in `━━━━━━━╸────`.
///
/// ```swift
/// ProgressView(value: 0.625).progressViewStyle(.thin)
/// ```
public struct ThinProgressViewStyle: ProgressViewStyle, ReuseTransparentStyle {
  public init() {}
  public var snapshotLabel: String { "AnyProgressViewStyle.thin" }
  @MainActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    LinearProgressViewStyleBody(configuration: configuration, treatment: .thin)
  }
}

extension ProgressViewStyle where Self == ThinProgressViewStyle {
  /// A half-cell line track.
  public static var thin: Self { .init() }
}

/// A two-sample linear bar, as in `▌▌▌▌▌▌──────` at half capacity.
///
/// Each `▌` carries two adjacent colors, from the tint to the success color
/// by default. At 16 colors or less, or in ASCII, the bar uses a flat fill.
///
/// ```swift
/// ProgressView(value: 0.5).progressViewStyle(.gradient)
/// ```
public struct GradientProgressViewStyle: ProgressViewStyle, Equatable {
  public var start: Color?
  public var end: Color?
  public init(start: Color? = nil, end: Color? = nil) {
    self.start = start
    self.end = end
  }
  public var snapshotLabel: String { "AnyProgressViewStyle.gradient" }
  @MainActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    LinearProgressViewStyleBody(configuration: configuration, treatment: .gradient(self))
  }
}

extension ProgressViewStyle where Self == GradientProgressViewStyle {
  /// A bar that samples its colors twice per cell.
  public static var gradient: Self { .init() }
}

/// The `circular` treatment for ``ProgressView``: a ring glyph under the same
/// header, or a composed spinner.
///
/// Determinate progress rounds the fraction to the nearest ring in the chrome
/// glyphs and paints it with the tint. The standard tier uses `○`, `◔`, `◑`, `◕`, `●`.
/// Indeterminate progress composes a ``Spinner``,
/// which picks up the nearest ``SpinnerStyle`` from the environment, so
/// `.spinnerStyle(...)` around the progress view changes its glyphs and
/// cadence. Under reduced motion or stable output the determinate ring stays
/// visible and indeterminate progress shows the static pending glyph without a spinner task.
public struct CircularProgressViewStyle: ProgressViewStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyProgressViewStyle.circular" }

  /// Composes the header and either the ring glyph or a ``Spinner`` into a
  /// column.
  ///
  /// - Parameter configuration: The progress view's captured content and state.
  /// - Returns: The circular body for the progress view.
  @MainActor
  public func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    CircularProgressViewStyleBody(configuration: configuration)
  }
}

extension ProgressViewStyle where Self == CircularProgressViewStyle {
  /// The circular progress treatment, spelled `.circular` wherever a
  /// ``ProgressViewStyle`` is expected.
  public static var circular: CircularProgressViewStyle { .init() }
}

extension CircularProgressViewStyle: ReuseTransparentStyle {}

private protocol AnyProgressViewStyleBox: AnyStyleBox {

  @MainActor
  func resolveBody(configuration: ProgressViewStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
}

extension ConcreteStyleBox: AnyProgressViewStyleBox where S: ProgressViewStyle {

  @MainActor
  func resolveBody(configuration: ProgressViewStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
  {
    resolveBody(
      configuration: configuration, styleLabel: style.snapshotLabel, in: context,
      makeBody: { style, configuration in style.makeBody(configuration: configuration) })
  }
}

private struct ProgressStyleHeader: View {
  let configuration: ProgressViewStyleConfiguration

  var body: some View {
    if configuration.label != nil || configuration.currentValueLabel != nil {
      HStack(alignment: .center, spacing: 1) {
        if let label = configuration.label {
          label.foregroundStyle(.terminalBorder(.accent))
        }
        if let value = configuration.currentValueLabel {
          Spacer()
          value.foregroundStyle(.separator)
        }
      }
    }
  }
}

private struct LinearProgressViewStyleBody: View {
  enum Treatment: Sendable {
    case standard, thin
    case gradient(GradientProgressViewStyle)
  }
  let configuration: ProgressViewStyleConfiguration
  var treatment = Treatment.standard

  var body: some View {
    let width = max(1, configuration.barWidth)
    let environment = configuration.styleEnvironment
    VStack(alignment: .leading, spacing: 0) {
      ProgressStyleHeader(configuration: configuration)
      if let fraction = configuration.fractionCompleted {
        let normalized = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        switch treatment {
        case .thin where environment.glyphTier != .ascii:
          let length = (normalized * Double(width) * 2).rounded() / 2
          let full = length >= Double(width) ? width : Int(length)
          let half = length > Double(full)
          HStack(spacing: 0) {
            Text(String(repeating: "━", count: full) + (half ? "╸" : "")).foregroundStyle(.tint)
            Text(String(repeating: "─", count: width - full - (half ? 1 : 0)))
              .foregroundStyle(.separator)
          }
        case .gradient(let style) where environment.glyphTier != .ascii:
          EnvironmentReader(\.colorLevel) { level in
            if level > .ansi16 {
              let cells = SubcellFill(length: normalized * Double(width))
              Canvas(
                ProgressGradient(
                  width: width, cells: cells, track: environment.chromeGlyphs.metricTrack,
                  separator: environment.theme.separator,
                  start: style.start ?? environment.theme.tint,
                  end: style.end ?? environment.theme.success)
              )
              .frame(width: width, height: 1)
              .accessibilityHidden()
            } else {
              flatBar(fraction: normalized, width: width)
            }
          }
        default:
          flatBar(fraction: normalized, width: width)
        }
      } else if configuration.accessibilityReduceMotion {
        Text(String(repeating: environment.metricCell(\.metricTrack), count: width))
          .foregroundStyle(.separator)
      } else {
        EnvironmentReader(\.colorLevel) { level in
          Canvas(
            ProgressPulse(
              width: width, phase: configuration.indeterminatePhase, level: level,
              fill: environment.chromeGlyphs.progressFill,
              track: environment.chromeGlyphs.metricTrack,
              tint: environment.theme.tint, separator: environment.theme.separator)
          )
          .frame(width: width, height: 1)
          .accessibilityHidden()
        }
      }
    }
  }

  private func flatBar(fraction: Double, width: Int) -> some View {
    let track = metricTrackString(
      fraction: fraction, barWidth: width, environment: configuration.styleEnvironment)
    return HStack(alignment: .center, spacing: 0) {
      Text(track.filled).foregroundStyle(.tint)
      Text(track.empty).foregroundStyle(.separator)
    }
  }
}

private struct ProgressGradient: CanvasDrawing {
  var width: Int
  var cells: SubcellFill
  var track: Character
  var separator: Color
  var start: Color
  var end: Color

  func draw(into context: inout CanvasContext) {
    func sample(_ x: Double) -> Color {
      start.interpolated(to: end, progress: x / Double(width), method: .perceptual)
    }
    for x in 0..<min(width, context.size.width) {
      let point = CellPoint(x: x, y: 0)
      guard x < cells.count else {
        context.setCell(at: point, character: track, foreground: separator)
        continue
      }
      let cell = cells[x]
      let full = cell.eighths == 8
      context.setCell(
        at: point, character: full ? "▌" : cell.glyph,
        foreground: sample(Double(x) + 0.25),
        background: full ? sample(Double(x) + 0.75) : nil)
    }
  }
}

private struct ProgressPulse: CanvasDrawing {
  let width: Int
  let phase: UInt64
  let level: HostColorLevel
  let fill: Character
  let track: Character
  let tint: Color
  let separator: Color

  func draw(into context: inout CanvasContext) {
    let band = width / 3 + (width % 3 == 0 ? 0 : 1)
    let travel = UInt64(width - band)
    let position = phase % max(1, 2 * travel)
    let start = Int(position > travel ? 2 * travel - position : position)
    for x in 0..<min(width, context.size.width) {
      let point = CellPoint(x: x, y: 0)
      let index = x - start
      guard (0..<band).contains(index) else {
        context.setCell(at: point, character: track, foreground: separator)
        continue
      }
      let edge = min(index, band - index - 1)
      let strength = Double(edge + 1) / Double(band / 2 + band % 2)
      let color =
        level == .trueColor
        ? separator.interpolated(to: tint, progress: strength, method: .perceptual) : tint
      let glyph: Character =
        level == .ansi256 && fill == "█" && strength < 1
        ? (strength <= 0.33 ? "░" : strength <= 0.66 ? "▒" : "▓") : fill
      context.setCell(at: point, character: glyph, foreground: color)
    }
  }
}

private struct CircularProgressViewStyleBody: View {
  let configuration: ProgressViewStyleConfiguration

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ProgressStyleHeader(configuration: configuration)
      if let fraction = configuration.fractionCompleted {
        let normalized = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        Text(configuration.styleEnvironment.progressRing(fraction: normalized))
          .foregroundStyle(.tint)
      } else if configuration.accessibilityReduceMotion {
        Text(configuration.styleEnvironment.metricCell(\.progressPending)).foregroundStyle(.tint)
      } else {
        Spinner()
      }
    }
  }
}

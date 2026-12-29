public import SwiftTUICore

/// Defines the visual composition of a ``Toggle``.
///
/// A toggle style is body-producing: for every pass the primitive resolves a
/// ``ToggleStyleConfiguration`` and calls
/// ``ToggleStyle/makeBody(configuration:)``, and the returned view stands in for
/// the toggle. The configuration carries the captured authored label, the state
/// binding, and read-only render state.
///
/// The style owns appearance only. The focus stop, the activation keys and
/// pointer route, and the accessibility semantics stay with the primitive
/// whatever the style returns, and the binding writes through to the authored
/// source of truth.
///
/// Apply a style with `toggleStyle(_:)`. The value is stored in the environment
/// for the subtree, so the nearest modifier wins. The built-ins are
/// ``AnyToggleStyle/automatic`` (radio glyphs), ``AnyToggleStyle/checkbox``
/// (checkbox glyphs), ``SwitchToggleStyle`` (a sliding switch) and
/// ``AnyToggleStyle/button`` (a highlighted row).
///
/// A conforming type must be a value type (a struct or an enum) and `Sendable`;
/// a class conformance does not compile.
///
/// Each control has its own copy of the `State` that a style declares, in the
/// style or in a view that `makeBody` returns, because the body of a style has
/// its own node. Two controls with the same style do not share that state.
///
/// ```swift
/// struct SquareKnobToggleStyle: ToggleStyle, Equatable {
///   func makeBody(configuration: ToggleStyleConfiguration) -> some View {
///     HStack(spacing: 1) {
///       Text(configuration.isOn ? "[  ■]" : "[■  ]")
///         .foregroundStyle(
///           configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator)
///         )
///       configuration.label
///     }
///   }
/// }
/// ```
public protocol ToggleStyle: Sendable {
  /// The view type this style returns for a toggle.
  associatedtype Body: View
  /// The label reported for this style in snapshots and diagnostics.
  ///
  /// The default implementation returns the reflected type name. It is
  /// diagnostic text: reuse and identity never depend on its value.
  var snapshotLabel: String { get }

  /// Builds the view that renders in the toggle's place.
  ///
  /// - Parameter configuration: The captured label, the state binding, and the
  ///   render state of this toggle.
  /// - Returns: The replacement body for the control.
  @ViewBuilder @MainActor
  func makeBody(configuration: ToggleStyleConfiguration) -> Body

  /// Value-type conformance guard; use its default implementation.
  @_documentation(visibility: internal)
  static var _toggleStyleValueTypeWitness: Void { get }
}

extension ToggleStyle {
  /// The reflected name of the conforming type, used when a style does not
  /// supply a label of its own.
  public var snapshotLabel: String { String(reflecting: Self.self) }

  @_documentation(visibility: internal)
  public static var _toggleStyleValueTypeWitness: Void { () }
}

extension ToggleStyle where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message: "SwiftTUI styles must be value types; a class cannot conform to ToggleStyle"
  )
  public static var _toggleStyleValueTypeWitness: Void { () }
}

/// Authored content and primitive-owned state supplied to a ``ToggleStyle``.
///
/// ``label`` is a captured authored slot: it keeps the state, environment, and
/// preferences of the scope it was written in, so it renders correctly wherever
/// the style places it. ``isOn`` is the live binding to the authored source of
/// truth. The remaining members are read-only render state the primitive
/// resolved for this pass.
public struct ToggleStyleConfiguration: Sendable {
  /// The captured authored label.
  ///
  /// Place it in the body to render the toggle's title. Because the content
  /// keeps the scope it was authored in, its state, environment values, and
  /// preferences survive wherever the style puts it.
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

    /// Captures authored content for a style fixture.
    @_spi(StyleFixtures)
    public init<V: View>(@ViewBuilder content: @escaping @MainActor () -> V) {
      payload = CapturedSubviewPayload(content: content)
    }

    /// The captured authored content.
    public var body: some View { CapturedSubviewView(payload: payload) }
  }

  /// The captured authored label, placed in the body to render the toggle's
  /// title.
  public var label: Label
  /// The toggle's state, as a binding to the authored source of truth.
  ///
  /// Reading it tells the style which glyph or highlight to draw; writing to it
  /// flips the control and the write reaches the authored storage, so a style
  /// can offer its own affordance for changing the value. The binding is the
  /// control's own: a style reads and writes through it but cannot substitute a
  /// different source of truth.
  @Binding public var isOn: Bool
  /// Whether the toggle should render a mixed state.
  ///
  /// Reserved. The primitive always reports `false` today, because no ``Toggle``
  /// initializer produces a mixed state; only a fixture can set it. The glyph
  /// built-ins already answer it, drawing `◐` and `⊟`.
  public var isMixed: Bool
  /// Whether the toggle accepts activation. A disabled toggle still renders,
  /// dimmed by the row chrome the built-ins resolve.
  public var isEnabled: Bool
  /// Whether the toggle owns keyboard focus, regardless of whether a focus
  /// treatment is allowed.
  public var isFocused: Bool
  /// Whether the environment permits a focus treatment; `focusEffectDisabled()`
  /// clears it while the toggle stays focused.
  /// Draw a focus treatment only when this and ``isFocused`` are both true.
  public var showsFocusEffect: Bool
  /// Whether a pointer press is currently held on the toggle. A keyboard
  /// activation does not set it.
  public var isPressed: Bool
  /// The resolved style environment for this pass: the theme, its semantic
  /// colors, the enablement flag, and the `controlChrome`/`rowChrome` helpers a
  /// custom style uses to match the built-in treatments.
  public var styleEnvironment: StyleEnvironmentSnapshot

  /// Constructs a configuration for a style test.
  ///
  /// This is also the framework's own construction path; the parameters mirror
  /// the stored properties in declaration order, and the `isOn` binding a
  /// fixture passes in is the one the style writes to.
  @_spi(StyleFixtures)
  public init(
    label: Label,
    isOn: Binding<Bool>,
    isMixed: Bool,
    isEnabled: Bool,
    isFocused: Bool,
    showsFocusEffect: Bool,
    isPressed: Bool,
    styleEnvironment: StyleEnvironmentSnapshot
  ) {
    self.label = label
    self._isOn = isOn
    self.isMixed = isMixed
    self.isEnabled = isEnabled
    self.isFocused = isFocused
    self.showsFocusEffect = showsFocusEffect
    self.isPressed = isPressed
    self.styleEnvironment = styleEnvironment
  }
}

/// Type-erased storage for a concrete ``ToggleStyle``.
///
/// `toggleStyle(_:)` wraps a concrete style in this type before storing it for
/// the subtree. The built-ins are exposed as statics here as well as on
/// ``ToggleStyle`` itself.
public struct AnyToggleStyle: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  package let snapshotLabel: String
  private let box: any AnyToggleStyleBox

  /// Wraps a concrete toggle style for storage in the environment.
  ///
  /// The style's ``ToggleStyle/snapshotLabel`` is captured here and reported as
  /// this value's description.
  ///
  /// - Parameter style: The concrete style to erase.
  public init<S: ToggleStyle>(_ style: S) {
    snapshotLabel = style.snapshotLabel
    box = ConcreteStyleBox(style: style)
  }

  /// The wrapped style's `snapshotLabel`.
  public var description: String { snapshotLabel }
  /// The wrapped style's `snapshotLabel`.
  public var debugDescription: String { snapshotLabel }

  /// The default toggle treatment places a radio mark before the label on a
  /// row that highlights while focused or pressed. It uses the same marks as
  /// ``RadioGroupPickerStyle``.
  public static var automatic: Self {
    Self(AutomaticToggleStyle())
  }
  /// The same row as ``AnyToggleStyle/automatic`` with checkbox marks.
  public static var checkbox: Self {
    Self(CheckboxToggleStyle())
  }
  /// A sliding switch. The knob moves toward the trailing edge when on.
  public static var `switch`: Self { Self(SwitchToggleStyle()) }
  /// A padded label highlighted while on, focused, or pressed. Differentiate
  /// Without Color adds a marker for the current toggle state.
  public static var button: Self {
    Self(ButtonToggleStyle())
  }

  @MainActor
  package func resolveBody(configuration: ToggleStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
  {
    box.resolveBody(configuration: configuration, in: context)
  }
}

extension AnyToggleStyle: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else { return false }
    return box.isEqualForReuse(to: other.box)
  }
}

/// The `automatic` treatment for ``Toggle``: a radio glyph before the label.
///
/// The standard tier shows `○` when off, `◉` when on, and `◐` for the reserved
/// mixed state. The ASCII and basic tiers use `( )`, `(*)` and `(-)`.
/// The row carries the focus treatment while the toggle is focused and
/// ``ToggleStyleConfiguration/showsFocusEffect`` is true, and its background is
/// highlighted while it carries that treatment or is pressed.
public struct AutomaticToggleStyle: ToggleStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyToggleStyle.automatic" }

  /// Builds the glyph row with the radio glyph set.
  ///
  /// - Parameter configuration: The captured label, state binding, and render
  ///   state.
  /// - Returns: The radio-glyph toggle body.
  @MainActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    let marks = configuration.styleEnvironment.chromeGlyphs
    GlyphToggleStyleBody(
      configuration: configuration,
      glyphs: .init(off: marks.radioOff, on: marks.radioOn, mixed: marks.radioMixed))
  }
}

extension ToggleStyle where Self == AutomaticToggleStyle {
  /// The ``AutomaticToggleStyle`` value, so `.automatic` resolves wherever a
  /// concrete ``ToggleStyle`` is expected.
  public static var automatic: AutomaticToggleStyle { .init() }
}

extension AutomaticToggleStyle: ReuseTransparentStyle {}

/// The `checkbox` treatment for ``Toggle``: a checkbox glyph before the label.
///
/// The standard tier uses `☐` when off, `☒` when on, and `⊟` for the reserved
/// mixed state. The ASCII and basic tiers use `[ ]`, `[x]` and `[-]`.
public struct CheckboxToggleStyle: ToggleStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyToggleStyle.checkbox" }

  /// Builds the glyph row with the checkbox glyph set.
  ///
  /// - Parameter configuration: The captured label, state binding, and render
  ///   state.
  /// - Returns: The checkbox-glyph toggle body.
  @MainActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    let marks = configuration.styleEnvironment.chromeGlyphs
    GlyphToggleStyleBody(
      configuration: configuration,
      glyphs: .init(off: marks.checkboxOff, on: marks.checkboxOn, mixed: marks.checkboxMixed))
  }
}

extension ToggleStyle where Self == CheckboxToggleStyle {
  /// The ``CheckboxToggleStyle`` value, so `.checkbox` resolves wherever a
  /// concrete ``ToggleStyle`` is expected.
  public static var checkbox: CheckboxToggleStyle { .init() }
}

extension CheckboxToggleStyle: ReuseTransparentStyle {}

/// A switch with a hollow knob when off and a filled knob when on.
///
/// `Toggle("Sound", isOn: $sound).toggleStyle(.switch)` draws `○━━` or `━━●`.
/// The switch mirrors under a right-to-left layout direction. Basic and ASCII
/// tiers use the equal-width labels `[off]` and `[on ]` in either direction.
public struct SwitchToggleStyle: ToggleStyle {
  public init() {}
  public var snapshotLabel: String { "AnyToggleStyle.switch" }

  @MainActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    EnvironmentReader(\.layoutDirection) { direction in
      let environment = configuration.styleEnvironment
      let marks = environment.chromeGlyphs
      let mirror = direction == .rightToLeft && environment.glyphTier >= .standard
      GlyphToggleStyleBody(
        configuration: configuration,
        glyphs: .init(
          off: mirror ? String(marks.switchOff.reversed()) : marks.switchOff,
          on: mirror ? String(marks.switchOn.reversed()) : marks.switchOn,
          mixed: marks.switchMixed))
    }
  }
}

extension ToggleStyle where Self == SwitchToggleStyle {
  /// A sliding switch, as in `.toggleStyle(.switch)`.
  public static var `switch`: SwitchToggleStyle { .init() }
}

extension SwitchToggleStyle: ReuseTransparentStyle {}

/// The `button` treatment for ``Toggle`` places the label on a highlighted row.
///
/// Differentiate Without Color adds `[ ]`, `[x]` or `[-]` for off, on or mixed.
/// The row takes one cell of horizontal padding, resolves its
/// chrome as selected while the toggle is on (or in the reserved mixed state),
/// and is highlighted while it is on, focused, or pressed. When focus,
/// a press, or the disabled palette already determines the row color, the
/// selected row swaps ink and fill to preserve the value and its contrast.
public struct ButtonToggleStyle: ToggleStyle {
  /// Creates the style.
  public init() {}
  /// The label reported in snapshots and diagnostics.
  public var snapshotLabel: String { "AnyToggleStyle.button" }

  /// Builds the padded, highlightable label row.
  ///
  /// - Parameter configuration: The captured label, state binding, and render
  ///   state.
  /// - Returns: The button-shaped toggle body.
  @MainActor
  public func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    ButtonToggleStyleBody(configuration: configuration)
  }
}

extension ToggleStyle where Self == ButtonToggleStyle {
  /// The ``ButtonToggleStyle`` value, so `.button` resolves wherever a concrete
  /// ``ToggleStyle`` is expected.
  public static var button: ButtonToggleStyle { .init() }
}

extension ButtonToggleStyle: ReuseTransparentStyle {}

private protocol AnyToggleStyleBox: AnyStyleBox {

  @MainActor
  func resolveBody(configuration: ToggleStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
}

extension ConcreteStyleBox: AnyToggleStyleBox where S: ToggleStyle {

  @MainActor
  func resolveBody(configuration: ToggleStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
  {
    resolveBody(
      configuration: configuration, styleLabel: style.snapshotLabel, in: context,
      makeBody: { style, configuration in style.makeBody(configuration: configuration) })
  }
}

/// The off, on, and mixed glyphs of a glyph-led toggle row.
private struct ToggleGlyphs {
  let off: String
  let on: String
  let mixed: String
}

/// The automatic and checkbox treatments: a state glyph before the label.
private struct GlyphToggleStyleBody: View {
  let configuration: ToggleStyleConfiguration
  let glyphs: ToggleGlyphs

  var body: some View {
    let showsFocus = configuration.isFocused && configuration.showsFocusEffect
    let chrome = configuration.styleEnvironment.rowChrome(
      isEnabled: configuration.isEnabled,
      isFocused: showsFocus,
      isPressed: configuration.isPressed)
    ControlStyleRow(
      chrome: chrome, showsFocus: showsFocus,
      isPressed: configuration.isPressed, styleEnvironment: configuration.styleEnvironment
    ) {
      Text(configuration.isMixed ? glyphs.mixed : configuration.isOn ? glyphs.on : glyphs.off)
        .foregroundStyle(chrome.foregroundStyle)
      configuration.label
    }
  }
}

private struct ButtonToggleStyleBody: View {
  let configuration: ToggleStyleConfiguration

  private func rowChrome(selected: Bool, showsFocus: Bool) -> ControlChrome {
    var chrome = configuration.styleEnvironment.rowChrome(
      isEnabled: configuration.isEnabled,
      isFocused: showsFocus,
      isPressed: configuration.isPressed, isSelected: selected)
    if selected && (!configuration.isEnabled || showsFocus || configuration.isPressed) {
      let ink = chrome.foregroundStyle
      chrome.foregroundStyle = chrome.contentBackgroundStyle
      chrome.contentBackgroundStyle = ink
    }
    return chrome
  }

  var body: some View {
    let showsFocus = configuration.isFocused && configuration.showsFocusEffect
    let selected = configuration.isOn || configuration.isMixed
    let chrome = rowChrome(selected: selected, showsFocus: showsFocus)
    ControlStyleRow(
      chrome: chrome, showsFocus: showsFocus,
      isPressed: configuration.isPressed, styleEnvironment: configuration.styleEnvironment,
      isSelected: selected
    ) {
      if configuration.styleEnvironment.differentiatesWithoutColor {
        let marks = configuration.styleEnvironment.chromeGlyphs
        Text(
          configuration.isMixed
            ? marks.buttonToggleMixed
            : configuration.isOn ? marks.buttonToggleOn : marks.buttonToggleOff)
      }
      configuration.label
    }
    .padding(.horizontal, 1)
  }
}

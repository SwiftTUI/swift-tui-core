/// The symbols built-in styles use to measure and draw controls.
///
/// Start with the table for the host's `glyphTier`, change individual entries,
/// then pass the result to `environment(\.chromeGlyphs, …)`. A change applies to
/// the entire subtree, including custom styles that read the style environment.
/// The table has value semantics. Copies share immutable storage until edited.
///
/// Radio and checkbox marks may span several cells. Keep the alternatives for
/// each state the same width to avoid shifting the label. Use one printable
/// cell for rails, rules, thumbs, cursors, arrows and other fixed-width slots.
@dynamicMemberLookup
public struct ChromeGlyphs: Equatable, Sendable {
  /// The writable entries of a glyph table, accessed directly on `ChromeGlyphs`.
  ///
  /// For example, `glyphs.radioOn = "(+)"` changes the selected radio mark
  /// in both a toggle and a radio-group picker.
  public struct Symbols: Equatable, Sendable {
    /// Keycap symbols and footer separator.
    public var keys = KeySymbols()
    /// Leading rail of a focused control or selected picker option.
    public var focusRail: Character = BorderSet.accentBar.left
    /// Unselected radio option or off toggle.
    public var radioOff = "○"
    /// Selected radio option or on toggle.
    public var radioOn = "◉"
    /// Mixed radio state.
    public var radioMixed = "◐"
    /// Switch track with the knob at the leading edge when off.
    public var switchOff = "○━━"
    /// Switch track with the knob at the trailing edge when on.
    public var switchOn = "━━●"
    /// Indeterminate switch.
    public var switchMixed = "━◐━"
    /// Unchecked checkbox.
    public var checkboxOff = "☐"
    /// Checked checkbox.
    public var checkboxOn = "☒"
    /// Partially checked checkbox.
    public var checkboxMixed = "⊟"
    /// On state of a button toggle when color alone cannot convey selection.
    public var buttonToggleOn = "[x]"
    /// Off state of a button toggle when color alone cannot convey selection.
    public var buttonToggleOff = "[ ]"
    /// Mixed state of a button toggle when color alone cannot convey selection.
    public var buttonToggleMixed = "[-]"
    /// Disclosure mark for expanded content.
    public var disclosureOpen = "▾"
    /// Disclosure mark for collapsed content.
    public var disclosureClosed = "▸"
    /// Trigger of an expanded menu or picker.
    public var menuOpen = "▴"
    /// Trigger of a collapsed menu or picker.
    public var menuClosed = "▾"
    /// More rows are available above the viewport.
    public var overflowUp = "↑"
    /// More rows are available below the viewport.
    public var overflowDown = "↓"
    /// Decrement arrow for an enabled stepper.
    public var stepperDecrement = "◂"
    /// Increment arrow for an enabled stepper.
    public var stepperIncrement = "▸"
    /// Decrement arrow at the lower bound.
    public var stepperDecrementDisabled = "◃"
    /// Increment arrow at the upper bound.
    public var stepperIncrementDisabled = "▹"
    /// Decrement sign of a compact stepper.
    public var stepperMinus = "−"
    /// Increment sign of a compact stepper.
    public var stepperPlus = "+"
    /// Limit cue on a compact stepper when differentiating without color.
    public var stepperLimit = "x"
    /// Leading selection bracket of a segmented picker.
    public var segmentLeading = "["
    /// Trailing selection bracket of a segmented picker.
    public var segmentTrailing = "]"

    /// Filled cell of a linear progress bar.
    public var progressFill: Character = "█"
    /// Unfilled cell of a progress bar or slider.
    public var metricTrack: Character = "─"
    /// Cell before the slider thumb.
    public var sliderFill: Character = "━"
    /// Current position on the slider track.
    public var sliderThumb: Character = "●"
    /// Thumb on a vertical indicator.
    public var verticalScrollThumb: Character = "▐"
    /// Thumb on a horizontal indicator.
    public var horizontalScrollThumb: Character = "▂"
    /// Thumb for an axis with focus when differentiating without color.
    public var focusedScrollThumb: Character = "█"
    /// Static mark for indeterminate circular progress.
    public var progressPending: Character = "…"
    /// Empty to full, in order.
    public var progressRings = ["○", "◔", "◑", "◕", "●"]
    /// Frames of the automatic spinner, in order.
    public var spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    /// Selection rail in the first cell of a list gutter.
    public var listMarker: Character = BorderSet.accentBar.left
    /// Current keyboard position in a list or table.
    public var selectionCursor: Character = ">"
    /// Selected table row outside the current keyboard position.
    public var tableMember: Character = "*"
    /// Selected table row at the current keyboard position.
    public var tableActiveMember: Character = "+"
    /// Stroke palettes of an inset or automatic table.
    public var insetTable = TableBorderGlyphs.insetGrouped
    /// Stroke palettes of a bordered table.
    public var borderedTable = TableBorderGlyphs.plain
    /// Frame of a focused table when differentiating without color.
    public var focusedTableRule = BorderSet.heavy
    /// Connectors for a rounded or automatic outline.
    public var roundedOutline = ResolvedOutlineStyle.rounded
    /// Connectors for a square-cornered outline.
    public var plainOutline = ResolvedOutlineStyle.plain

    /// Underline of an inactive tab.
    public var tabRule: Character = "▁"
    /// Underline of a tab that is selected or focused.
    public var activeTabRule: Character = "▂"
    /// Underline of a tab that is both selected and focused.
    public var focusedSelectedTabRule: Character = "▄"
    /// Frame around a literal tab.
    public var tabFrame = BorderSet.rounded
    /// Join between a literal tab and the strip's lower rule.
    public var tabJoin: Character = "┴"
    /// Left connection from a selected tab to its content.
    public var selectedTabLeft: Character = "┘"
    /// Right connection from a selected tab to its content.
    public var selectedTabRight: Character = "└"
    /// Collapsed overflow trigger when the selected tab is hidden.
    public var selectedMenuClosed = "▼"
    /// Expanded overflow trigger when the selected tab is hidden.
    public var selectedMenuOpen = "▲"
    /// Separator between unselected powerline tabs.
    public var powerlineSeparator = "╱"
    /// Separator before the selected powerline tab.
    public var powerlineLeading = "◢"
    /// Separator after the selected powerline tab.
    public var powerlineTrailing = "◤"

    /// Current command in a palette.
    public var paletteMarker = ">"
    /// Dismiss button of a presentation header.
    public var close = "×"
    /// Icon of an informational toast.
    public var info = "i"
    /// Icon of a success toast.
    public var success = "✓"
    /// Icon of a warning toast.
    public var warning = "!"
    /// Icon of a danger toast.
    public var danger = "✗"
    /// Continuation of a palette prompt or an editor activity message.
    public var ellipsis = "…"
    /// One visible cell for each grapheme of a secure value.
    public var secureMask: Character = "•"
    /// Visible newline in the editor's single-line preview.
    public var editorReturn: Character = "↵"
    /// Visible tab in the editor's single-line preview.
    public var editorTab: Character = "⇥"
    /// Insertion position in the editor's single-line preview.
    public var editorCaret = "▏"
    /// Separator between editor prompts and keyboard hints.
    public var editorSeparator = "·"
  }

  private var storage: Boxed<Symbols>

  private init(_ symbols: Symbols) {
    storage = Boxed(symbols)
  }

  /// Reads or replaces a typed entry without copying the table on every style read.
  public subscript<Value>(dynamicMember key: WritableKeyPath<Symbols, Value>) -> Value {
    get { storage.value[keyPath: key] }
    set { storage.value[keyPath: key] = newValue }
  }

  /// Returns the built-in table for a host. Legacy-capable hosts use the
  /// standard control set. Extra mosaic characters are available for artwork.
  public static func standard(for tier: GlyphTier) -> Self {
    switch tier {
    case .ascii: ascii
    case .basic: basic
    case .standard, .legacy: unicode
    }
  }

  private static let unicode = Self(Symbols())
  private static let basic = Self(portableSymbols())
  private static let ascii: Self = {
    var symbols = portableSymbols()
    symbols.focusRail = BorderSet.accentBar.forHost(.ascii).left
    symbols.listMarker = "|"
    symbols.progressFill = "#"
    symbols.metricTrack = "-"
    symbols.sliderFill = "="
    symbols.verticalScrollThumb = "|"
    symbols.horizontalScrollThumb = "-"
    symbols.focusedScrollThumb = "#"
    symbols.tabRule = "-"
    symbols.activeTabRule = "="
    symbols.focusedSelectedTabRule = "#"
    symbols.tabFrame = .ascii
    symbols.tabJoin = "+"
    symbols.selectedTabLeft = "+"
    symbols.selectedTabRight = "+"
    symbols.powerlineSeparator = "/"
    symbols.editorCaret = "|"
    symbols.focusedTableRule = .ascii
    symbols.focusedTableRule.top = "="
    symbols.focusedTableRule.bottom = "="
    symbols.insetTable = .insetGrouped.ascii
    symbols.borderedTable = .plain.ascii
    symbols.roundedOutline = .ascii
    symbols.plainOutline = symbols.roundedOutline
    symbols.plainOutline.snapshotLabel = ResolvedOutlineStyle.plain.snapshotLabel
    return Self(symbols)
  }()

  private static func portableSymbols() -> Symbols {
    var symbols = Symbols()
    symbols.keys = .portable
    symbols.radioOff = "( )"
    symbols.radioOn = "(*)"
    symbols.radioMixed = "(-)"
    symbols.switchOff = "[off]"
    symbols.switchOn = "[on ]"
    symbols.switchMixed = "[-  ]"
    symbols.checkboxOff = "[ ]"
    symbols.checkboxOn = "[x]"
    symbols.checkboxMixed = "[-]"
    symbols.disclosureOpen = "v"
    symbols.disclosureClosed = ">"
    symbols.menuOpen = "^"
    symbols.menuClosed = "v"
    symbols.overflowUp = "^"
    symbols.overflowDown = "v"
    symbols.stepperDecrement = "<"
    symbols.stepperIncrement = ">"
    symbols.stepperDecrementDisabled = "["
    symbols.stepperIncrementDisabled = "]"
    symbols.stepperMinus = "-"
    symbols.sliderThumb = "o"
    symbols.progressPending = "~"
    symbols.progressRings = ["o", "1", "2", "3", "*"]
    symbols.spinnerFrames = ["|", "/", "-", "\\"]
    symbols.selectedMenuClosed = "V"
    symbols.selectedMenuOpen = "A"
    symbols.powerlineLeading = "<"
    symbols.powerlineTrailing = ">"
    symbols.close = "x"
    symbols.success = "+"
    symbols.danger = "x"
    symbols.ellipsis = "..."
    symbols.secureMask = "*"
    symbols.editorReturn = "<"
    symbols.editorTab = ">"
    symbols.editorSeparator = "-"
    return symbols
  }
}

extension ChromeGlyphs {
  /// Symbols used by keyboard hints. Customize these through `chromeGlyphs.keys`.
  public struct KeySymbols: Equatable, Sendable {
    public var control = "⌃"
    public var option = "⌥"
    public var shift = "⇧"
    public var command = "⌘"
    public var enter = "⏎"
    public var escape = "⎋"
    public var backspace = "⌫"
    public var tab = "⇥"
    public var separator = "·"

    static let portable = Self(
      control: "^", option: "Alt+", shift: "Shift+", command: "Cmd+", enter: "Enter",
      escape: "Esc", backspace: "Backspace", tab: "Tab", separator: "|")
  }
}

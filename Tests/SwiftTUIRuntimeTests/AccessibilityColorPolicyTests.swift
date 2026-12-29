import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
struct AccessibilityColorPolicyTests {
  private static let spinners: [GlyphSpinnerStyle] = [
    .automatic, .circleOrbit, .brailleRingFilled, .brailleBlockFill, .barRise, .circleFill,
    .brailleSweep, .diamondPulse, .brailleDotOrbit, .brailleLoopFilled, .quadrantOrbit, .clockFace,
    .halfCircle, .triangleCompass, .brailleRamp, .brailleLinePulse, .diceRoll, .boxCornerOrbit,
    .brailleDotFade, .brailleLineSweep, .brailleRing, .arcOrbit, .brailleLoop, .shadeFade,
    .dotChase, .globe, .moonPhase, .segmentedBar, .arrowCompass, .glyphPulse, .blockCorners,
    .horizontalBarFill, .quadrantCorners, .verticalBarFill, .heavyArrowCompass, .lineCompass,
    .asteriskCycle, .oghamPulse, .line, .ellipsis,
  ]

  private func renderCue(
    _ view: some View, differentiate: Bool = true, focused: Bool = false,
    pressed: Bool = false, showsFocus: Bool = true
  ) -> RasterSurface {
    let id = testIdentity("control")
    var environment = EnvironmentValues()
    environment.accessibilityDifferentiateWithoutColor = differentiate
    environment.focusedIdentity = focused ? id : nil
    environment.pressedIdentity = pressed ? id : nil
    environment.isFocusEffectEnabled = showsFocus
    return DefaultRenderer().render(
      view.id(id),
      context: .init(identity: testIdentity("root"), environmentValues: environment),
      proposal: .init(width: 48, height: 12)
    ).rasterSurface
  }

  private func firstStyle(_ surface: RasterSurface, of character: Character = "Z") throws
    -> ResolvedTextStyle
  {
    let cell = try #require(
      surface.cells.joined().first { $0.character == character }, "\(surface.lines)")
    return try #require(cell.style)
  }

  @Test("Differentiate Without Color marks selection without moving other segments")
  func segmentedSelection() throws {
    func render(_ value: Int, differentiate: Bool) -> String {
      renderCue(
        Picker("Mode", selection: .constant(value)) {
          Text("Dark").tag(1)
          Text("Light").tag(2)
        }.pickerStyle(.segmented), differentiate: differentiate
      ).lines.joined()
    }
    let first = render(1, differentiate: true)
    let second = render(2, differentiate: true)
    #expect(first.contains("[Dark]") && !first.contains("[Light]"))
    #expect(second.contains("[Light]") && !second.contains("[Dark]"))
    #expect(first.prefix { $0 != "L" }.count == second.prefix { $0 != "L" }.count)
    #expect(!render(1, differentiate: false).contains("[Dark]"))
  }

  @Test("Filled button focus and press have independent non-colour cues")
  func filledButtons() throws {
    for style in [AnyButtonStyle.automatic, .borderedProminent] {
      let view = Button("Zoom") {}.buttonStyle(style)
      let focused = try firstStyle(renderCue(view, focused: true))
      #expect(focused.underlineStyle?.pattern == .solid)
      let held = try firstStyle(renderCue(view, focused: true, pressed: true))
      #expect(held.underlineStyle?.pattern == .double)
      let disabled = try firstStyle(renderCue(view.disabled(true)))
      #expect(disabled.strikethroughStyle != nil)
      for surface in [
        renderCue(view), renderCue(view, differentiate: false, focused: true),
        renderCue(view, focused: true, showsFocus: false),
      ] {
        let normal = try firstStyle(surface)
        #expect(normal.underlineStyle == nil)
      }
    }
  }

  @Test("Toast tone words render through the portal at the declaration's preference")
  func toastTone() {
    for (style, word) in [
      (AnyToastStyle.info, "Info:"), (.success, "Success:"), (.warning, "Warning:"),
      (.danger, "Danger:"),
    ] {
      let view = Text("base").toast(
        "Notice", isPresented: .constant(true), style: style, duration: nil)
      let surface = renderCue(
        view.environment(\.accessibilityDifferentiateWithoutColor, true),
        differentiate: false)
      #expect(surface.lines.joined().contains("\(word) Notice"), "\(surface.lines)")
      #expect(!renderCue(view, differentiate: false).lines.joined().contains(word))
    }
  }

  @Test("Compact controls and links distinguish keyboard focus from a held press")
  func compactControls() throws {
    func check(_ view: some View) throws {
      let focused = try firstStyle(renderCue(view, focused: true))
      let pressed = try firstStyle(renderCue(view, pressed: true))
      #expect(focused.underlineStyle?.pattern == .solid)
      #expect(pressed.underlineStyle?.pattern == .double)
    }
    let stepper = Stepper("Zoom", value: .constant(0), in: 0...2).stepperStyle(.compact)
    try check(stepper)
    #expect(renderCue(stepper).lines.joined().contains("x"))
    try check(
      DisclosureGroup("Zoom", isExpanded: .constant(false)) { Text("Sizes") }
        .disclosureGroupStyle(.compact))
    for style in [AnyMenuStyle.button, .borderlessButton] {
      try check(Menu("Zoom") { Button("Fit") {} }.menuStyle(style))
    }
    for style in [AnyLinkStyle.automatic, .underlined, .plain] {
      let view = Link("Zoom", destination: "https://example.com").linkStyle(style)
      let focused = try firstStyle(renderCue(view, focused: true))
      let pressed = try firstStyle(renderCue(view, pressed: true))
      #expect(focused.emphasis.contains(.bold))
      #expect(pressed.emphasis.contains(.italic))
    }
    for on in [false, true] {
      let view = Toggle("Zoom", isOn: .constant(on)).toggleStyle(.button)
      #expect(renderCue(view).lines.joined().contains(on ? "[x]" : "[ ]"))
    }
  }

  @Test("A prompt looks different from the same text entered by the user")
  func fieldPrompt() throws {
    for style in [AnyTextFieldStyle.automatic, .plain, .roundedBorder] {
      let prompt = try firstStyle(
        renderCue(
          TextField("Zoom", text: .constant("")).textFieldStyle(style)))
      let secure = try firstStyle(
        renderCue(
          SecureField("Zoom", text: .constant("")).textFieldStyle(style)))
      let value = try firstStyle(
        renderCue(
          TextField("Zoom", text: .constant("Zoom")).textFieldStyle(style)))
      #expect(prompt.emphasis.contains(.italic))
      #expect(secure.emphasis.contains(.italic))
      #expect(!value.emphasis.contains(.italic))
    }
  }

  @Test("Table focus has no invented selection and multi-selection shows both states")
  func tableCues() {
    let empty = Table(selection: .constant(nil as Int?), columns: [TableColumn("Mode", width: 8)]) {
      TableRow { Text("Zoom") }.tag(1)
    }
    let focused = renderCue(empty, focused: true).lines.joined()
    #expect(focused.contains("━") && focused.contains(" Zoom"), "\(focused)")
    let suppressed = renderCue(empty, focused: true, showsFocus: false).lines.joined()
    #expect(!suppressed.contains("━"))
    let multiple = Table(
      selection: .constant(Set([1, 2])), columns: [TableColumn("Mode", width: 8)]
    ) {
      TableRow { Text("Zoom") }.tag(1)
      TableRow { Text("View") }.tag(2)
    }
    let rows = renderCue(multiple, focused: true).lines.joined()
    #expect(rows.contains("+Zoom") && rows.contains("*View"), "\(rows)")
    let unselected = Table(
      selection: .constant(Set<Int>()), columns: [TableColumn("Mode", width: 8)]
    ) {
      TableRow { Text("Zoom") }.tag(1)
      TableRow { Text("View") }.tag(2)
    }
    let cursor = renderCue(unselected, focused: true).lines.joined()
    #expect(cursor.contains(">Zoom") && cursor.contains(" View"), "\(cursor)")
  }

  @Test("Tab focus, the active row and the scroll thumb remain visible without colour")
  func collectionCues() throws {
    for style in [AnyTabViewStyle.automatic, .underline, .powerline, .literalTabs] {
      let tabs = TabView(selection: Binding.constant(1)) {
        Tab("Zoom", value: 1) { Text("Content") }
        Tab("View", value: 2) { Text("Other") }
      }.tabViewStyle(style)
      let active = try firstStyle(renderCue(tabs, focused: true))
      #expect(active.underlineStyle != nil, "\(style)")
      let inactive = try firstStyle(renderCue(tabs))
      #expect(inactive.underlineStyle == nil)
      let suppressed = try firstStyle(renderCue(tabs, focused: true, showsFocus: false))
      #expect(suppressed.underlineStyle == nil)
    }
    let list = List(selection: .constant(1)) {
      Text("Zoom").tag(1)
      Text("View").tag(2)
    }
    let listText = renderCue(list, focused: true).lines.joined()
    #expect(listText.contains("▌>Zoom"), "\(listText)")
    let table = Table(selection: .constant(1 as Int?), columns: [TableColumn("Mode", width: 8)]) {
      TableRow { Text("Zoom") }.tag(1)
      TableRow { Text("View") }.tag(2)
    }
    let rows = renderCue(table, focused: true).lines.joined()
    #expect(rows.contains("+Zoom") && !rows.contains("+View"), "\(rows)")
    for style in [AnyScrollViewStyle.automatic, .minimal] {
      let view = ScrollView { Text(String(repeating: "Row\n", count: 24)) }
        .scrollViewStyle(style)
      let scroll = renderCue(view, focused: true)
      #expect(scroll.lines.joined().contains("█"), "\(scroll.lines)")
      let hidden = renderCue(view, focused: true, showsFocus: false)
      #expect(hidden.lines.joined().contains("▐"), "\(hidden.lines)")
    }
  }

  @Test(
    "selected profiles qualify composited explicit text pairs after wire quantization",
    arguments: AccessibilityPalette.allCases, [false, true])
  func explicitPairs(palette: AccessibilityPalette, enhanced: Bool) throws {
    if palette == .standard && !enhanced { return }
    let colors: [Color] = [
      .black, .white, .red, .green, .blue, .yellow,
      Color(white: 0.45), Color(white: 0.735),
    ]
    for background in colors {
      for foreground in colors {
        var environment = EnvironmentValues()
        environment.accessibilityPreferences = .init(
          contrast: enhanced ? .increased : .standard, accessibilityPalette: palette)
        let raster = DefaultRenderer().render(
          Text("X").underline(color: foreground.opacity(0.5)).strikethrough(color: foreground)
            .foregroundStyle(foreground.opacity(0.5)).cellBackground(background)
            .opacity(0.6),
          context: .init(identity: testIdentity("ExplicitPair"), environmentValues: environment),
          proposal: .init(width: 1, height: 1)
        ).rasterSurface
        let style = try #require(raster.cells[0][0].style)
        let fg = try Color(hex: #require(style.foregroundColor).hexString())
        let bg = try Color(hex: #require(style.backgroundColor).hexString())
        #expect(
          fg.contrastRatio(to: bg) >= (enhanced ? 7 : 4.5),
          "\(palette) foreground \(fg.hexString()) background \(bg.hexString())")
        func sgr(_ color: Color) -> Color {
          Color(
            red: Double(Int(color.red * 255)) / 255,
            green: Double(Int(color.green * 255)) / 255,
            blue: Double(Int(color.blue * 255)) / 255)
        }
        let terminalFG = sgr(try #require(style.foregroundColor))
        let terminalBG = sgr(try #require(style.backgroundColor))
        #expect(terminalFG.contrastRatio(to: terminalBG) >= (enhanced ? 7 : 4.5))
        #expect(try #require(style.underlineStyle?.color).contrastRatio(to: bg) >= 3)
        #expect(try #require(style.strikethroughStyle?.color).contrastRatio(to: bg) >= 3)
        if palette == .monochrome {
          #expect(abs(fg.red - fg.green) < 0.005 && abs(fg.green - fg.blue) < 0.005)
          #expect(abs(bg.red - bg.green) < 0.005 && abs(bg.green - bg.blue) < 0.005)
        }
      }
    }
  }

  private struct DirectText: CanvasDrawing, Equatable {
    let background: Color
    func draw(into context: inout CanvasContext) {
      context.setCell(
        at: .zero, character: "X", foreground: .red.opacity(0.5), background: background)
    }
  }

  @Test(
    "direct Canvas text reaches enhanced contrast on middle-luminance backgrounds",
    arguments: AccessibilityPalette.allCases)
  func directCanvasText(palette: AccessibilityPalette) throws {
    var environment = EnvironmentValues()
    environment.accessibilityPreferences = .init(
      contrast: .increased, accessibilityPalette: palette)
    for background in [Color(white: 0.45), Color(white: 0.735), .red, .blue] {
      let raster = DefaultRenderer().render(
        Canvas(DirectText(background: background)).frame(width: 1, height: 1),
        context: .init(identity: testIdentity("DirectText"), environmentValues: environment),
        proposal: .init(width: 1, height: 1)
      ).rasterSurface
      let cell = raster.cells[0][0]
      #expect(cell.character == "X")
      let foreground = try Color(hex: #require(cell.style?.foregroundColor).hexString())
      let background = try Color(hex: #require(cell.style?.backgroundColor).hexString())
      #expect(foreground.contrastRatio(to: background) >= 7)
    }
  }

  @Test("monochrome maps sampled graphics and preserves redundant tile glyphs")
  func graphics() throws {
    let gradient = LinearGradient(colors: [.red, .blue], startPoint: .leading, endPoint: .trailing)
    var environment = EnvironmentValues()
    environment.accessibilityPreferences.accessibilityPalette = .monochrome
    func verify<V: View>(_ view: V, tile: Bool = false) throws {
      let surface = DefaultRenderer().render(
        view,
        context: .init(identity: testIdentity("graphic"), environmentValues: environment),
        proposal: .init(width: 12, height: 4)
      ).rasterSurface
      var count = 0
      for cell in surface.cells.flatMap({ $0 }) {
        if tile { #expect(cell.character == "·") }
        for color in [cell.style?.foregroundColor, cell.style?.backgroundColor].compactMap({ $0 }) {
          count += 1
          #expect(abs(color.red - color.green) < 0.00001)
          #expect(abs(color.green - color.blue) < 0.00001)
        }
      }
      #expect(count > 0)
    }
    try verify(Rectangle().fill(gradient).frame(width: 12, height: 4))
    try verify(Circle().fill(Color.red).frame(width: 12, height: 4))
    try verify(
      Rectangle().fill(TileStyle(.dots, foreground: gradient, background: Color.green))
        .frame(width: 12, height: 4), tile: true)
  }

  @Test(
    "increased-contrast semantic chrome works on light and dark hosts",
    arguments: [false, true], [false, true])
  func controls(light: Bool, focused: Bool) {
    verifyControls(light: light, focused: focused, enhanced: true)
  }

  @Test(
    "standard semantic chrome retains minimum contrast", arguments: [false, true], [false, true])
  func standardControls(light: Bool, focused: Bool) {
    verifyControls(light: light, focused: focused, enhanced: false)
  }

  private func verifyControls(light: Bool, focused: Bool, enhanced: Bool) {
    let appearance: TerminalAppearance =
      light
      ? .init(foregroundColor: .black, backgroundColor: .white, tintColor: .blue) : .fallback
    var environment = EnvironmentValues()
    environment.terminalAppearance = appearance
    environment.accessibilityPreferences.contrast = enhanced ? .increased : .standard
    for palette in AccessibilityPalette.allCases {
      environment.accessibilityPreferences.accessibilityPalette = palette
      forEachControl(environment, focused: focused) { surface, name in
        let cells = surface.cells.flatMap { $0 }.filter { !$0.character.isWhitespace }
        #expect(!cells.isEmpty)
        for cell in cells {
          let fg = cell.style?.foregroundColor ?? appearance.foregroundColor
          let bg = cell.style?.backgroundColor ?? appearance.backgroundColor
          let threshold =
            cell.character.isLetter || cell.character.isNumber ? (enhanced ? 7.0 : 4.5) : 3.0
          #expect(
            fg.contrastRatio(to: bg) >= threshold,
            "\(name) palette \(environment.accessibilityPreferences.accessibilityPalette?.rawValue ?? "nil") glyph \(cell.character) pair \(fg.hexString()) / \(bg.hexString())"
          )
        }
      }
    }
  }

  @Test("every built-in control style has printable ASCII chrome", arguments: [false, true])
  func asciiControlStyles(focused: Bool) {
    let renderer = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    forEachControl(.init(), focused: focused) { surface, name in
      let output = renderer.render(surface)
      #expect(!output.isEmpty && !output.contains("?"), "\(name) rendered \(output)")
      let allASCII = output.allSatisfy(\.isASCII)
      #expect(allASCII, "\(name) rendered \(output)")
    }
  }

  @Test(
    "Built-in chrome respects the host tier before terminal substitution",
    arguments: [GlyphTier.ascii, .basic], [false, true])
  func portableStyles(tier: GlyphTier, focused: Bool) {
    var environment = EnvironmentValues()
    environment.glyphTier = tier
    let renderer = TerminalSurfaceRenderer(
      capabilityProfile: tier == .ascii ? .previewASCII : .previewUnicode)
    forEachControl(environment, focused: focused) { surface, name in
      let output = renderer.render(surface)
      #expect(!output.isEmpty && !output.contains("?"), "\(name) rendered \(output)")
      let supported = output.unicodeScalars.allSatisfy {
        $0.isASCII || (tier == .basic && (0x2500...0x259F).contains($0.value))
      }
      #expect(supported, "\(name) rendered \(output)")
      // Geometric borders and dividers are strokes. Terminal output still
      // converts them to ASCII. Text marks must already fit the basic set.
      let invalid = surface.lines.joined().unicodeScalars.filter {
        !$0.isASCII && !(0x2500...0x259F).contains($0.value)
      }
      #expect(invalid.isEmpty, "\(name) used \(invalid) before substitution")
    }
  }

  @Test("One glyph override reaches control bodies, collection layout and portal chrome")
  func customChrome() {
    var glyphs = ChromeGlyphs.standard(for: .standard)
    glyphs.checkboxOn = "[yes]"
    glyphs.insetTable.outline.top = "~"
    glyphs.activeTabRule = "="
    glyphs.success = "OK"
    glyphs.secureMask = ":"
    let original = ChromeGlyphs.standard(for: .standard)
    #expect(original.checkboxOn == "☒")
    #expect(original.insetTable.outline.top == "─")
    let form = VStack(alignment: .leading, spacing: 0) {
      Toggle("Save", isOn: .constant(true)).toggleStyle(.checkbox)
      Table(0..<1, id: \.self, columns: [.init("Value", width: 6)]) { _ in Text("Row") }
      SecureField("Code", text: .constant("secret")).textFieldStyle(.plain)
    }
    let text = renderCue(form.environment(\.chromeGlyphs, glyphs), differentiate: false)
      .lines.joined(separator: "\n")
    #expect(text.contains("[yes] Save"), "\(text)")
    #expect(text.contains("~~~"), "\(text)")
    #expect(text.contains("::::::") && !text.contains("secret"), "\(text)")
    let tabs = TabView(selection: Binding.constant(1)) {
      Tab("First", value: 1) { Text("Content") }
      Tab("Second", value: 2) { Text("Other") }
    }.environment(\.chromeGlyphs, glyphs)
    #expect(renderCue(tabs, differentiate: false).lines.joined().contains("====="))
    let toast = Text("Base").toast(
      "Notice", isPresented: .constant(true), style: .success, duration: nil
    ).environment(\.chromeGlyphs, glyphs)
    #expect(renderCue(toast, differentiate: false).lines.joined().contains("OK Notice"))
  }

  @Test("The secure mask cache follows the glyph even at the same document revision")
  func secureMaskChange() {
    let cache = TextInputLayoutCache()
    for mark: Character in ["*", ":", "•"] {
      let display = TextInputDisplay(
        value: .init(text: "123"), traits: .secureField, prompt: nil, isFocused: false,
        cursorFollowsFocus: false, width: nil, cache: cache, revision: 1, secureMask: mark)
      #expect(display.displayText == String(repeating: mark, count: 3))
    }
  }

  // Keep the contrast and ASCII checks on the same inventory of built-in styles.
  private func forEachControl(
    _ input: EnvironmentValues, focused: Bool,
    check: (RasterSurface, String) -> Void
  ) {
    var environment = input
    let id = testIdentity("control")
    if focused { environment.focusedIdentity = id }
    func verify<V: View>(_ view: V) {
      let surface = DefaultRenderer().render(
        view.id(id),
        context: .init(identity: testIdentity("root"), environmentValues: environment),
        proposal: .init(width: 32, height: 8)
      ).rasterSurface
      check(surface, String(reflecting: V.self))
    }
    for style in [AnyButtonStyle.automatic, .plain, .bordered, .borderedProminent, .link] {
      verify(Button("Action") {}.buttonStyle(style))
    }
    for style in [AnyTextFieldStyle.automatic, .plain, .roundedBorder] {
      verify(TextField("Name", text: .constant("Value")).textFieldStyle(style))
      verify(SecureField("Password", text: .constant("dummy")).textFieldStyle(style))
    }
    for style in [AnyToggleStyle.automatic, .checkbox, .button] {
      for on in [false, true] {
        verify(Toggle("Enabled", isOn: .constant(on)).toggleStyle(style))
      }
    }
    for style in [AnySliderStyle.automatic, .linear] {
      verify(Slider("Gain", value: .constant(0.5), in: 0...1).sliderStyle(style))
    }
    for style in [AnyStepperStyle.automatic, .compact] {
      verify(Stepper("Count", value: .constant(1), in: 0...5).stepperStyle(style))
    }
    for style in [AnyPickerStyle.automatic, .inline, .segmented, .radioGroup, .menu] {
      verify(
        Picker("Choice", selection: .constant(1)) {
          Text("First").tag(1)
          Text("Second").tag(2)
        }.pickerStyle(style))
    }
    for style in [AnyProgressViewStyle.automatic, .linear, .circular] {
      verify(ProgressView("Progress", value: 0.5).progressViewStyle(style))
    }
    for style in [AnyTextEditorStyle.automatic, .plain, .roundedBorder] {
      verify(TextEditor(text: .constant("Notes")).textEditorStyle(style))
    }
    for style in [AnyLinkStyle.automatic, .plain, .underlined] {
      verify(Link("Guide", destination: "https://example.com").linkStyle(style))
    }
    for style in [AnyDisclosureGroupStyle.automatic, .compact] {
      for expanded in [false, true] {
        verify(
          DisclosureGroup("Details", isExpanded: .constant(expanded)) { Text("Content") }
            .disclosureGroupStyle(style))
      }
    }
    for style in [AnyMenuStyle.automatic, .button, .borderlessButton, .inline] {
      verify(Menu("Options") { Button("Action") {} }.menuStyle(style))
    }
    for style in [AnyGroupBoxStyle.automatic, .bordered, .plain] {
      verify(GroupBox("Group") { Text("Content") }.groupBoxStyle(style))
    }
    for style in [AnyControlGroupStyle.automatic, .horizontal, .vertical, .compactMenu] {
      verify(
        ControlGroup {
          Button("First") {}
          Button("Second") {}
        }.controlGroupStyle(style))
    }
    for style in [AnyLabelStyle.automatic, .titleAndIcon, .titleOnly, .iconOnly] {
      verify(Label("Label") { Text("*") }.labelStyle(style))
    }
    for style in [AnyLabeledContentStyle.automatic, .stacked] {
      verify(LabeledContent("Name", value: "Ada").labeledContentStyle(style))
    }
    for style in [AnyListStyle.automatic, .plain, .insetGrouped] {
      verify(
        List {
          Text("First")
          Text("Second")
        }.listStyle(style))
    }
    for style in [AnyTableStyle.automatic, .inset, .bordered] {
      verify(
        Table(0..<2, id: \.self, columns: [.init("Value", width: 8)]) { row in
          Text("Row \(row)")
        }.tableStyle(style))
    }
    for style in [AnyTabViewStyle.automatic, .underline, .literalTabs, .powerline] {
      verify(
        TabView(selection: Binding.constant(1)) {
          Tab("First", value: 1) { Text("Content") }
          Tab("Second", value: 2) { Text("Other") }
        }.tabViewStyle(style))
    }
    if input.glyphTier < .standard {
      struct Node: Identifiable {
        let id: String
        let children: [Node]
      }
      for style in [AnyOutlineStyle.automatic, .rounded, .plain] {
        let nodes = [Node(id: "Root", children: [.init(id: "Leaf", children: [])])]
        verify(OutlineGroup(nodes, children: \.children) { Text($0.id) }.outlineStyle(style))
      }
      for style in [AnyScrollViewStyle.automatic, .minimal] {
        verify(ScrollView { Text("Items").frame(height: 20) }.scrollViewStyle(style))
      }
      for style in [AnyToastStyle.info, .success, .warning, .danger] {
        verify(
          Text("Base").toast("Notice", isPresented: .constant(true), style: style, duration: nil))
      }
    }
    for style in Self.spinners {
      verify(Spinner().spinnerStyle(style))
    }
  }
}

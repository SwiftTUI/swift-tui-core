@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@_spi(StyleFixtures) @testable import SwiftTUIViews

/// Renders the state a text-field style can read: `[disabled]` while the
/// field is not enabled, `[keyboard]` while it owns focus, and `[focused]`
/// only while the focus effect applies as well.
private struct StateMarkerTextFieldStyle: TextFieldStyle {
  func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    HStack(alignment: .center, spacing: 1) {
      configuration.fieldContent
      if !configuration.isEnabled { Text("[disabled]") }
      if configuration.isFocused { Text("[keyboard]") }
      if configuration.isFocused && configuration.showsFocusEffect { Text("[focused]") }
    }
  }
}

/// `TextFieldStyleConfiguration` exposes `isEnabled`, `isFocused`, and
/// `showsFocusEffect` like every sibling configuration. A style draws its
/// focus treatment while the last two are both true (org review of the 0.12.1
/// style system).
@MainActor
struct TextFieldStyleStateTests {
  private let fieldIdentity = testIdentity("StateField")

  private func render<V: View>(_ view: V, focused: Bool) -> String {
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = focused ? fieldIdentity : nil
    return DefaultRenderer().render(
      view.textFieldStyle(StateMarkerTextFieldStyle()),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        applyEnvironmentValues: true
      ),
      proposal: .init(width: 40, height: 1)
    ).rasterSurface.lines.joined(separator: "\n")
  }

  @Test("underlined text fields decorate the entire editor without changing the caret")
  func underlinedField() throws {
    func render(
      _ style: AnyTextFieldStyle, value: String, focus: Bool = false,
      tier: GlyphTier = .standard, disabled: Bool = false
    ) -> RasterSurface {
      var environment = EnvironmentValues()
      environment.focusedIdentity = focus ? fieldIdentity : nil
      environment.glyphTier = tier
      return DefaultRenderer().render(
        TextField("Find", text: .constant(value)).id(fieldIdentity)
          .textFieldStyle(style).disabled(disabled),
        context: .init(
          identity: testIdentity("FieldStyle"), environmentValues: environment,
          applyEnvironmentValues: true), proposal: .init(width: 12, height: 2)
      ).rasterSurface
    }
    for focus in [false, true] {
      let field = render(.underlined, value: "Ada", focus: focus)
      let row = try #require(field.cells.first)
      #expect(row.count == 12)
      #expect(row.allSatisfy { $0.style?.underlineStyle != nil })
      #expect((row.last?.style?.underlineStyle?.pattern == .double) == focus)
      #expect(field.lines.first?.contains("Ada") == true)
      if focus { #expect(field.lines.first?.contains("_") == true) }
    }
    #expect(render(.underlined, value: "", disabled: true).lines.first?.contains("Find") == true)
    let rule = AnyTextFieldStyle(UnderlinedTextFieldStyle(drawsRule: true))
    #expect(render(rule, value: "A").lines.last == "▁▁▁▁▁▁▁▁▁▁▁▁")
    #expect(render(rule, value: "A", tier: .ascii).lines.last == "____________")
  }

  @Test("a disabled text field reports isEnabled false to its style")
  func textFieldStyleReportsDisabled() {
    let surface = render(
      TextField("Name", text: .constant("ada")).id(fieldIdentity).disabled(true),
      focused: false)
    #expect(surface.contains("[disabled]"))
    #expect(!surface.contains("[keyboard]"))
    #expect(!surface.contains("[focused]"))
  }

  @Test("a focused text field reports both focus flags to its style")
  func textFieldStyleReportsBothFocusFlags() {
    let surface = render(
      TextField("Name", text: .constant("ada")).id(fieldIdentity),
      focused: true)
    #expect(surface.contains("[keyboard]"))
    #expect(surface.contains("[focused]"))
    #expect(!surface.contains("[disabled]"))
  }

  @Test("focusEffectDisabled keeps isFocused and clears showsFocusEffect")
  func textFieldStyleReportsFocusWithoutEffect() {
    let surface = render(
      TextField("Name", text: .constant("ada")).id(fieldIdentity).focusEffectDisabled(),
      focused: true)
    #expect(surface.contains("[keyboard]"))
    #expect(!surface.contains("[focused]"))
  }

  @Test("a text-field fixture keeps each flag that it is given")
  func textFieldFixtureKeepsItsFlags() {
    func fixture(
      isEnabled: Bool, isFocused: Bool, showsFocusEffect: Bool
    ) -> TextFieldStyleConfiguration {
      TextFieldStyleConfiguration(
        displayText: "ada",
        isShowingPrompt: false,
        label: .init { Text("Name") },
        showsLabel: false,
        chrome: ControlChrome(
          foregroundStyle: AnyShapeStyle(.foreground),
          contentBackgroundStyle: AnyShapeStyle(.background),
          borderForegroundStyle: AnyShapeStyle(.separator)
        ),
        placeholderStyle: AnyShapeStyle(.placeholder),
        isEnabled: isEnabled,
        isFocused: isFocused,
        showsFocusEffect: showsFocusEffect,
        styleEnvironment: StyleEnvironmentSnapshot()
      )
    }
    for isEnabled in [true, false] {
      for isFocused in [true, false] {
        for showsFocusEffect in [true, false] {
          let configuration = fixture(
            isEnabled: isEnabled, isFocused: isFocused, showsFocusEffect: showsFocusEffect)
          #expect(configuration.isEnabled == isEnabled)
          #expect(configuration.isFocused == isFocused)
          #expect(configuration.showsFocusEffect == showsFocusEffect)
        }
      }
    }
  }
}

@MainActor
private final class FieldFocusLog {
  var changes: [Int?] = []
}

private struct TransientField: View {
  @Environment(\.isFocused) private var hasFocus

  var body: some View {
    TextField("Temporary", text: .constant("V")).disabled(hasFocus)
  }
}

private struct AnimatedFocusMarker: TextFieldStyle, Equatable {
  func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    HStack(spacing: 0) {
      RoundedBorderTextFieldStyle().makeBody(configuration: configuration)
      Text("K").foregroundStyle(configuration.isFocused ? Color.white : Color.black)
        .animation(.linear(duration: .milliseconds(200)), value: configuration.isFocused)
    }
  }
}

@MainActor
private struct FocusPaintFields: @MainActor View {
  let log: FieldFocusLog
  let animated: Bool
  let framed: Bool
  let transient: Bool
  @FocusState private var focus: Int?

  private var timing: Animation { .linear(duration: .milliseconds(200)) }

  @ViewBuilder
  private func field(_ text: String, index: Int) -> some View {
    let field = TextField(text, text: .constant(text))
      .focused($focus, equals: index)
      .onSubmit { withAnimation(timing) { focus = 2 } }
      .textFieldStyle(
        index == 1 && animated
          ? AnyTextFieldStyle(AnimatedFocusMarker())
          : (framed ? .roundedBorder : .automatic))
    if framed { field.frame(width: 20) } else { field }
  }

  var body: some View {
    let content = VStack(spacing: 0) {
      field("ABC", index: 1)
      if transient {
        TransientField().focused($focus, equals: 3)
      }
      field("DEF", index: 2)
      Text("X").foregroundStyle(focus == 1 ? Color.white : .black)
    }
    .onChange(of: focus) { _, next in log.changes.append(next) }
    if animated { content.animation(timing, value: focus) } else { content }
  }
}

extension TextFieldStyleStateTests {
  @Test(
    "Focus changes the border stroke immediately while authored foreground animates",
    arguments: [false, true], [false, true])
  func focusPaint(framed: Bool, animated: Bool) throws {
    let log = FieldFocusLog()
    let h = try RunLoopTestHarness(size: .init(width: 30, height: 10)) {
      FocusPaintFields(log: log, animated: animated, framed: framed, transient: false)
    }
    defer { h.shutdown() }
    func foreground(_ character: Character) throws -> Color {
      try #require(
        h.frame.cells.joined().first { $0.character == character }?.style?.foregroundColor)
    }
    try h.advance(by: .milliseconds(264))
    let first = try foreground("B")
    let second = try foreground("E")
    log.changes = []
    for key in [KeyPress(.tab), KeyPress(.tab, modifiers: .shift), KeyPress(.return)] {
      let start = try foreground("X").red
      let end = 1 - start
      let animates = animated || key.key == .return
      try h.press(key)
      let focusedText = end == 1 ? "┃ABC" : "┃DEF"
      #expect(h.lines.contains { $0.contains(focusedText) })
      #expect(try foreground("X").red == (animates ? start : end))
      try h.advance(by: .milliseconds(99))
      let mid = try foreground("X").red
      if animates {
        #expect(mid > 0 && mid < 1)
      } else {
        #expect(mid == end)
      }
      if animated {
        let styleSample = try foreground("K").red
        #expect(styleSample > 0 && styleSample < 1)
      }
      #expect(try foreground("B") == first)
      #expect(try foreground("E") == second)
      try h.advance(by: .milliseconds(165))
      #expect(try foreground("X").red == end)
      #expect(h.nextWake == nil)
    }
    #expect(log.changes == [2, 1, 2])
  }

  @Test("A traversal skips a field disabled by focus without publishing a provisional value")
  func skippedField() throws {
    let log = FieldFocusLog()
    let h = try RunLoopTestHarness(size: .init(width: 30, height: 12)) {
      FocusPaintFields(log: log, animated: true, framed: false, transient: true)
    }
    defer { h.shutdown() }
    try h.advance(by: .milliseconds(264))
    log.changes = []
    try h.press(.init(.tab))
    try h.advance(by: .milliseconds(264))
    #expect(log.changes == [2])
    try h.press(.init(.tab, modifiers: .shift))
    try h.advance(by: .milliseconds(264))
    #expect(log.changes == [2, 1])
  }
}

import SwiftTUITestSupport
@_spi(StyleFixtures) import SwiftTUIViews
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime

@MainActor
@Suite("Picker style parity")
struct PickerStyleParityTests {
  @Test(
    "the one-row picker keeps its label and stable segment routes",
    arguments: [GlyphTier.standard, .ascii], [false, true])
  func compactSegments(tier: GlyphTier, differentiate: Bool) throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("CompactSegments"), size: .init(width: 32, height: 1)
    ) {
      Picker("Mode", selection: probe.binding) {
        Text("Day").tag(0)
        Text("Night").tag(1)
      }
      .pickerStyle(.compactSegmented)
      .environment(\.glyphTier, tier)
      .environment(\.accessibilityPreferences.differentiateWithoutColor, differentiate)
    }
    defer { harness.shutdown() }
    let brackets = tier == .ascii || differentiate
    #expect(harness.frame.contains(brackets ? "[Day]" : "▐Day▌"))
    #expect(harness.frame.contains("Mode"))
    let target = try #require(harness.point(forText: "Night"))
    _ = try harness.clickText("Night")
    #expect(probe.selection == 1)
    let frame = try harness.renderAfterExternalMutation()
    #expect(frame.contains(brackets ? "[Night]" : "▐Night▌"))
    #expect(harness.point(forText: "Night") == target)
    #expect(CompactSegmentedPickerStyle().selectionDelta(for: .arrowLeft) == -1)
  }

  @Test("Switch state and direction are visible without color", arguments: GlyphTier.allCases)
  func switchMarks(_ tier: GlyphTier) {
    for direction in [LayoutDirection.leftToRight, .rightToLeft] {
      let mirror = direction == .rightToLeft
      let on = tier < .standard ? "[on ]" : mirror ? "●━━" : "━━●"
      let off = tier < .standard ? "[off]" : mirror ? "━━○" : "○━━"
      let surface = DefaultRenderer().render(
        VStack(alignment: .leading, spacing: 0) {
          Toggle("Sound", isOn: .constant(true))
          Toggle("Haptics", isOn: .constant(false))
        }
        .toggleStyle(.switch)
        .environment(\.layoutDirection, direction)
        .environment(\.glyphTier, tier),
        context: .init(identity: testIdentity("SwitchMarks"), applyEnvironmentValues: true),
        proposal: .init(width: 24, height: 2)
      ).rasterSurface
      let text = surface.lines.joined(separator: "\n")
      #expect(text.contains(on + " Sound"), "\(text)")
      #expect(text.contains(off + " Haptics"), "\(text)")
    }
  }

  @Test("Radio marks match Toggle and occupy their measured width", arguments: GlyphTier.allCases)
  func radioMarks(_ tier: GlyphTier) {
    var environment = EnvironmentValues()
    environment.glyphTier = tier
    let marks = tier >= .standard ? ("◉", "○", "☒", "☐") : ("(*)", "( )", "[x]", "[ ]")
    let surface = DefaultRenderer().render(
      VStack(alignment: .leading, spacing: 0) {
        Picker("Mode", selection: .constant(1)) {
          Text("Dark").tag(1)
          Text("Light").tag(2)
        }.pickerStyle(.radioGroup)
        Toggle("Wi-Fi", isOn: .constant(true))
        Toggle("Bluetooth", isOn: .constant(false))
        Toggle("Sound", isOn: .constant(true)).toggleStyle(.checkbox)
        Toggle("Haptics", isOn: .constant(false)).toggleStyle(.checkbox)
      },
      context: .init(identity: testIdentity("RadioMarks"), environmentValues: environment),
      proposal: .init(width: 24, height: 10)
    ).rasterSurface
    let text = surface.lines.joined(separator: "\n")
    #expect(text.contains(marks.0 + " Dark"), "\(text)")
    #expect(text.contains(marks.1 + " Light"), "\(text)")
    #expect(text.contains(marks.0 + " Wi-Fi"), "\(text)")
    #expect(text.contains(marks.1 + " Bluetooth"), "\(text)")
    #expect(text.contains(marks.2 + " Sound"), "\(text)")
    #expect(text.contains(marks.3 + " Haptics"), "\(text)")
  }

  @Test("A custom radio mark participates in its option's pointer route")
  func customRadioRoutes() throws {
    var glyphs = ChromeGlyphs.standard(for: .standard)
    glyphs.radioOn = "<+>"
    glyphs.radioOff = "<->"
    glyphs.focusRail = ":"
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("RadioRoutes"), size: .init(width: 24, height: 8)
    ) {
      VStack(alignment: .leading, spacing: 0) {
        Picker("Mode", selection: probe.binding) {
          Text("Dark").tag(0)
          Text("Light").tag(1)
        }.pickerStyle(.radioGroup)
        Toggle("Enabled", isOn: .constant(true))
      }
      .environment(\.chromeGlyphs, glyphs)
    }
    defer { harness.shutdown() }
    #expect(harness.frame.contains(": <+> Dark"))
    #expect(harness.frame.contains("<+> Enabled"))
    let labelPoint = try #require(harness.point(forText: "Light"))
    try harness.clickText("<->")
    #expect(probe.selection == 1)
    #expect(probe.writes == 1)
    let updated = try harness.renderAfterExternalMutation()
    #expect(updated.contains(": <+> Light"))
    #expect(harness.point(forText: "Light") == labelPoint)
  }

  @Test("ASCII selection stays distinct from an adjoining picker border")
  func asciiSelection() {
    let ascii = TerminalSurfaceRenderer(capabilityProfile: .previewASCII)
    for style in [AnyPickerStyle.inline, .radioGroup] {
      let surface = DefaultRenderer().render(
        Picker("Mode", selection: .constant(1)) {
          Text("Dark").tag(1)
          Text("Light").tag(2)
        }.pickerStyle(style),
        context: .init(identity: testIdentity("PickerASCII")),
        proposal: .init(width: 24, height: 6)
      ).rasterSurface
      let output = ascii.render(surface)
      #expect(output.contains("|> "), "\(output)")
      #expect(!output.contains("||"), "\(output)")
    }
  }

  @Test("every built-in picker fixture has inert routes", arguments: PickerTreatment.builtIns)
  func builtInFixturesAreInert(_ treatment: PickerTreatment) {
    let configuration = fixtureConfiguration()
    let artifacts = DefaultRenderer().render(
      treatment.fixtureBody(configuration),
      context: .init(identity: testIdentity("PickerFixture")),
      proposal: .init(width: 40, height: 8)
    )
    #expect(pointerTargets(artifacts.resolvedTree).isEmpty)
    #expect(artifacts.diagnostics.runtime.issues.isEmpty)
    #expect(artifacts.rasterSurface.lines.joined().contains("Beta"))
  }

  @Test("fixture option and trigger wrappers are inert, even with a supplied identity")
  func consumerFixtureRoutesAreInert() {
    let configuration = fixtureConfiguration()
    let artifacts = DefaultRenderer().render(
      ConsumerPickerStyle(menu: true, duplicates: true).makeBody(configuration: configuration),
      context: .init(identity: testIdentity("PickerFixture")),
      proposal: .init(width: 40, height: 8)
    )
    #expect(pointerTargets(artifacts.resolvedTree).isEmpty)
    #expect(artifacts.diagnostics.runtime.issues.isEmpty)
    #expect(configuration.options.map(\.index) == [0, 1])
    #expect(configuration.options.map(\.isSelected) == [true, false])
  }

  @Test(
    "public option routes select duplicate labels by occurrence",
    arguments: PickerTreatment.allCases)
  func pointerSelection(_ treatment: PickerTreatment) throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("Root"), size: .init(width: 42, height: 12)
    ) {
      PickerParityFixture(probe: probe, style: treatment.style)
    }
    defer { harness.shutdown() }
    _ = try harness.focusText("Choice")
    if treatment.isMenu {
      // Focus has already expanded the menu before presentation.
      #expect(harness.frame.contains("Duplicate"))
    }
    _ = try harness.clickText("Duplicate", chooseLast: true)
    #expect(probe.selection == 2)
    #expect(probe.writes == 1)
  }

  @Test(
    "built-in and consumer menu triggers toggle with pointer and keyboard",
    arguments: [false, true])
  func menuTriggerToggles(_ consumer: Bool) throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("Root"), size: .init(width: 42, height: 12)
    ) {
      PickerParityFixture(
        probe: probe,
        style: consumer ? AnyPickerStyle(ConsumerPickerStyle(menu: true)) : .menu
      )
    }
    defer { harness.shutdown() }
    #expect(harness.frame.contains("Duplicate"))
    _ = try harness.pressKey(KeyPress(.escape))
    _ = try harness.clickText("Alpha")
    #expect(harness.frame.contains("Duplicate"))
    var frame = try harness.clickText("Alpha")
    #expect(!frame.contains("Duplicate"))
    frame = try harness.clickText("Alpha")
    #expect(frame.contains("Duplicate"))
    frame = try harness.pressKey(KeyPress(.escape))
    #expect(!frame.contains("Duplicate"))
    frame = try harness.pressKey(KeyPress(.return))
    #expect(frame.contains("Duplicate"))
    frame = try harness.pressKey(KeyPress(.space))
    #expect(!frame.contains("Duplicate"))
    frame = try harness.pressKey(KeyPress(.arrowDown))
    #expect(frame.contains("Duplicate"))
    #expect(probe.selection == 0, "opening the menu leaves the value unchanged")
    _ = try harness.pressKey(KeyPress(.arrowDown))
    #expect(probe.selection == 1)
  }

  @Test(
    "disabled menu options leave selection and expansion unchanged",
    arguments: [false, true], [false, true])
  func disabledMenuOptionIsInert(consumer: Bool, batched: Bool) throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("DisabledMenuOption"), size: .init(width: 42, height: 12)
    ) {
      Picker("Choice", selection: probe.binding) {
        Text("Alpha").tag(0)
        Text("Disabled").tag(1).disabled(true)
        Text("Enabled").tag(2)
      }
      .pickerStyle(consumer ? AnyPickerStyle(ConsumerPickerStyle(menu: true)) : .menu)
    }
    defer { harness.shutdown() }
    _ = try harness.focusText("Choice")
    let point = try #require(harness.point(forText: "Disabled"))
    #expect(
      harness.runLoop.handle(
        RuntimeEvent.input(InputEvent.mouse(.init(kind: .down(.primary), location: point)))) == nil)
    if !batched { _ = try harness.render() }
    #expect(
      harness.runLoop.handle(
        RuntimeEvent.input(InputEvent.mouse(.init(kind: .up(.primary), location: point)))) == nil)
    _ = try harness.render()
    #expect(probe.selection == 0)
    #expect(probe.writes == 0)
    #expect(harness.frame.contains("Disabled"), "disabled click must leave the menu open")
    #expect(harness.frame.contains("Enabled"))
    if harness.frame.contains("Enabled") {
      _ = try harness.clickText("Enabled")
      #expect(probe.selection == 2)
      #expect(probe.writes == 1)
      #expect(!harness.frame.contains("Disabled"), "enabled selection still collapses the menu")
    }
  }

  @Test("omitting a menu trigger preserves expansion through keyboard actions")
  func omittedMenuTriggerPreservesKeyboard() throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("Root"), size: .init(width: 42, height: 12)
    ) {
      PickerParityFixture(
        probe: probe,
        style: AnyPickerStyle(ConsumerPickerStyle(menu: true, omitsRoutes: true))
      )
    }
    defer { harness.shutdown() }
    _ = try harness.focusText("Choice")
    _ = try harness.pressKey(KeyPress(.arrowDown))
    var frame = try harness.pressKey(KeyPress(.escape))
    #expect(!frame.contains("Alpha"))
    frame = try harness.pressKey(KeyPress(.return))
    #expect(frame.contains("Alpha"))
    #expect(probe.selection == 1)
    #expect(probe.writes == 1)
  }

  @Test("omitting public routes preserves keyboard navigation")
  func omittedRoutesPreserveKeyboard() throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("Root"), size: .init(width: 42, height: 12)
    ) {
      PickerParityFixture(
        probe: probe, style: AnyPickerStyle(ConsumerPickerStyle(omitsRoutes: true)))
    }
    defer { harness.shutdown() }
    _ = try harness.focusText("Choice")
    _ = try harness.clickText("Duplicate", chooseLast: true)
    #expect(probe.selection == 0)
    _ = try harness.pressKey(KeyPress(.arrowDown))
    #expect(probe.selection == 1)
  }

  @Test("disabled picker routes cannot change selection", arguments: PickerTreatment.allCases)
  func disabledSelection(_ treatment: PickerTreatment) throws {
    let probe = PickerParityProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("Root"), size: .init(width: 42, height: 12)
    ) {
      PickerParityFixture(probe: probe, style: treatment.style).disabled(true)
    }
    defer { harness.shutdown() }
    _ = try harness.clickText(treatment.isMenu ? "Alpha" : "Duplicate", chooseLast: true)
    _ = try harness.pressKey(KeyPress(.arrowDown))
    #expect(probe.selection == 0)
    #expect(probe.writes == 0)
  }

  @Test("duplicate option and trigger wrappers report and keep only the first target")
  func duplicateRoutes() {
    let identity = testIdentity("Picker")
    let probe = PickerParityProbe()
    var environment = EnvironmentValues()
    environment.focusedIdentity = identity
    let artifacts = DefaultRenderer().render(
      PickerParityFixture(
        probe: probe, style: AnyPickerStyle(ConsumerPickerStyle(menu: true, duplicates: true))),
      context: .init(
        identity: testIdentity("Root"), environmentValues: environment, applyEnvironmentValues: true
      ),
      proposal: .init(width: 60, height: 12)
    )
    let issues = artifacts.diagnostics.runtime.issues.filter {
      $0.typedCode == .Style.duplicateRoute
    }
    #expect(issues.count == 4)
    #expect(
      issues.allSatisfy {
        $0.reason?.rawValue == "PickerStyle" && $0.message.contains("ConsumerPickerStyle")
      }
    )
    let targets = pointerTargets(artifacts.resolvedTree)
    for issue in issues {
      #expect(targets.filter { $0 == issue.identity }.count == 1)
    }
  }

  private func fixtureConfiguration() -> PickerStyleConfiguration {
    PickerStyleConfiguration(
      controlIdentity: testIdentity("FixtureMustNotBecomeARoute"),
      label: .init { Text("Choice") },
      options: [.init(label: "Alpha"), .init(label: "Beta")],
      selectedIndex: 0,
      isFocused: true,
      isActiveNavigation: true,
      showsFocusEffect: true,
      isEnabled: true,
      styleEnvironment: .init(),
      viewportLineCount: nil,
      lineWidth: nil
    )
  }
}

enum PickerTreatment: CaseIterable, Sendable {
  case automatic, inline, segmented, radio, menu, consumer, consumerMenu

  static let builtIns: [Self] = [.automatic, .inline, .segmented, .radio, .menu]

  var isMenu: Bool { self == .menu || self == .consumerMenu }

  var style: AnyPickerStyle {
    switch self {
    case .automatic: .automatic
    case .inline: .inline
    case .segmented: .segmented
    case .radio: .radioGroup
    case .menu: .menu
    case .consumer: AnyPickerStyle(ConsumerPickerStyle())
    case .consumerMenu: AnyPickerStyle(ConsumerPickerStyle(menu: true))
    }
  }

  @MainActor @ViewBuilder
  func fixtureBody(_ configuration: PickerStyleConfiguration) -> some View {
    switch self {
    case .automatic: AutomaticPickerStyle().makeBody(configuration: configuration)
    case .inline: InlinePickerStyle().makeBody(configuration: configuration)
    case .segmented: SegmentedPickerStyle().makeBody(configuration: configuration)
    case .radio: RadioGroupPickerStyle().makeBody(configuration: configuration)
    case .menu: MenuPickerStyle().makeBody(configuration: configuration)
    case .consumer: ConsumerPickerStyle().makeBody(configuration: configuration)
    case .consumerMenu: ConsumerPickerStyle(menu: true).makeBody(configuration: configuration)
    }
  }
}

@MainActor
private final class PickerParityProbe {
  var selection = 0
  var writes = 0

  var binding: Binding<Int> {
    Binding(
      get: { self.selection },
      set: {
        self.selection = $0
        self.writes += 1
      })
  }
}

@MainActor
private struct PickerParityFixture: @MainActor View {
  let probe: PickerParityProbe
  let style: AnyPickerStyle

  var body: some View {
    Picker("Choice", selection: probe.binding) {
      Text("Alpha").tag(0)
      Text("Duplicate").tag(1)
      Text("Duplicate").tag(2)
    }
    .pickerStyle(style)
    .id(testIdentity("Picker"))
  }
}

private func pointerTargets(_ node: ResolvedNode) -> [Identity] {
  (node.semanticMetadata.participatesInPointerHitTesting ? [node.identity] : [])
    + node.children.flatMap(pointerTargets)
}

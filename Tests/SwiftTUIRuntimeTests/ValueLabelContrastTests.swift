import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
struct ValueLabelContrastTests {
  @Test(
    "button toggle preserves on and off in focused and disabled palettes",
    arguments: [false, true], [false, true])
  func buttonToggle(light: Bool, enabled: Bool) throws {
    let appearance: TerminalAppearance =
      light
      ? .init(foregroundColor: .black, backgroundColor: .white, tintColor: .blue)
      : .fallback
    let id = testIdentity("Toggle")
    var environment = EnvironmentValues()
    environment.terminalAppearance = appearance
    if enabled { environment.focusedIdentity = id }
    func colors(_ on: Bool) throws -> (String, String) {
      let surface = DefaultRenderer().render(
        Toggle("Sound", isOn: .constant(on)).toggleStyle(.button).disabled(!enabled).id(id),
        context: .init(identity: testIdentity("Root"), environmentValues: environment),
        proposal: .init(width: 14, height: 1)
      ).rasterSurface
      let cell = try #require(surface.cells.joined().first { $0.character == "S" })
      let ink = cell.style?.foregroundColor ?? appearance.foregroundColor
      let paper = cell.style?.backgroundColor ?? appearance.backgroundColor
      #expect(ink.contrastRatio(to: paper) >= 4.5)
      return (ink.hexString(), paper.hexString())
    }
    let off = try colors(false)
    let on = try colors(true)
    #expect(off.0 == on.1)
    #expect(off.1 == on.0)
  }

  @Test(
    "prominent actions keep their weight and hit area across states", arguments: [false, true],
    [false, true])
  func prominentActions(enabled: Bool, focused: Bool) throws {
    let id = testIdentity("Action")
    var environment = EnvironmentValues()
    if focused && enabled { environment.focusedIdentity = id }
    func render(_ style: AnyButtonStyle) -> RenderResult {
      DefaultRenderer().render(
        Button("Save") {}.buttonStyle(style).disabled(!enabled).id(id),
        context: .init(identity: testIdentity("Root"), environmentValues: environment),
        proposal: .init(width: 12, height: 1))
    }
    let automatic = render(.automatic)
    let prominent = render(.borderedProminent)
    #expect(automatic.rasterSurface.lines == prominent.rasterSurface.lines)
    #expect(
      automatic.semanticSnapshot.interactionRegions.map(\.rect)
        == prominent.semanticSnapshot.interactionRegions.map(\.rect))
    let ordinary = try #require(
      automatic.rasterSurface.cells.joined().first { $0.character == "S" })
    let primary = try #require(prominent.rasterSurface.cells.joined().first { $0.character == "S" })
    #expect(ordinary.style?.emphasis.contains(.bold) != true)
    #expect(primary.style?.emphasis.contains(.bold) == true)
  }

  @Test(
    "disabled controls retain legible labels, values and selected segments",
    arguments: [false, true])
  func disabledControls(light: Bool) throws {
    let appearance: TerminalAppearance =
      light
      ? .init(foregroundColor: .black, backgroundColor: .white, tintColor: .blue)
      : .fallback
    var environment = EnvironmentValues()
    environment.terminalAppearance = appearance
    func verify<V: View>(_ control: V, checking glyphs: String) throws {
      let surface = DefaultRenderer().render(
        control.disabled(true),
        context: .init(identity: testIdentity("Disabled"), environmentValues: environment),
        proposal: .init(width: 32, height: 5)
      ).rasterSurface
      for glyph in glyphs {
        let cell = try #require(surface.cells.joined().first { $0.character == glyph })
        let ink = cell.style?.foregroundColor ?? appearance.foregroundColor
        let paper = cell.style?.backgroundColor ?? appearance.backgroundColor
        #expect(ink.contrastRatio(to: paper) >= 4.5, "\(glyph) in \(V.self)")
        #expect(ink.hexString() != appearance.foregroundColor.hexString())
      }
    }
    try verify(Button("Save") {}, checking: "S")
    try verify(Toggle("Sound", isOn: .constant(true)), checking: "S")
    try verify(TextField("Name", text: .constant("Ada")), checking: "A")
    try verify(
      Link("Help", destination: "https://example.org").linkStyle(.underlined), checking: "H")
    try verify(Stepper("Count", value: .constant(4), in: 0...4), checking: "C4")
    try verify(Slider("Gain", value: .constant(1.0), in: 0...1), checking: "G1")
    for style in [AnyPickerStyle.inline, .segmented, .compactSegmented, .radioGroup, .menu] {
      try verify(
        Picker("Mode", selection: .constant(1)) {
          Text("Day").tag(0)
          Text("Night").tag(1)
        }.pickerStyle(style), checking: "MN")
    }
  }

  @Test(
    "enabled value-control labels retain text contrast in light and dark appearances",
    arguments: [false, true], [false, true])
  func labels(light: Bool, focused: Bool) throws {
    let appearance: TerminalAppearance =
      light
      ? .init(foregroundColor: .black, backgroundColor: .white, tintColor: .blue)
      : .fallback
    let identity = testIdentity("ValueControl")
    var environment = EnvironmentValues()
    environment.terminalAppearance = appearance
    if focused { environment.focusedIdentity = identity }
    func verify<V: View>(_ control: V, label: Character) throws {
      let surface = DefaultRenderer().render(
        control.id(identity),
        context: .init(identity: testIdentity("Root"), environmentValues: environment),
        proposal: .init(width: 32, height: 3)
      ).rasterSurface
      let cell = try #require(surface.cells.flatMap { $0 }.first { $0.character == label })
      let foreground = cell.style?.foregroundColor ?? appearance.foregroundColor
      let background = cell.style?.backgroundColor ?? appearance.backgroundColor
      #expect(foreground.contrastRatio(to: background) >= 4.5)
    }
    try verify(Slider("Gain", value: .constant(0.5), in: 0...1), label: "G")
    try verify(Stepper("Count", value: .constant(1), in: 0...4), label: "C")
    try verify(
      Stepper("Count", value: .constant(1), in: 0...4).stepperStyle(.compact), label: "C")
  }
}

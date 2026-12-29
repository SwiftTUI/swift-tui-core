@_spi(StyleFixtures) import SwiftTUIViews
import Testing

@MainActor
struct ScrollLinkStyleFixtureTests {
  @Test("scroll fixtures expose automatic and minimal treatments without live state")
  func scrollBuiltIns() {
    let configuration = ScrollViewStyleConfiguration(
      axes: [.horizontal, .vertical], visibleIndicatorAxes: .vertical,
      focusedIndicatorAxes: [], allowsDirectManipulation: false, isEnabled: true,
      styleEnvironment: .init())
    let automatic = AutomaticScrollViewStyle().resolveStyle(for: configuration)
    let minimal = MinimalScrollViewStyle().resolveStyle(for: configuration)
    #expect(automatic.contentInsets == .zero)
    #expect(automatic.verticalIndicatorGlyph == "▐")
    #expect(automatic.horizontalIndicatorGlyph == "▂")
    #expect(automatic.reservesIndicatorSpace)
    #expect(!minimal.reservesIndicatorSpace)
    #expect(minimal.indicatorStyle == .semantic(.muted))
    #expect(minimal.backgroundStyle == nil)
    #expect(automatic.snapshotLabel != minimal.snapshotLabel)
  }

  @Test("link fixtures distinguish underline policy and retain focused backgrounds")
  func linkBuiltIns() {
    let configuration = LinkStyleConfiguration(
      isInline: true, isEnabled: true, isFocused: true, showsFocusEffect: true,
      isPressed: false, styleEnvironment: .init())
    let automatic = AutomaticLinkStyle().resolveStyle(for: configuration)
    let underlined = UnderlinedLinkStyle().resolveStyle(for: configuration)
    let plain = PlainLinkStyle().resolveStyle(for: configuration)
    #expect(configuration.isFocused && configuration.showsFocusEffect)
    #expect(automatic.underline == .visible(.init(pattern: .solid)))
    #expect(underlined.foregroundStyle == .semantic(.link))
    #expect(underlined.underline == .visible(.init(pattern: .solid)))
    #expect(plain.foregroundStyle == nil)
    #expect(plain.underline == .hidden)
    #expect(plain.backgroundStyle == automatic.backgroundStyle)
    #expect(plain.backgroundStyle != nil)
  }

  @Test("disabled links use full-opacity placeholder ink and preserve underline policy")
  func disabledLinkFixtures() {
    let configuration = LinkStyleConfiguration(
      isInline: false, isEnabled: false, isFocused: false, showsFocusEffect: true,
      isPressed: false, styleEnvironment: .init())
    let automatic = AutomaticLinkStyle().resolveStyle(for: configuration)
    let plain = PlainLinkStyle().resolveStyle(for: configuration)
    let underlined = UnderlinedLinkStyle().resolveStyle(for: configuration)
    let placeholder = configuration.styleEnvironment.resolvedStyle(for: .placeholder)
    for style in [automatic, plain, underlined] {
      #expect(style.opacity == 1)
      #expect(style.foregroundStyle == placeholder)
    }
    #expect(automatic.underline == .visible(.init(pattern: .solid)))
    #expect(underlined.underline == .visible(.init(pattern: .dot)))
    #expect(plain.underline == .hidden)
  }
}

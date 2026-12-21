import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
struct AppearancePropagationTests {
  private struct Swatch: View, Equatable {
    @Environment(\.terminalAppearance) private var appearance

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { true }

    var body: some View {
      Text(appearance.tintColor.hexString()).foregroundStyle(.tint)
    }
  }

  private struct Samples: View {
    let tint: Color?
    let edited: Identity

    @ViewBuilder var edits: some View {
      if let tint {
        let appearance = Self.appearance(tint)
        Swatch().environment(\.terminalAppearance, appearance)
        Swatch().environment(\.terminalAppearance.tintColor, tint)
        Swatch().transformEnvironment(\.terminalAppearance.tintColor) { $0 = tint }
        Swatch().transformEnvironment(\.self) { $0.terminalAppearance = appearance }
        Swatch().environment(\.terminalAppearance.tintColor, .green)
          .transformEnvironment(\.self) { $0.terminalAppearance = appearance }
      } else {
        Swatch()
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) { edits }.id(edited)
        Swatch().equatable()
      }
    }

    static func appearance(_ tint: Color) -> TerminalAppearance {
      .init(foregroundColor: .white, backgroundColor: .black, tintColor: tint, source: .override)
    }
  }

  @Test(
    "Inherited appearance, resolved style and semantic paint change together",
    arguments: [false, true], [false, true])
  func appearanceEdits(explicitTheme: Bool, retained: Bool) throws {
    let renderer = DefaultRenderer()
    let root = testIdentity("AppearanceEdits")
    let edited = root.child(.init(rawValue: "Edits"))
    var values = EnvironmentValues()
    values.terminalAppearance = Samples.appearance(.yellow)
    if explicitTheme { values.theme = Theme(tint: .magenta) }

    for tint: Color? in [.red, .blue, nil] {
      let context = ResolveContext(
        identity: root, environmentValues: values,
        invalidatedIdentities: retained ? [edited] : [])
      let frame = renderer.render(Samples(tint: tint, edited: edited), context: context)
      let colors: [Color] = tint.map { [$0, $0, $0, $0, .green, .yellow] } ?? [.yellow, .yellow]
      let styles = textStyles(in: frame.resolvedTree)
      try #require(styles.count == colors.count)
      try #require(frame.rasterSurface.cells.count == colors.count)
      #expect(
        frame.rasterSurface.lines
          == colors.map { $0.hexString() })
      for (row, color) in colors.enumerated() {
        let expected = Samples.appearance(color)
        #expect(styles[row].appearance == expected)
        let theme = values.theme ?? expected.synthesizedTheme()
        #expect(styles[row].theme == theme)
        let cell = try #require(frame.rasterSurface.cells[row].first)
        #expect(cell.style?.foregroundColor?.hexString() == theme.tint.hexString())
      }
      if retained, tint == .blue {
        #expect(frame.diagnostics.work.resolvedNodesReused > 0)
      }
    }
  }

  private func textStyles(in node: ResolvedNode) -> [StyleEnvironmentSnapshot] {
    if node.kind == .view(.text) { return [node.environmentSnapshot.style] }
    return node.children.flatMap { textStyles(in: $0) }
  }

  @Test("Unrelated edits share style storage and replacing the environment withdraws old inputs")
  func styleStorageFollowsWrites() {
    let original = ResolveContext().settingEnvironment(\.terminalAppearance.tintColor, to: .red)
      .settingEnvironment(\.theme, to: Theme(tint: .yellow))
    let unrelated = original.transformingEnvironment(\.self) { $0.isEnabled = false }
    #expect(original.environment.style.heavyFields === unrelated.environment.style.heavyFields)
    #expect(!unrelated.environment.style.isEnabled)
    let replaced = unrelated.settingEnvironment(\.self, to: EnvironmentValues())
    #expect(replaced.environment.style.appearance == .fallback)
    #expect(replaced.environment.style.theme == TerminalAppearance.fallback.synthesizedTheme())
    #expect(replaced.environment.typedValues.isEmpty)
  }
}

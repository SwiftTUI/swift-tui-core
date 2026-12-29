import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@_spi(StyleFixtures) @testable import SwiftTUIViews

@MainActor
struct ProgressViewSurfaceTests {
  @Test("linear styles render partial, empty and full extents at each color depth")
  func linearTreatments() throws {
    func render(
      _ value: Double, _ style: AnyProgressViewStyle, _ level: HostColorLevel = .trueColor,
      tier: GlyphTier = .standard
    ) -> RasterSurface {
      DefaultRenderer().render(
        ProgressView(value: value, barWidth: 12) {
          EmptyView()
        } currentValueLabel: {
          EmptyView()
        }
        .progressViewStyle(style).environment(\.colorLevel, level).environment(\.glyphTier, tier),
        context: .init(identity: testIdentity("LinearTreatments"), applyEnvironmentValues: true),
        proposal: .init(width: 12, height: 1)
      ).rasterSurface
    }
    #expect(render(0.62, .linear).lines == ["███████▌────"])
    #expect(render(0.01, .linear).lines == ["▏───────────"])
    #expect(render(0.001, .linear).lines == ["────────────"])
    #expect(render(0.625, .thin).lines == ["━━━━━━━╸────"])
    #expect(render(0, .thin).lines == ["────────────"])
    #expect(render(1, .thin).lines == ["━━━━━━━━━━━━"])
    #expect(render(0.5, .gradient, .ansi16).lines == ["██████──────"])
    #expect(render(1, .gradient).lines == ["▌▌▌▌▌▌▌▌▌▌▌▌"])
    let gradient = render(0.5, .gradient)
    #expect(gradient.lines == ["▌▌▌▌▌▌──────"])
    let first = try #require(gradient.cells.first?.first?.style)
    #expect(first.foregroundColor != first.backgroundColor)
    for style in [AnyProgressViewStyle.linear, .thin, .gradient] {
      #expect(render(0.62, style, tier: .ascii).lines == ["#######-----"])
    }
  }

  @Test("pulse softens by host depth and bounces at the end of the track")
  func indeterminatePalette() throws {
    func pulse(_ phase: UInt64, _ level: HostColorLevel) -> RasterSurface {
      let style = LinearProgressViewStyle()
      let configuration = ProgressViewStyleConfiguration(
        fractionCompleted: nil, label: nil, currentValueLabel: nil, barWidth: 12,
        indeterminatePhase: phase, accessibilityReduceMotion: false, styleEnvironment: .init())
      return DefaultRenderer().render(
        style.makeBody(configuration: configuration).environment(\.colorLevel, level),
        context: .init(identity: testIdentity("Pulse"), applyEnvironmentValues: true),
        proposal: .init(width: 12, height: 1)
      ).rasterSurface
    }
    #expect(pulse(0, .ansi256).lines == ["▒██▒────────"])
    #expect(pulse(8, .ansi16).lines == ["────────████"])
    #expect(pulse(9, .ansi16).lines == ["───────████─"])
    let row = try #require(pulse(0, .trueColor).cells.first)
    try #require(row.count >= 2)
    #expect(row[0].style?.foregroundColor != row[1].style?.foregroundColor)
  }

  @Test("a chrome override reaches determinate, moving and reduced-motion metrics before layout")
  func metricChrome() {
    var glyphs = ChromeGlyphs.standard(for: .standard)
    glyphs.metricTrack = "_"
    glyphs.progressFill = "+"
    glyphs.progressRings = ["a", "b", "c"]
    glyphs.progressPending = "!"
    glyphs.sliderFill = "="
    glyphs.sliderThumb = "@"
    func render(_ view: some View) -> String {
      DefaultRenderer().render(
        view.environment(\.chromeGlyphs, glyphs),
        context: .init(identity: testIdentity("MetricChrome"), applyEnvironmentValues: true),
        proposal: .init(width: 32, height: 4)
      ).rasterSurface.lines.joined()
    }
    let progress = ProgressView(value: 0.5, barWidth: 8)
    let pending = ProgressView(barWidth: 8)
    let slider = Slider("Value", value: .constant(0.5), in: 0...1)
    #expect(render(progress).contains("++++____"))
    #expect(render(progress.progressViewStyle(.circular)).contains("b"))
    #expect(render(pending).contains("+++_____"))
    #expect(
      render(pending.environment(\.accessibilityPreferences.reduceMotion, true)).contains(
        "________"))
    #expect(
      render(
        pending.progressViewStyle(.circular).environment(
          \.accessibilityPreferences.reduceMotion, true)
      ).contains("!"))
    #expect(render(slider).contains("====@___"))

    glyphs.sliderThumb = "界"
    glyphs.progressRings = []
    #expect(render(slider).contains("====●___"))
    #expect(render(progress.progressViewStyle(.circular)).contains("◑"))
  }

  @Test("ProgressView renders an indeterminate loading bar without a numeric summary")
  func indeterminateProgressViewRendersLoadingBar() {
    let artifacts = DefaultRenderer().render(
      ProgressView(barWidth: 8),
      context: .init(identity: testIdentity("Progress"))
    )

    let surface = artifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(surface.contains("█"))
    #expect(surface.contains("─"))
    #expect(!surface.contains("/"))
  }

  @Test("ProgressView keeps an indeterminate label visible")
  func indeterminateProgressViewKeepsLabelVisible() {
    let artifacts = DefaultRenderer().render(
      ProgressView("Loading", barWidth: 8),
      context: .init(identity: testIdentity("Loading"))
    )

    let surface = artifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(surface.contains("Loading"))
    #expect(surface.contains("█"))
    #expect(!surface.contains("/"))
  }

  @Test("ProgressView supports an indeterminate builder label")
  func indeterminateProgressViewSupportsBuilderLabel() {
    let artifacts = DefaultRenderer().render(
      ProgressView(barWidth: 8) {
        Text("Buffering")
      },
      context: .init(identity: testIdentity("Buffering"))
    )

    let surface = artifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(surface.contains("Buffering"))
    #expect(surface.contains("█"))
    #expect(!surface.contains("/"))
  }

  @Test("ProgressView still renders determinate progress summaries")
  func determinateProgressViewStillRendersSummary() {
    let artifacts = DefaultRenderer().render(
      ProgressView("Sync", value: 3, total: 4, barWidth: 8),
      context: .init(identity: testIdentity("Sync"))
    )

    let surface = artifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(surface.contains("Sync"))
    #expect(surface.contains("3/4"))
    #expect(surface.contains("█"))
  }
}
extension ProgressViewSurfaceTests {
  @Test("T249: indeterminate progress advances while idle and cancels on removal")
  func indeterminateProgressAdvancesAndCancels() async throws {
    let harness = try AnimatorRuntimeHarness(size: .init(width: 24, height: 5)) {
      ProgressTickFixture()
    }
    defer { harness.shutdown() }
    let initial = harness.frame
    #expect(harness.activeTaskCount == 1)
    try await harness.wait(until: { harness.frame != initial }, timeout: .seconds(3))
    #expect(harness.frame.contains("█"))
    try harness.clickText("Remove")
    #expect(harness.activeTaskCount == 0)
    let framesAfterRemoval = harness.frameRecords.count
    try await harness.hold(for: .milliseconds(250))
    #expect(harness.frameRecords.count == framesAfterRemoval)
  }

  @Test("T249: determinate and reduced-motion progress have no tick task")
  func inactiveProgressHasNoTask() throws {
    let determinate = try AnimatorRuntimeHarness {
      ProgressView(value: 1, total: 2)
    }
    defer { determinate.shutdown() }
    #expect(determinate.activeTaskCount == 0)
    let reduced = try AnimatorRuntimeHarness(motion: .reduced) {
      ProgressView("Loading")
    }
    defer { reduced.shutdown() }
    #expect(reduced.activeTaskCount == 0)
    #expect(reduced.frame.contains("Loading"))
  }
}

private struct ProgressTickFixture: View {
  @State private var visible = true

  var body: some View {
    VStack(alignment: .leading) {
      Button("Remove") { visible = false }
      if visible {
        ProgressView(barWidth: 12)
      }
    }
  }
}

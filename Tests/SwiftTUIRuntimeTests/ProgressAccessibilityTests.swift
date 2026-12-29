import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct ProgressAccessibilityTests {
  @Test(
    "checklist status is one non-emoji cell and a stable accessible name",
    arguments: GlyphTier.allCases)
  func checklist(_ tier: GlyphTier) throws {
    for status in ChecklistStatus.allCases {
      let mark = status.symbol(for: tier)
      #expect(cellWidth(of: mark) == 1)
      #expect(!mark.unicodeScalars.contains { $0.properties.isEmoji })
      let result = DefaultRenderer().render(
        Text("Compile").checklistStatus(status)
          .environment(\.accessibilityPreferences.reduceMotion, true)
          .environment(\.glyphTier, tier),
        context: .init(identity: testIdentity("Checklist"), applyEnvironmentValues: true),
        proposal: .init(width: 16, height: 1))
      try #require(!result.rasterSurface.lines.isEmpty)
      #expect(result.rasterSurface.lines[0].hasPrefix(String(mark) + " Compile"))
      let names = result.semanticSnapshot.accessibilityNodes.compactMap(\.label)
      #expect(names.contains(status.rawValue), "\(names)")
      #expect(names.contains("Compile"))
    }
  }

  @Test(
    "Gauge preserves the absolute value and bounds in both glyph treatments",
    arguments: GlyphTier.allCases)
  func gaugeSemantics(_ tier: GlyphTier) throws {
    let gauge = Gauge(value: 26.0, in: 0...100) {
      Text("Storage")
    } currentValueLabel: {
      Text("26.0 GB")
    } minimumValueLabel: {
      Text("Min")
    } maximumValueLabel: {
      Text("Max")
    }.environment(\.glyphTier, tier)
    func check(_ view: some View, mark: String) throws -> String {
      let result = DefaultRenderer().render(
        view, context: .init(identity: testIdentity("Gauge"), applyEnvironmentValues: true),
        proposal: .init(width: 48, height: 4))
      let node = try #require(
        result.semanticSnapshot.accessibilityNodes.first { $0.role == .progressBar })
      #expect(node.label == "Storage")
      #expect(node.control?.value == .number(26.0))
      #expect(node.control?.minimum == 0)
      #expect(node.control?.maximum == 100)
      #expect(node.properties?.valueDescription == "26.0 GB")
      let surface = result.rasterSurface.lines.joined(separator: "\n")
      #expect(surface.contains(mark), "\(surface)")
      #expect(surface.contains("26.0 GB"))
      return surface
    }
    let linear = try check(
      gauge.gaugeStyle(.linearCapacity), mark: tier == .ascii ? "###-" : "███▏")
    #expect(linear.contains("Min") && linear.contains("Max"))
    _ = try check(gauge.gaugeStyle(.accessoryCircular), mark: tier < .standard ? "1" : "◔")
    let omitted = render(Gauge(value: 2.0) { Text("Load") }.gaugeStyle(HiddenGaugeStyle()))
    #expect(
      omitted.accessibilityNodes.first { $0.role == .progressBar }?.control?.value == .number(1))
  }

  @Test("every progress style owns one named range without actions or a focus stop")
  func progressStyles() throws {
    for style in [
      AnyProgressViewStyle.automatic, .linear, .circular, .init(DecoratedProgressStyle()),
      .init(OmittedProgressStyle()),
    ] {
      for reduceMotion in [false, true] {
        let snapshot = render(
          ProgressView("Download", value: 3, total: 4)
            .progressViewStyle(style).environment(
              \.accessibilityPreferences.reduceMotion, reduceMotion))
        let node = try #require(snapshot.accessibilityNodes.first { $0.role == .progressBar })
        #expect(node.label == "Download")
        #expect(node.control?.value == .number(0.75))
        #expect(node.control?.minimum == 0)
        #expect(node.control?.maximum == 1)
        #expect(node.control?.actions == [])
        #expect(node.properties?.valueDescription == "3/4")
        #expect(node.liveRegion == nil)
        #expect(snapshot.focusRegions.isEmpty)
        #expect(snapshot.accessibilityNodes.compactMap(\.label) == ["Download"])
      }
    }
  }

  @Test("indeterminate progress and nested style spinners expose one stable unnamed-range item")
  func indeterminate() throws {
    for style in [
      AnyProgressViewStyle.automatic, .linear, .circular, .init(DecoratedProgressStyle()),
    ] {
      for reduceMotion in [false, true] {
        let snapshot = render(
          ProgressView().progressViewStyle(style)
            .environment(\.accessibilityPreferences.reduceMotion, reduceMotion))
        let nodes = snapshot.accessibilityNodes.filter { $0.role == .progressBar }
        #expect(nodes.count == 1)
        let node = try #require(nodes.first)
        #expect(node.label == "Progress")
        #expect(node.control?.value == nil)
        #expect(node.properties?.valueDescription == nil)
        #expect(node.liveRegion == nil)
        #expect(snapshot.accessibilityNodes.compactMap(\.label) == ["Progress"])
      }
    }
  }

  @Test("generic name and value slots stay separate and deduplicate repeated style placement")
  func authoredValue() throws {
    let snapshot = render(
      ProgressView(value: 2, total: 4) {
        Text("Download")
        Text("documents")
      } currentValueLabel: {
        Text("Two")
        Text("visual").accessibilityLabel("files received")
        Text("decoration").accessibilityHidden()
      }.progressViewStyle(DecoratedProgressStyle()))
    let node = try #require(snapshot.accessibilityNodes.first { $0.role == .progressBar })
    #expect(node.label == "Download documents")
    #expect(node.properties?.valueDescription == "Two files received")
    #expect(snapshot.accessibilityNodes.compactMap(\.label) == ["Download documents"])

    let overrides = render(
      VStack {
        ProgressView("Download", value: 0.5).accessibilityLabel("Transfer")
          .accessibilityProperties(.init(valueDescription: "Half received"))
        ProgressView("Silent", value: 0.5).accessibilityLabel("")
          .accessibilityProperties(.init(valueDescription: ""))
        ProgressView("Hidden", value: 0.5).accessibilityHidden()
      })
    let nodes = overrides.accessibilityNodes.filter { $0.role == .progressBar }
    #expect(nodes.map(\.label) == ["Transfer", ""])
    #expect(nodes.map { $0.properties?.valueDescription } == ["Half received", ""])
  }

  @Test("numeric progress follows visual clamping and never exports nonfinite numbers")
  func numericEdges() throws {
    for (value, total, expected, description) in [
      (-2.0, 4.0, 0.0, "0/4"), (8, 4, 1, "4/4"), (1, 0, 1, "100%"),
      (0, 0, 0, "0%"), (.nan, 4, 0, "0/4"), (.infinity, 4, 1, "4/4"),
      (-.infinity, 4, 0, "0/4"), (1, .infinity, 0, "0%"),
      (.infinity, .infinity, 0, "0%"), (1, -4, 1, "100%"),
    ] {
      let snapshot = render(ProgressView(value: value, total: total))
      let node = try #require(snapshot.accessibilityNodes.first { $0.role == .progressBar })
      #expect(node.control?.value == .number(expected))
      #expect(node.properties?.valueDescription == description)
      #expect(node.label == "Progress")
    }
  }

  @Test("every spinner preset exposes stage meaning independent of its glyph or motion policy")
  func spinnerStyles() throws {
    let styles: [GlyphSpinnerStyle] = [
      .arcOrbit, .arrowCompass, .asteriskCycle, .automatic, .barRise, .blockCorners,
      .boxCornerOrbit, .brailleBlockFill, .brailleDotFade, .brailleDotOrbit, .brailleLinePulse,
      .brailleLineSweep, .brailleLoop, .brailleLoopFilled, .brailleRamp, .brailleRing,
      .brailleRingFilled, .brailleSweep, .circleFill, .circleOrbit, .clockFace, .diamondPulse,
      .diceRoll, .dotChase, .ellipsis, .globe, .glyphPulse, .halfCircle, .heavyArrowCompass,
      .horizontalBarFill, .line, .lineCompass, .moonPhase, .oghamPulse, .quadrantCorners,
      .quadrantOrbit,
      .segmentedBar, .shadeFade, .triangleCompass, .verticalBarFill,
      .init(activeFrames: ["x", "y"], inactiveFrame: "-", finishedFrame: "+"),
    ]
    for style in styles {
      for reduceMotion in [false, true] {
        for (stage, value, description) in [
          (Spinner.Stage.inactive, AccessibilityValue.number(0), "Inactive"),
          (.active, nil, "In progress"), (.finished, .number(1), "Completed"),
        ] {
          let snapshot = render(
            Spinner(stage: stage).spinnerStyle(style)
              .environment(\.accessibilityPreferences.reduceMotion, reduceMotion)
              .accessibilityLabel("Sync"))
          let node = try #require(snapshot.accessibilityNodes.first { $0.role == .progressBar })
          #expect(node.label == "Sync")
          #expect(node.control?.value == value)
          #expect(node.control?.actions == [])
          #expect(node.properties?.valueDescription == description)
          #expect(node.liveRegion == nil)
          #expect(snapshot.focusRegions.isEmpty)
          #expect(snapshot.accessibilityNodes.compactMap(\.label) == ["Sync"])
        }
      }
    }
  }

  @Test("retained updates refresh progress, generic value content and spinner stage together")
  func retainedUpdates() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("ProgressUpdates"), size: .init(width: 80, height: 20)
    ) {
      ProgressUpdateFixture()
    }
    defer { harness.shutdown() }
    for count in 1...3 {
      _ = try harness.clickText("Advance")
      let nodes = harness.runLoop.routingSemanticSnapshot.accessibilityNodes
      let progress = try #require(
        nodes.first { $0.role == .progressBar && $0.label == "Download files" })
      #expect(progress.control?.value == .number(Double(count) / 3))
      #expect(progress.properties?.valueDescription == "Received \(count)")
      let spinner = try #require(nodes.first { $0.role == .progressBar && $0.label == "Activity" })
      #expect(spinner.properties?.valueDescription == (count == 3 ? "Completed" : "In progress"))
      #expect(nodes.filter { $0.role == .progressBar }.count == 2)
      #expect(harness.runLoop.routingSemanticSnapshot.accessibilityAnnouncements.isEmpty)
    }
  }

  private func render<V: View>(_ view: V) -> SemanticSnapshot {
    DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity("ProgressAccessibility"), applyEnvironmentValues: true),
      proposal: .init(width: 80, height: 30)
    ).semanticSnapshot
  }
}

private struct DecoratedProgressStyle: ProgressViewStyle {
  func makeBody(configuration: ProgressViewStyleConfiguration) -> some View {
    VStack {
      Text("style chrome")
      if let label = configuration.label { label }
      if let value = configuration.currentValueLabel { value }
      if let label = configuration.label { label }
      if let value = configuration.currentValueLabel { value }
      Spinner()
    }
  }
}

private struct OmittedProgressStyle: ProgressViewStyle {
  func makeBody(configuration: ProgressViewStyleConfiguration) -> some View { Text("chrome only") }
}

private struct ProgressUpdateFixture: View {
  @State private var received = 0
  var body: some View {
    VStack {
      Button("Advance") { received += 1 }
      ProgressView(value: Double(received), total: 3) {
        HStack {
          Text("Download")
          Text("files")
        }
      } currentValueLabel: {
        HStack {
          Text("Received")
          Text("\(received)")
        }
      }.progressViewStyle(DecoratedProgressStyle())
      Spinner(stage: received == 3 ? .finished : .active).accessibilityLabel("Activity")
    }.environment(\.accessibilityPreferences.reduceMotion, true)
  }
}

private struct HiddenGaugeStyle: GaugeStyle {
  func makeBody(configuration: GaugeStyleConfiguration) -> some View {
    Text("Compact")
  }
}

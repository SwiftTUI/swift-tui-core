import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

@MainActor
@Suite(.serialized)
struct AccessibilityRepresentationAnimationReuseTests {
  @Test("a rebuilt submit chain denies reuse without hiding observable changes")
  func submitShadowComparison() {
    func node(handlers: Int, enabled: Bool = true) -> ResolvedNode {
      var values = EnvironmentValues()
      values.isEnabled = enabled
      var action: SubmitAction?
      for _ in 0..<handlers {
        action = SubmitAction(stateOwnerScope: nil, action: {}, inherited: action)
      }
      values.submitAction = action
      var node = ResolvedNode(identity: testIdentity("Search"), kind: .root)
      node.environmentSnapshot = values.applying(to: .init())
      return node
    }

    let prior = node(handlers: 1)
    let current = node(handlers: 1)
    #expect(!current.memoReuseEquivalent(to: prior))
    #expect(current.memoUnsoundContentDivergence(from: prior) == nil)
    #expect(current.memoFirstDifferingField(from: prior) == "environmentSnapshot")
    for changed in [node(handlers: 0), node(handlers: 2), node(handlers: 1, enabled: false)] {
      #expect(changed.memoUnsoundContentDivergence(from: prior) == "environmentSnapshot")
    }
  }

  @Test("a re-evaluated field submits the latest nested captures")
  func updatedSubmitCaptures() throws {
    let log = SubmitLog()
    let host = try RunLoopTestHarness(size: .init(width: 32, height: 4)) {
      SubmitScreen(log: log)
    }
    defer { host.shutdown() }
    try host.press(.init(.return))
    try host.press(.init(.character("g"), modifiers: .ctrl))
    try host.press(.init(.return))
    #expect(log.events == ["outer 0", "inner 0", "outer 1", "inner 1"])
  }

  @Test("an unchanged representation and sibling controls are served while the meter animates")
  func meterAnimationBodyCounts() throws {
    let counts = MeterBodyCounts()
    let host = try RunLoopTestHarness(size: .init(width: 40, height: 6)) {
      MeterScreen(counts: counts)
    }
    defer { host.shutdown() }
    try host.press(KeyPress(.space))
    // The first wake leaves the write transaction. Subsequent samples share
    // transaction intent, so only the animated site needs a new body.
    #expect(try host.advanceToNextWake())
    let firstSample = (counts.meter, counts.representation, counts.sibling)
    for _ in 0..<64 {
      if try !host.advanceToNextWake() { break }
    }
    #expect(host.nextWake == nil)
    #expect(counts.meter - firstSample.0 > 10, "meter bodies: \(counts.meter)")
    if animatableProbeEvaluatesSelectively {
      #expect(
        counts.representation == firstSample.1, "representation bodies: \(counts.representation)")
      #expect(counts.sibling == firstSample.2, "sibling bodies: \(counts.sibling)")
    }
    #expect(host.lines.contains { $0.contains("############") })
  }
}

@MainActor
private final class SubmitLog {
  var events: [String] = []
}

@MainActor
private struct SubmitScreen: @MainActor View {
  @State private var generation = 0
  let log: SubmitLog

  var body: some View {
    let captured = generation
    VStack {
      TextField("Search", text: .constant(""))
        .onSubmit { log.events.append("inner \(captured)") }
    }
    .onSubmit { log.events.append("outer \(captured)") }
    .onKeyPress(.character("g"), modifiers: .ctrl) { _ in
      generation += 1
      return .handled
    }
  }
}

@MainActor
private final class MeterBodyCounts {
  var meter = 0
  var representation = 0
  var sibling = 0
}

@MainActor
private struct MeterScreen: @MainActor View {
  @State private var grown = false
  let counts: MeterBodyCounts

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("animate").focusable().onKeyPress(.space) { _ in
        withAnimation(.linear(duration: .milliseconds(500))) { grown.toggle() }
        return .handled
      }
      MeterTrack(level: grown ? 12 : 1, counts: counts)
    }
  }
}

@MainActor
private struct MeterTrack: @MainActor View, Animatable {
  var level: Double
  let counts: MeterBodyCounts
  nonisolated var animatableData: Double {
    get { level }
    set { level = newValue }
  }
  var body: some View {
    let _ = counts.meter += 1
    VStack(alignment: .leading, spacing: 0) {
      Text(String(repeating: "#", count: Int(level.rounded())))
        .accessibilityRepresentation {
          MeterRepresentation(counts: counts)
        }
      MeterSibling(counts: counts)
    }
  }
}

// Ordinary authored representation with no custom equality witness.
@MainActor
private struct MeterRepresentation: @MainActor View {
  let counts: MeterBodyCounts

  var body: some View {
    let _ = counts.representation += 1
    MeterControls()
  }
}

@MainActor
private struct MeterSibling: @MainActor View, @MainActor Equatable {
  let counts: MeterBodyCounts

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.counts === rhs.counts
  }

  var body: some View {
    let _ = counts.sibling += 1
    MeterControls()
  }
}

private struct MeterControls: View {
  // A chart review tracks its current selection as an optional identifier.
  @State private var selection: String?

  var body: some View {
    VStack {
      Stepper(selection ?? "Steps", value: .constant(2), in: 0...10)
      TextField("Search", text: .constant("")).onSubmit { selection = "Found" }
    }
  }
}

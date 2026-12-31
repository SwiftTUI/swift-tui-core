import Foundation
import Observation
@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct GeometryReaderSurfaceTests {
  @Test("a replacement masks the late child only above the write")
  func replacementKeepsItsPosition() throws {
    let log = LatePreferenceLog()
    let harness = try RunLoopTestHarness(size: .init(width: 30, height: 8)) {
      LatePreferenceScene(log: log, replace: true)
    }
    defer { harness.shutdown() }

    #expect(harness.lines.first?.contains("observed 77") == true)
    try harness.resize(to: .init(width: 20, height: 8))
    #expect(harness.lines.first?.contains("observed 77") == true)
    try harness.press(KeyPress(.character("w")))
    #expect(harness.lines.first?.contains("observed 77") == true)
    #expect(log.inner == [30, 20, 0])
    #expect(log.outer == [77])
  }

  @Test("an enclosing transform runs on the default after the writer goes away")
  func transformIncludesLateWriterAndItsRemoval() throws {
    let log = LatePreferenceLog()
    let harness = try RunLoopTestHarness(size: .init(width: 30, height: 8)) {
      LatePreferenceScene(log: log, replace: false)
    }
    defer { harness.shutdown() }

    #expect(harness.lines.first?.contains("observed 35") == true)
    try harness.resize(to: .init(width: 20, height: 8))
    #expect(harness.lines.first?.contains("observed 25") == true)
    try harness.press(KeyPress(.character("w")))
    #expect(harness.lines.first?.contains("observed 5") == true)
    #expect(log.inner == [30, 20, 0])
    #expect(log.outer == [35, 25, 5])
  }

  @Test("a late transform tracks its author's state and conditional observable reads")
  func lateTransformTracksAuthorAndRearmsObservation() throws {
    let log = LatePreferenceLog()
    let model = LatePreferenceModel()
    let harness = try RunLoopTestHarness(size: .init(width: 30, height: 8)) {
      LatePreferenceScene(log: log, replace: false, model: model)
    }
    defer { harness.shutdown() }

    try harness.press(KeyPress(.character("a")))
    #expect(harness.lines.first?.contains("observed 36") == true)
    for extra in [2, 7] {
      model.extra = extra
      #expect(harness.nextWake == harness.now)
      try harness.advance(by: .zero)
      #expect(harness.lines.first?.contains("observed \(36 + extra)") == true)
    }
    #expect(log.outer == [35, 36, 38, 43])
  }

  @Test("anchor and ordinary preference operations share the same modifier order")
  func anchorAndOrdinaryPreferenceOperations() async {
    let renderer = DefaultRenderer()
    let log = LatePreferenceLog()
    let registry = PreferenceObservationRegistry()
    var context = ResolveContext(identity: testIdentity("MixedPreferenceOperations"))
    context.draftPreferenceObservationRegistry = registry
    let frame = await renderer.renderArtifactsAsync(
      GeometryReader { _ in
        Text("writer").preference(key: OrderedTokens.self, value: ["child"])
      }
      .transformAnchorPreference(OrderedTokens.self, value: .bounds) { values, _ in
        values.append("first")
      }
      .onPreferenceChange(OrderedTokens.self) { log.tokens.append($0) }
      .anchorPreference(key: OrderedTokens.self, value: .bounds) { _ in ["replacement"] }
      .transformPreference(OrderedTokens.self) { $0.append("last") }
      .onPreferenceChange(OrderedTokens.self) { log.ordered.append($0) },
      context: context, proposal: .init(width: 30, height: 8)
    )
    _ = registry.applyChanges(since: [], committedTree: frame.resolvedTree)
    #expect(log.tokens == [["child", "first"]])
    #expect(log.ordered == [["replacement", "last"]])
    #expect(frame.resolvedTree.preferenceValues[OrderedTokens.self] == log.ordered.last)
  }

  @Test("nested readers agree with eager siblings in the completed tree and at the observer")
  func nestedPreferenceOrder() async {
    for late in [false, true] {
      let renderer = DefaultRenderer()
      let registry = PreferenceObservationRegistry()
      let log = LatePreferenceLog()
      var previous: [PreferenceObservationRegistrationSnapshot] = []
      for writes in [false, true, false] {
        registry.reset()
        var context = ResolveContext(identity: testIdentity("OrderedPreferences"))
        context.draftPreferenceObservationRegistry = registry
        let artifacts = await renderer.renderArtifactsAsync(
          VStack(spacing: 0) {
            Text("left").preference(key: OrderedTokens.self, value: ["A"])
            Group {
              if late {
                GeometryReader { _ in
                  GeometryReader { _ in
                    TokenWriter(writes: writes)
                  }
                }
              } else {
                TokenWriter(writes: writes)
              }
            }
            .onPreferenceChange(OrderedTokens.self) { log.tokens.append($0) }
            .transformPreference(OrderedTokens.self) { $0.append("T") }
            Text("right").preference(key: OrderedTokens.self, value: ["C"])
          }
          .onPreferenceChange(OrderedTokens.self) { log.ordered.append($0) }
          .preference(key: OrderedTokens.self, value: ["outside"]),
          context: context, proposal: .init(width: 30, height: 8)
        )
        let tree = artifacts.resolvedTree
        _ = registry.applyChanges(since: previous, committedTree: tree)
        previous = registry.snapshot()
        #expect(tree.preferenceValues[OrderedTokens.self] == ["outside"])
        #expect(log.ordered.last == (writes ? ["A", "B", "T", "C"] : ["A", "T", "C"]))
      }
      #expect(log.tokens == [["B"], []])
      #expect(log.ordered == [["A", "T", "C"], ["A", "B", "T", "C"], ["A", "T", "C"]])
    }
  }

  @Test("a preference tracks the reader width on resize during a transition")
  func resizeDeliversRealizedPreference() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 30, height: 8)) {
      WidthPreferenceScene()
    }
    defer { harness.shutdown() }
    #expect(harness.lines.first?.contains("observed 30") == true)
    try harness.press(KeyPress(.character("e")))
    try harness.advance(by: .milliseconds(330))
    try #require(harness.nextWake != nil)
    try harness.resize(to: .init(width: 20, height: 8))
    try harness.advance(by: .milliseconds(33))
    #expect(harness.lines.contains { $0.contains("width 20") })
    #expect(harness.lines.first?.contains("observed 20") == true)
  }

  @Test("geometry reader exposes the current terminal surface size")
  func geometryReaderExposesTerminalSurfaceSize() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 52, height: 13)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text("Geometry \(proxy.size.width)x\(proxy.size.height)")
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 52, height: 13)
    )

    #expect(artifacts.rasterSurface.lines.contains("Geometry 52x13"))
  }

  @Test("geometry reader uses a 10x10 ideal size under an unspecified proposal")
  func geometryReaderUsesTenByTenIdealSizeUnderUnspecifiedProposal() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 52, height: 13)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text("\(proxy.size.width)x\(proxy.size.height)")
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      )
    )

    #expect(artifacts.rasterSurface.lines.contains("10x10"))
  }

  @Test("geometry reader sees exact frame constraints")
  func geometryReaderSeesExactFrameConstraints() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.size == CellSize(width: 7, height: 2) ? "Y" : "N")
      }
      .frame(width: 7, height: 2),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(artifacts.rasterSurface.lines.contains("Y"))
    #expect(!artifacts.rasterSurface.lines.contains("N"))
  }

  @Test("terminalSize remains the host surface inside local geometry")
  func terminalSizeRemainsHostSurfaceInsideLocalGeometry() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        EnvironmentReader(\.terminalSize) { terminalSize in
          Text(
            "local \(proxy.size.width)x\(proxy.size.height) host "
              + "\(terminalSize.width)x\(terminalSize.height)"
          )
        }
      }
      .frame(width: 24, height: 2),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(artifacts.rasterSurface.lines.contains("local 24x2 host 40x10"))
  }

  @Test("geometry reader sees padding-reduced constraints")
  func geometryReaderSeesPaddingReducedConstraints() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 10, height: 5)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.size == CellSize(width: 6, height: 3) ? "Y" : "N")
      }
      .padding(EdgeInsets(horizontal: 2, vertical: 1)),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 10, height: 5)
    )

    #expect(artifacts.rasterSurface.lines.contains { $0.contains("Y") })
    #expect(!artifacts.rasterSurface.lines.contains { $0.contains("N") })
  }

  @Test("geometry reader sees outset border-reduced constraints")
  func geometryReaderSeesOutsetBorderReducedConstraints() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 10, height: 5)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.size == CellSize(width: 8, height: 3) ? "Y" : "N")
      }
      .border(style: .single, placement: .outset),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 10, height: 5)
    )

    #expect(artifacts.rasterSurface.lines.contains { $0.contains("Y") })
    #expect(!artifacts.rasterSurface.lines.contains { $0.contains("N") })
  }

  @Test("geometry reader sees finite flexible frame constraints")
  func geometryReaderSeesFiniteFlexibleFrameConstraints() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.size == CellSize(width: 1, height: 1) ? "Y" : "N")
      }
      .frame(
        minWidth: 1,
        idealWidth: 1,
        maxWidth: 1,
        minHeight: 1,
        idealHeight: 1,
        maxHeight: 1
      ),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(artifacts.rasterSurface.lines.contains("Y"))
    #expect(!artifacts.rasterSurface.lines.contains("N"))
  }

  @Test("geometry reader preserves unconstrained axes inside flexible frames")
  func geometryReaderPreservesUnconstrainedAxesInsideFlexibleFrames() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.size == CellSize(width: 8, height: 10) ? "Y" : "N")
      }
      .frame(maxWidth: 8),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(artifacts.rasterSurface.lines.contains("Y"))
    #expect(!artifacts.rasterSurface.lines.contains("N"))
  }

  @Test("geometry reader exposes the environment cellPixelMetrics")
  func geometryReaderExposesCellPixelMetrics() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)
    environmentValues.cellPixelMetrics = CellPixelMetrics(
      width: 10, height: 20, source: .reported
    )

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text("Aspect \(Int(proxy.cellPixelMetrics.aspectRatio * 10))")
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      )
    )

    // aspectRatio = 20/10 = 2.0; 2.0 * 10 = 20
    #expect(artifacts.rasterSurface.lines.contains("Aspect 20"))
  }

  @Test("geometry reader exposes .estimated when environment is default")
  func geometryReaderDefaultMetrics() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      GeometryReader { proxy in
        Text(proxy.cellPixelMetrics.source == .estimated ? "est" : "rep")
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      )
    )

    #expect(artifacts.rasterSurface.lines.contains("est"))
  }

  @Test("geometry reader sees custom Layout placement proposal instead of measurement proposal")
  func geometryReaderSeesCustomLayoutPlacementProposal() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      DivergentProposalLayout {
        GeometryReader { proxy in
          Text(proxy.size == CellSize(width: 9, height: 3) ? "Y" : "N")
        }
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(artifacts.rasterSurface.lines.contains { $0.contains("Y") })
    #expect(!artifacts.rasterSurface.lines.contains { $0.contains("N") })
  }

  @Test("repeated measurement does not realize geometry reader content repeatedly")
  func repeatedMeasurementDoesNotRealizeGeometryReaderContentRepeatedly() {
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 40, height: 10)
    var realizationCount = 0

    let artifacts = DefaultRenderer(liveGraphs: .mainActor).render(
      RepeatedMeasurementLayout {
        GeometryReader { proxy in
          countedGeometryText(
            "\(proxy.size.width)x\(proxy.size.height)",
            count: &realizationCount
          )
        }
      },
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues
      ),
      proposal: .init(width: 40, height: 10)
    )

    #expect(realizationCount == 1)
    #expect(artifacts.diagnostics.work.layoutDependentRealizations == 1)
    #expect(artifacts.rasterSurface.lines.contains { $0.contains("12x4") })
  }

  @Test("state inside geometry reader content persists across resize")
  func stateInsideGeometryReaderContentPersistsAcrossResize() throws {
    let renderer = DefaultRenderer(liveGraphs: .mainActor)
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = CellSize(width: 20, height: 6)
    let firstActionRegistry = ActionRegistry()
    let identity = testIdentity("GeometryState")

    let first = renderer.render(
      GeometryReaderStatefulCounter(),
      context: ResolveContext(
        identity: identity,
        environmentValues: environmentValues,
        draftActionRegistry: firstActionRegistry,
        applyEnvironmentValues: true
      ),
      proposal: .init(width: 20, height: 6)
    )
    let actionIdentity = try #require(first.semanticSnapshot.focusRegions.first?.identity)
    #expect(firstActionRegistry.dispatch(identity: actionIdentity))

    environmentValues.terminalSize = CellSize(width: 30, height: 6)
    let updated = renderer.render(
      GeometryReaderStatefulCounter(),
      context: ResolveContext(
        identity: identity,
        environmentValues: environmentValues,
        draftActionRegistry: ActionRegistry(),
        applyEnvironmentValues: true
      ),
      proposal: .init(width: 30, height: 6)
    )

    #expect(updated.rasterSurface.lines.contains { $0.contains("Count 1") })
    #expect(updated.rasterSurface.lines.contains { $0.contains("Size 30x6") })
  }

  @Test("geometry reader content pumps autonomous task state frames")
  func geometryReaderContentPumpsAutonomousTaskStateFrames() async throws {
    let terminalSize = CellSize(width: 30, height: 4)
    let rootIdentity = testIdentity("GeometryReaderAutonomousTask", "Root")
    let conditionSignal = MainActorConditionSignal()
    let taskRecorder = GeometryReaderAutonomousTaskRecorder(
      conditionSignal: conditionSignal
    )
    let terminal = GeometryReaderAutonomousTaskTerminalHost(
      surfaceSize: terminalSize,
      conditionSignal: conditionSignal
    )
    let runLoop = RunLoop(
      rootIdentity: rootIdentity,
      host: terminal,
      terminalInputReader: GeometryReaderAutonomousTaskQuitInputReader(
        conditionSignal: conditionSignal,
        timeoutNanoseconds: 200_000_000_000
      ) {
        // The fix under test wires the GeometryReader-hosted `.task` to a live
        // view node so it runs and its @State mutations drive presented frames.
        // The structural proof is one autonomous frame beyond the initial
        // render — i.e. >= 2 distinct counter values. The quit fires on that
        // signal, so the test is bounded by the event, not the wall clock.
        // Requiring *more* distinct frames would race the autonomous task's
        // 20 ms cadence against cross-suite MainActor contention under
        // full-suite parallel load, which starved the task to 2–3 ticks in 20 s
        // on CI and made the old `>= 3` assertion flaky. The watchdog is only a
        // backstop for the real regression (task never pumps), generously sized
        // so the signal path always wins first under load.
        terminal.distinctCountValues.count >= 2
          || taskRecorder.tickCount >= 20
      },
      signalReader: nil,
      scheduler: FrameScheduler(),
      sceneStateStore: SceneStateStore(
        initialState: 0,
        invalidationIdentities: [rootIdentity]
      ),
      focusTracker: FocusTracker(
        invalidationIdentities: [rootIdentity]
      ),
      proposal: .init(width: terminalSize.width, height: terminalSize.height)
    ) { _, _ in
      GeometryReaderAutonomousTaskProbe(taskRecorder: taskRecorder)
    }

    let result = try await runLoop.run()

    #expect(result.exitReason == .userExit(KeyPress(.character("c"), modifiers: .ctrl)))
    #expect(
      terminal.distinctCountValues.count >= 2,
      """
      GeometryReader-hosted autonomous .task should drive at least one state \
      frame beyond the initial render (regression: the hosted task is not wired \
      to a live node and never pumps, leaving a single initial frame); \
      values=\(terminal.distinctCountValues) \
      presents=\(terminal.presentCount) taskTicks=\(taskRecorder.tickCount)
      """
    )
  }
}

private struct DivergentProposalLayout: Layout {
  func sizeThatFits(
    proposal _: ProposedViewSize,
    subviews: LayoutSubviews,
    cache _: inout Void
  ) -> LayoutSize {
    _ = subviews.first?.sizeThatFits(.init(width: 4, height: 1))
    return LayoutSize(width: 9, height: 3)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal _: ProposedViewSize,
    subviews: LayoutSubviews,
    cache _: inout Void
  ) {
    subviews.first?.place(
      at: bounds.origin,
      proposal: .init(width: 9, height: 3)
    )
  }
}

@MainActor
private func countedGeometryText(
  _ text: String,
  count: inout Int
) -> Text {
  count += 1
  return Text(text)
}

private struct RepeatedMeasurementLayout: Layout {
  func sizeThatFits(
    proposal _: ProposedViewSize,
    subviews: LayoutSubviews,
    cache _: inout Void
  ) -> LayoutSize {
    _ = subviews.first?.sizeThatFits(.init(width: 4, height: 1))
    _ = subviews.first?.sizeThatFits(.init(width: 8, height: 2))
    return LayoutSize(width: 12, height: 4)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal _: ProposedViewSize,
    subviews: LayoutSubviews,
    cache _: inout Void
  ) {
    subviews.first?.place(
      at: bounds.origin,
      proposal: .init(width: 12, height: 4)
    )
  }
}

private struct GeometryReaderStatefulCounter: View {
  var body: some View {
    GeometryReader { proxy in
      VStack(alignment: .leading, spacing: 0) {
        Text("Size \(proxy.size.width)x\(proxy.size.height)")
        GeometryCounterBody()
      }
    }
  }
}

private struct GeometryCounterBody: View {
  @State private var count = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Count \(count)")
      Button(
        "Increment",
        action: {
          count += 1
        })
    }
  }
}

@MainActor
private struct GeometryReaderAutonomousTaskProbe: @MainActor View {
  let taskRecorder: GeometryReaderAutonomousTaskRecorder
  @State private var count = 0

  var body: some View {
    GeometryReader { proxy in
      Text("count=\(count) size=\(proxy.size.width)x\(proxy.size.height)")
        .task(
          id: GeometryReaderAutonomousTaskBounds(
            width: proxy.size.width,
            height: proxy.size.height
          )
        ) {
          while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000)
            taskRecorder.recordTick()
            count += 1
          }
        }
    }
  }
}

private struct GeometryReaderAutonomousTaskBounds: Equatable, Sendable {
  var width: Int
  var height: Int
}

@MainActor
private final class GeometryReaderAutonomousTaskRecorder {
  private let conditionSignal: MainActorConditionSignal
  private(set) var tickCount = 0

  init(conditionSignal: MainActorConditionSignal) {
    self.conditionSignal = conditionSignal
  }

  func recordTick() {
    tickCount += 1
    conditionSignal.notify()
  }
}

private final class GeometryReaderAutonomousTaskTerminalHost: TerminalHost {
  let surfaceSize: CellSize
  let capabilityProfile: TerminalCapabilityProfile = .previewUnicode
  let appearance: TerminalAppearance = .fallback
  let conditionSignal: MainActorConditionSignal
  private(set) var presentCount = 0
  private(set) var distinctCountValues: [Int] = []

  init(
    surfaceSize: CellSize,
    conditionSignal: MainActorConditionSignal
  ) {
    self.surfaceSize = surfaceSize
    self.conditionSignal = conditionSignal
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}

  @discardableResult
  func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
    presentCount += 1
    if let count = Self.counterValue(in: surface),
      !distinctCountValues.contains(count)
    {
      distinctCountValues.append(count)
    }
    let conditionSignal = conditionSignal
    MainActor.assumeIsolated {
      conditionSignal.notify()
    }
    return .init(
      bytesWritten: 0,
      linesTouched: surface.size.height,
      cellsChanged: surface.size.width * surface.size.height,
      strategy: .fullRepaint
    )
  }

  func writeInvalidatingBaseline(_: String) throws {}

  private static func counterValue(in surface: RasterSurface) -> Int? {
    for line in surface.lines {
      guard let range = line.range(of: "count=") else {
        continue
      }
      let digits = line[range.upperBound...].prefix { $0.isNumber }
      return Int(digits)
    }
    return nil
  }
}

private final class GeometryReaderAutonomousTaskQuitInputReader: TerminalInputReading {
  private let conditionSignal: MainActorConditionSignal
  private let timeoutNanoseconds: UInt64
  private let shouldQuit: @MainActor () -> Bool

  init(
    conditionSignal: MainActorConditionSignal,
    timeoutNanoseconds: UInt64,
    shouldQuit: @escaping @MainActor () -> Bool
  ) {
    self.conditionSignal = conditionSignal
    self.timeoutNanoseconds = timeoutNanoseconds
    self.shouldQuit = shouldQuit
  }

  func inputEvents() -> AsyncStream<InputEvent> {
    AsyncStream { continuation in
      let gate = GeometryReaderAutonomousTaskQuitGate()
      let conditionSignal = conditionSignal
      let shouldQuit = shouldQuit
      let timeoutNanoseconds = timeoutNanoseconds
      let waitTask = Task { @MainActor in
        await conditionSignal.wait(until: shouldQuit)
        gate.finish(continuation)
      }
      let timeoutTask = Task {
        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
        await gate.finish(continuation)
      }

      continuation.onTermination = { _ in
        waitTask.cancel()
        timeoutTask.cancel()
      }
    }
  }
}

@MainActor
private final class GeometryReaderAutonomousTaskQuitGate {
  private var didFinish = false

  func finish(_ continuation: AsyncStream<InputEvent>.Continuation) {
    guard !didFinish else {
      return
    }
    didFinish = true
    continuation.yield(.key(KeyPress(.character("c"), modifiers: .ctrl)))
    continuation.finish()
  }
}

private enum RealizedWidthPreference: PreferenceKey {
  static let defaultValue = 0
  static func reduce(value: inout Int, nextValue: () -> Int) { value = nextValue() }
}

@MainActor
private struct WidthPreferenceScene: @MainActor View {
  @State private var measured = 0
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("observed \(measured)").focusable().onKeyPress(.character("e")) { _ in
        withAnimation(.linear(duration: .milliseconds(800))) { expanded.toggle() }
        return .handled
      }
      GeometryReader { proxy in
        Text("width \(proxy.size.width)").preference(
          key: RealizedWidthPreference.self,
          value: proxy.size.width)
      }.frame(height: 1)
      if expanded { Text("extra").transition(.move(edge: .leading)) }
    }
    .onPreferenceChange(RealizedWidthPreference.self) { measured = $0 }
  }
}

private enum LateWidth: PreferenceKey {
  static let defaultValue = 0
  static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
}

private enum OrderedTokens: PreferenceKey {
  static let defaultValue: [String] = []
  static func reduce(value: inout [String], nextValue: () -> [String]) {
    value.append(contentsOf: nextValue())
  }
}

private struct TokenWriter: View {
  let writes: Bool

  var body: some View {
    if writes {
      Text("middle").preference(key: OrderedTokens.self, value: ["B"])
    } else {
      Text("middle")
    }
  }
}

@MainActor
private final class LatePreferenceLog {
  var inner: [Int] = []
  var outer: [Int] = []
  var tokens: [[String]] = []
  var ordered: [[String]] = []
}

@MainActor
@Observable
private final class LatePreferenceModel {
  var extra = 0
}

@MainActor
private struct LatePreferenceScene: @MainActor View {
  let log: LatePreferenceLog
  let replace: Bool
  var model: LatePreferenceModel?
  @State private var writes = true
  @State private var measured = 0
  @State private var offset = 5

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("observed \(measured)").focusable()
        .onKeyPress(.character("w")) { _ in
          writes.toggle()
          return .handled
        }
        .onKeyPress(.character("a")) { _ in
          offset += 1
          return .handled
        }
      Group {
        if replace {
          reader.preference(key: LateWidth.self, value: 77)
        } else {
          reader.transformPreference(LateWidth.self) { value in
            if value > 0 { value += model?.extra ?? 0 }
            value += offset
          }
        }
      }
      .onPreferenceChange(LateWidth.self) { value in
        log.outer.append(value)
        measured = value
      }
    }
  }

  private var reader: some View {
    GeometryReader { proxy in
      if writes {
        Text("child").preference(key: LateWidth.self, value: proxy.size.width)
      } else {
        Text("no writer")
      }
    }
    .onPreferenceChange(LateWidth.self) { log.inner.append($0) }
  }
}

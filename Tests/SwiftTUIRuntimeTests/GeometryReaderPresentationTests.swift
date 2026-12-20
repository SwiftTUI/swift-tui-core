@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct GeometryReaderPresentationTests {
  @Test func nestedLateSheetBecomesActiveWithoutAnotherInput() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("NestedGeometry"), size: .init(width: 65, height: 16)
    ) { NestedGeometryPresentationFixture() }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    var frames = 0
    _ = loop.handleKeyPress(.init(.return))
    try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
    if !harness.frame.contains("Nested") {
      try #require(loop.scheduler.hasPendingFrame(at: .now()))
      try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
    }
    try #require(harness.frame.contains("Nested"))
    _ = try harness.pressKey(.init(.escape))
    #expect(harness.frame.contains("Parent"))
    #expect(!harness.frame.contains("Nested"))
    _ = try harness.pressKey(.init(.escape))
    #expect(!harness.frame.contains("Parent"))
  }

  @Test(arguments: [false, true])
  func rejectedLayoutCannotPublishOrLoseTheNextPresentation(palette: Bool) async throws {
    let probe = GeometryPresentationProbe()
    let root = testIdentity("RejectedGeometry")
    let harness = try StressRuntimeHarness(
      rootIdentity: root, size: .init(width: 65, height: 16)
    ) {
      GeometryPresentationFixture(inside: true, palette: palette, probe: probe)
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    var frames = 0
    for opening in [true, false] {
      _ = loop.handleKeyPress(KeyPress(opening ? .character("o") : .escape))
      let draft = loop.renderer.prepareFrameHeadForCancellationTesting(
        loop.viewBuilder(
          (
            state: loop.sceneStateStore.state,
            focusedIdentity: loop.focusTracker.currentFocusIdentity
          )
        ),
        context: loop.resolveContext(
          for: .init(
            causes: [.invalidation], invalidatedIdentities: [root], signalNames: [],
            externalReasons: [], triggeredDeadline: nil, nextDeadline: nil)),
        proposal: loop.proposal())
      _ = await loop.renderer.previewCompletedFrameCandidateForTesting(draft)
      loop.renderer.abortPreparedFrameHeadForCancellationTesting(draft)
      #expect(harness.frame.contains("Shown") != opening)
      #expect((loop.routingSemanticSnapshot.activeModalScopePath != nil) != opening)
      #expect(probe.dismissals == 0)

      let before = frames
      _ = try await loop.renderPendingFramesAsync(acquiredFrames: &frames, drainPolicy: .signalExit)
      #expect(frames == before + 1)
      #expect(harness.frame.contains("Shown") == opening)
      #expect((loop.routingSemanticSnapshot.activeModalScopePath != nil) == opening)
      #expect(probe.dismissals == (opening ? 0 : 1))
    }
  }

  @Test func unchangedDeclarationsNeedOneRenderPass() throws {
    let probe = GeometryPresentationProbe()
    let root = testIdentity("StableGeometry")
    let harness = try StressRuntimeHarness(
      rootIdentity: root, size: .init(width: 65, height: 16)
    ) {
      let _ = probe.recordPass()
      GeometryPresentationFixture(inside: true, palette: false, probe: probe)
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    var frames = 0
    for opening in [false, true] {
      if opening {
        _ = try harness.pressKey(.init(.character("o")))
      }
      let before = probe.passes
      loop.scheduler.requestInvalidation(of: [root])
      try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
      #expect(harness.frame.contains("Shown") == opening)
      #expect(probe.passes - before == 1)
    }
  }

  @Test(arguments: [false, true])
  func itemReplacementChangesSelectionAndLifecycleOnTheFirstFrame(inside: Bool) throws {
    let probe = GeometryPresentationProbe()
    let root = testIdentity("GeometryItem")
    let harness = try StressRuntimeHarness(
      rootIdentity: root, size: .init(width: 65, height: 16)
    ) {
      let _ = probe.recordPass()
      GeometryItemFixture(inside: inside, probe: probe)
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    var frames = 0
    for index in 1...3 {
      if index == 1 {
        _ = loop.handleKeyPress(.init(.return))
      } else {
        probe.replace?(GeometryItem(id: index))
      }
      try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
      try #require(harness.frame.contains("Item \(index) v0"))
      // Updates within one selection must refresh the payload without
      // retiring and remounting its content.
      if index == 1 {
        for version in 1...2 {
          probe.replace?(GeometryItem(id: index, version: version))
          try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
          #expect(harness.frame.contains("Item \(index) v\(version)"))
          let before = probe.passes
          loop.scheduler.requestInvalidation(of: [root])
          try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
          #expect(probe.passes - before == 1)
        }
      }
      #expect(probe.appearances == index)
      #expect(probe.disappearances == index - 1)
      #expect(probe.dismissals == index - 1)
    }
    _ = try harness.pressKey(.init(.escape))
    #expect(!harness.frame.contains("Item"))
    #expect(probe.disappearances == 3)
    #expect(probe.dismissals == 3)
  }

  @Test(arguments: [false, true], [false, true])
  func presentsAndDismissesOnTheTriggeringFrame(inside: Bool, palette: Bool) throws {
    let probe = GeometryPresentationProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("GeometryPresentation"), size: .init(width: 65, height: 16)
    ) {
      GeometryPresentationFixture(inside: inside, palette: palette, probe: probe)
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    let opener = try #require(loop.focusTracker.currentFocusIdentity)
    var frames = 0

    func trigger(_ key: Key? = nil) throws -> String {
      if let key {
        #expect(loop.handleKeyPress(KeyPress(key)) == nil)
      }
      let before = frames
      // The single-acquisition policy prevents a queued follow-up from
      // concealing a stale first frame.
      try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
      #expect(frames == before + 1)
      return harness.frame
    }

    for cycle in 1...2 {
      let frame = try trigger(.character("o"))
      try #require(frame.contains("Shown"))
      #expect(loop.routingSemanticSnapshot.activeModalScopePath != nil)
      #expect(probe.dismissals == cycle - 1)
      _ = try harness.pressKey(KeyPress(.character("n")))
      #expect(harness.frame.contains("Shown"))
      let closed: String
      if cycle == 1 {
        probe.close?()
        closed = try trigger()
      } else {
        closed = try trigger(.escape)
      }
      #expect(!closed.contains("Shown"))
      #expect(loop.routingSemanticSnapshot.activeModalScopePath == nil)
      #expect(loop.focusTracker.currentFocusIdentity == opener)
      #expect(probe.dismissals == cycle)
      _ = try harness.render()
      #expect(probe.dismissals == cycle)
    }
  }
}

private struct NestedGeometryPresentationFixture: View {
  @State private var outer = false
  @State private var inner = true

  var body: some View {
    GeometryReader { _ in
      Button("Open") { outer = true }
        .sheet(isPresented: $outer) {
          GeometryReader { _ in
            Text("Parent")
              .sheet(isPresented: $inner) { Text("Nested") }
          }
          .frame(width: 24, height: 5)
        }
    }
  }
}

@MainActor
private final class GeometryPresentationProbe {
  var close: (() -> Void)?
  var replace: ((GeometryItem) -> Void)?
  var passes = 0
  var appearances = 0
  var disappearances = 0
  var dismissals = 0

  func recordPass() { passes += 1 }
  func recordDismissal() { dismissals += 1 }
}

private struct GeometryItem: Identifiable, Sendable {
  let id: Int
  var version = 0
}

private struct GeometryItemFixture: View {
  let inside: Bool
  let probe: GeometryPresentationProbe
  @State private var item: GeometryItem?

  @ViewBuilder var body: some View {
    if inside {
      GeometryReader { _ in presenting(trigger) }
    } else {
      presenting(GeometryReader { _ in trigger })
    }
  }

  private var trigger: some View {
    Button("Open") {
      probe.replace = { item = $0 }
      item = GeometryItem(id: 1)
    }
  }

  private func presenting<Content: View>(_ content: Content) -> some View {
    content.sheet(item: $item, onDismiss: probe.recordDismissal) { current in
      Text("Item \(current.id) v\(current.version)")
        .onAppear { probe.appearances += 1 }
        .onDisappear { probe.disappearances += 1 }
    }
  }
}

private struct GeometryPresentationFixture: View {
  let inside: Bool
  let palette: Bool
  let probe: GeometryPresentationProbe
  @State private var presented = false

  @ViewBuilder var body: some View {
    if inside {
      GeometryReader { _ in presenting(trigger) }
    } else {
      presenting(GeometryReader { _ in trigger })
    }
  }

  private var trigger: some View {
    Text("Trigger").focusable().onKeyPress(.character("o")) { _ in
      probe.close = { presented = false }
      presented = true
      return .handled
    }
    .paletteCommand(name: "Shown", action: {})
  }

  @ViewBuilder
  private func presenting<Content: View>(_ content: Content) -> some View {
    if palette {
      content.paletteSheet("Commands", isPresented: $presented, onDismiss: probe.recordDismissal)
    } else {
      content.sheet(isPresented: $presented, onDismiss: probe.recordDismissal) {
        Button("Shown") {}
      }
    }
  }
}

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
      await rejectFrame(in: loop, invalidated: [root])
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

  private func rejectFrame<Content: View>(
    in loop: SwiftTUIRuntime.RunLoop<Int, Content>, invalidated: Set<Identity>
  ) async {
    let draft = loop.renderer.prepareFrameHeadForCancellationTesting(
      loop.viewBuilder(
        (
          state: loop.sceneStateStore.state,
          focusedIdentity: loop.focusTracker.currentFocusIdentity
        )
      ),
      context: loop.resolveContext(
        for: .init(
          causes: [.invalidation], invalidatedIdentities: invalidated, signalNames: [],
          externalReasons: [], triggeredDeadline: nil, nextDeadline: nil)),
      proposal: loop.proposal())
    _ = await loop.renderer.previewCompletedFrameCandidateForTesting(draft)
    loop.renderer.abortPreparedFrameHeadForCancellationTesting(draft)
  }

  @Test func rejectedItemUpdateAndPresenterRemovalPreserveTheCommittedSheet() async throws {
    let probe = GeometryPresentationProbe()
    let root = testIdentity("RejectedGeometryItem")
    let harness = try StressRuntimeHarness(
      rootIdentity: root, size: .init(width: 65, height: 16)
    ) {
      if probe.showPresenter {
        BoundGeometryItemFixture(source: .custom, probe: probe)
      } else {
        Text("Removed")
      }
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    _ = try harness.pressKey(.init(.return))
    try #require(harness.frame.contains("Item 1 v0"))
    let replace = try #require(probe.replace)
    replace(GeometryItem(id: 1, version: 1))
    await rejectFrame(in: loop, invalidated: loop.schedulerPendingInvalidations())
    #expect(harness.frame.contains("Item 1 v0"))
    #expect(probe.dismissals == 0)

    var frames = 0
    try await loop.renderPendingFramesAsync(acquiredFrames: &frames, drainPolicy: .signalExit)
    #expect(frames == 1)
    try #require(harness.frame.contains("Item 1 v1"))
    #expect(probe.appearances == 1)
    probe.showPresenter = false
    loop.scheduler.requestInvalidation(of: [root])
    await rejectFrame(in: loop, invalidated: [root])
    #expect(harness.frame.contains("Item 1 v1"))
    #expect(probe.disappearances == 0)
    #expect(probe.dismissals == 0)

    try await loop.renderPendingFramesAsync(acquiredFrames: &frames, drainPolicy: .signalExit)
    #expect(frames == 2)
    #expect(harness.frame.contains("Removed"))
    #expect(!harness.frame.contains("Item"))
    #expect(loop.routingSemanticSnapshot.activeModalScopePath == nil)
    #expect(probe.disappearances == 1)
    #expect(probe.dismissals == 1)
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

  @Test(arguments: GeometryItemBinding.allCases, [false, true])
  func sameIDUpdatesRefreshTheMountedSheetOnTheFirstFrame(
    source: GeometryItemBinding, asyncDriver: Bool
  ) async throws {
    let probe = GeometryPresentationProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("GeometryItemBinding"), size: .init(width: 65, height: 16)
    ) {
      let _ = probe.recordPass()
      BoundGeometryItemFixture(source: source, probe: probe)
    }
    defer { harness.shutdown() }
    let loop = harness.runLoop
    loop.renderMode = asyncDriver ? .async : .sync

    // Keep the same layout and acquire only the write's frame. A forced
    // root invalidation or a later frame could mask a stale payload.
    func acquire() async throws {
      var frames = 0
      if asyncDriver {
        try await loop.renderPendingFramesAsync(acquiredFrames: &frames, drainPolicy: .signalExit)
      } else {
        try loop.renderPendingFramesSync(acquiredFrames: &frames, drainPolicy: .signalExit)
      }
      try #require(frames == 1)
    }

    #expect(probe.builds.isEmpty)
    _ = loop.handleKeyPress(.init(.return))
    try await acquire()
    try #require(harness.frame.contains("Item 1 v0 local 0"))
    let local = try #require(probe.localCount)
    let replace = try #require(probe.replace)
    local.wrappedValue += 1
    try await acquire()
    try #require(harness.frame.contains("Item 1 v0 local 1"))

    for version in 1...2 {
      probe.builds.removeAll()
      let before = probe.passes
      replace(GeometryItem(id: 1, version: version))
      let pending = loop.schedulerPendingInvalidations()
      try await acquire()
      #expect(harness.frame.contains("Item 1 v\(version) local 1"), "\(harness.frame)")
      #expect(probe.passes - before == 1)
      #expect(!loop.scheduler.hasPendingFrame(at: .now()))
      // The surface builds once and owns the dependency on the next write.
      try #require(probe.builds.count == 1)
      let reader = try #require(probe.builds.first?.reader)
      #expect(pending.contains(reader))
      #expect(
        PresentationOverlayEntryIdentityScheme.isEntryIdentity(
          reader, portalRootIdentity: presentationPortalIdentity(for: loop.rootIdentity),
          entryRootOnly: false))
    }
    if source == .projected {
      // The same state slot also backs this independent member. Its
      // write wakes the trigger but must not force another resolve.
      let sibling = try #require(probe.sibling)
      let before = probe.passes
      sibling.wrappedValue += 1
      try await acquire()
      #expect(probe.passes - before == 1)
      #expect(harness.frame.contains("Item 1 v2 local 1"))
    }
    local.wrappedValue += 1
    try await acquire()
    #expect(harness.frame.contains("Item 1 v2 local 2"))
    #expect(probe.appearances == 1)
    #expect(probe.disappearances == 0)
    #expect(probe.dismissals == 0)

    // During replacement the first pass can still visit the outgoing sheet.
    // It must never build the new selection under the old attachment.
    let outgoing = try #require(probe.builds.last?.reader)
    probe.builds.removeAll()
    replace(GeometryItem(id: 2))
    try await acquire()
    #expect(harness.frame.contains("Item 2 v0 local 0"))
    #expect(!probe.builds.contains { $0.reader == outgoing && $0.id == 2 })
    #expect(probe.appearances == 2)
    #expect(probe.disappearances == 1)
    #expect(probe.dismissals == 1)
    _ = loop.handleKeyPress(.init(.escape))
    try await acquire()
    #expect(!harness.frame.contains("Item"))
    #expect(probe.disappearances == 2)
    #expect(probe.dismissals == 2)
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
  var showPresenter = true
  var builds: [(id: Int, reader: Identity?)] = []
  var localCount: Binding<Int>?
  var sibling: Binding<Int>?
  var passes = 0
  var appearances = 0
  var disappearances = 0
  var dismissals = 0

  func recordBuild(id: Int, presenterIsPresented: Bool) {
    #expect(!presenterIsPresented)
    builds.append((id, ViewNodeContext.current?.identity))
  }

  func recordPass() { passes += 1 }
  func recordDismissal() { dismissals += 1 }
}

private struct GeometryItem: Identifiable, Sendable {
  let id: Int
  var version = 0
}

enum GeometryItemBinding: CaseIterable, Sendable {
  case projected, custom, forwarded
}

@MainActor
private struct BoundGeometryItemFixture: @MainActor View {
  private struct Model {
    var item: GeometryItem?
    var sibling = 0
  }

  let source: GeometryItemBinding
  let probe: GeometryPresentationProbe
  @Environment(\.isPresented) private var isPresented
  @State private var model = Model()
  @State private var item: GeometryItem?

  private var selection: Binding<GeometryItem?> {
    switch source {
    case .projected:
      return $model.item
    case .custom:
      return Binding(get: { item }, set: { item = $0 })
    case .forwarded:
      let original = $item
      return Binding(get: { original.wrappedValue }, set: { original.wrappedValue = $0 })
    }
  }

  var body: some View {
    GeometryReader { _ in
      let binding = selection
      Button("Open") {
        probe.replace = { binding.wrappedValue = $0 }
        probe.sibling = $model.sibling
        binding.wrappedValue = GeometryItem(id: 1)
      }
      .sheet(item: binding, onDismiss: probe.recordDismissal) { current in
        let _ = probe.recordBuild(id: current.id, presenterIsPresented: isPresented)
        GeometryItemSheet(item: current, probe: probe)
      }
    }
  }
}

@MainActor
private struct GeometryItemSheet: @MainActor View {
  let item: GeometryItem
  let probe: GeometryPresentationProbe
  @State private var count = 0

  var body: some View {
    Text("Item \(item.id) v\(item.version) local \(count)")
      .onAppear {
        probe.localCount = $count
        probe.appearances += 1
      }
      .onDisappear { probe.disappearances += 1 }
  }
}

@MainActor
private struct GeometryItemFixture: @MainActor View {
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

@MainActor
private struct GeometryPresentationFixture: @MainActor View {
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

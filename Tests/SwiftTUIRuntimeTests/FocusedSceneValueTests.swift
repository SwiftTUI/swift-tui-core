@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FocusedSceneValueTests {
  @Test func sceneDefaultsAndNearestPublisherFollowTheActiveFocus() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("scene-selection"), size: .init(width: 48, height: 10)
    ) {
      VStack {
        SceneValueReadout()
        Button("One") {}.focusedValue(\.probeDocument, "first")
          .focusedSceneValue(\.probeOwner, "A")
        Button("Two") {}.focusedValue(\.probeDocument, "second")
          .focusedSceneValue(\.probeOwner, "B")
        Button("Outside") {}
        Text("Publisher").focusedSceneValue(\.probeDocument, "scene")
      }
    }
    defer { h.shutdown() }
    try h.focusText("One")
    #expect(h.frame.contains("value=first/A"))
    _ = h.runLoop.handleKeyPress(.init(.tab))
    #expect(h.runLoop.effectiveFocusedValues().probeDocument == "second")
    try h.render()
    #expect(h.frame.contains("value=second/A"))
    try h.focusText("Outside")
    #expect(h.frame.contains("value=scene/A"))
    _ = h.runLoop.focusTracker.clearFocus()
    try h.render()
    #expect(h.runLoop.currentFocusedValues.probeDocument == "scene")
    #expect(h.runLoop.currentFocusedValues.probeOwner == "A")
  }

  @Test func customPaddingKeepsFocusedCommandsAndExpandsTheDropTarget() throws {
    let probe = StagedPublication()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("padded-card"), size: .init(width: 40, height: 12),
      keyCommands: { values in
        if let document = values.probeDocument, let owner = values.probeOwner {
          KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
            probe.calls.append("\(owner)-\(document)")
          }
        }
      },
      content: {
        VStack {
          Text("Editor").focusable()
            .focusedValue(\.probeDocument, "document")
            .modifier(ProbeCardPadding())
            .focusedValue(\.probeOwner, "card")
            .dropDestination { _ in
              probe.calls.append("drop")
              return true
            }
          Text("Outside").focusable()
        }
      }
    )
    defer { h.shutdown() }
    try h.focusText("Editor")
    try h.pressKey(.init(.character("s"), modifiers: .ctrl))
    #expect(probe.calls == ["card-document"])
    try h.focusText("Outside")
    try h.pressKey(.init(.character("s"), modifiers: .ctrl))
    #expect(probe.calls == ["card-document"])

    let editor = try #require(h.point(forText: "Editor"))
    let paths = [DroppedPath("/tmp/example")]
    let padding = Point(x: editor.x, y: editor.y - 2)
    let beyond = Point(x: editor.x, y: editor.y - 3)
    let hit = h.runLoop.handleDrop(paths: paths, context: .init(location: padding))
    let miss = h.runLoop.handleDrop(paths: paths, context: .init(location: beyond))
    #expect(hit)
    #expect(!miss)
    #expect(probe.calls == ["card-document", "drop"])
  }

  @Test func unmountedAndCoveredPublishersAreExcluded() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("scene-modal"), size: .init(width: 72, height: 20)
    ) { SceneValuePresentation() }
    defer { h.shutdown() }
    #expect(h.runLoop.currentFocusedValues.probeOwner == "background")
    try h.clickText("Open")
    try #require(h.frame.contains("Modal content"))
    #expect(h.runLoop.currentFocusedValues.probeDocument == "modal")
    #expect(h.runLoop.currentFocusedValues.probeOwner == nil)
    try h.pressKey(.init(.escape))
    #expect(h.runLoop.currentFocusedValues.probeDocument == "scene")
    #expect(h.runLoop.currentFocusedValues.probeOwner == "background")
    try h.clickText("Remove")
    #expect(h.runLoop.currentFocusedValues.probeOwner == nil)
  }

  @Test func unrelatedActionAggregateLeavesFocusedReadersIdleAndDispatchesLatestOwner() throws {
    let probe = StagedPublication()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("aggregate-actions"), size: .init(width: 60, height: 18),
      keyCommands: fixtureCommands
    ) {
      AggregateActionPublisher(probe: probe)
    }
    defer { h.shutdown() }
    try #require(!h.runLoop.scheduler.hasPendingFrame(at: .now()))

    try h.focusText("First")
    #expect(h.frame.contains("selected=first:0"))
    for revision in 1...3 {
      try h.pressKey(.init(.character("r"), modifiers: .ctrl))
      #expect(h.frame.contains("selected=first:\(revision)"))
      #expect(h.frame.contains("revision=\(revision)"))
      #expect(!h.runLoop.scheduler.hasPendingFrame(at: .now()))
    }
    try h.focusText("Second")
    #expect(h.frame.contains("selected=second:10"))
    try h.pressKey(.init(.character("r"), modifiers: .ctrl))
    #expect(h.frame.contains("selected=second:11"))
    #expect(probe.calls == ["0", "1", "2", "3"])
    try h.focusText("First")
    #expect(h.frame.contains("selected=first:3"))
    try h.focusText("Open")
    #expect(h.frame.contains("selected=-:-1"))

    try h.clickText("Open")
    try #require(h.frame.contains("value=modal/-"))
    try h.pressKey(.init(.character("r"), modifiers: .ctrl))
    #expect(probe.calls.count == 4)
    try h.pressKey(.init(.escape))
    try h.focusText("Second")
    #expect(h.frame.contains("selected=second:11"))
    try h.pressKey(.init(.character("r"), modifiers: .ctrl))
    #expect(probe.calls.last == "4")
    #expect(!h.runLoop.scheduler.hasPendingFrame(at: .now()))
  }

  @Test func actionRetainsOwnerAndEnvironmentWithoutPerpetualReaderInvalidation() throws {
    let first = try StressRuntimeHarness(
      rootIdentity: testIdentity("owner"), size: .init(width: 50, height: 9)
    ) { SceneActionPublisher().environment(\.probeLabel, "first") }
    defer { first.shutdown() }
    let second = try StressRuntimeHarness(
      rootIdentity: testIdentity("owner"), size: .init(width: 50, height: 9)
    ) { SceneActionPublisher().environment(\.probeLabel, "second") }
    defer { second.shutdown() }
    for turn in 1...3 {
      let values = first.runLoop.effectiveFocusedValues()
      let action = try #require(values.probeAction)
      withSceneCommandFocusedValues(values) { action() }
      try first.render()
      #expect(first.frame.contains("first-\(turn)"))
      #expect(first.frame.contains("target=true"))
      #expect(second.frame.contains("initial"))
      #expect(!first.runLoop.scheduler.hasPendingFrame(at: .now()))
    }
  }

  @Test func geometryReaderPublishesOnTheFirstFrameAndAfterAResize() throws {
    let probe = StagedPublication()
    let h = try RunLoopTestHarness(
      size: .init(width: 80, height: 28),
      keyCommands: { values in
        if let run = values.probeAction {
          KeyCommand("Open", key: .character("k"), modifiers: .ctrl, action: run)
        }
      },
      content: { GeometryPublisher(probe: probe) }
    )
    defer { h.shutdown() }
    try h.press(.init(.character("k"), modifiers: .ctrl))
    #expect(probe.calls == ["width-80"])
    _ = try h.advance(by: .milliseconds(500))
    #expect(h.lines.joined().contains("New tab"))
    try h.press(.init(.escape))
    _ = try h.advance(by: .milliseconds(500))
    #expect(!h.lines.joined().contains("New tab"))
    try h.resize(to: .init(width: 72, height: 28))
    try h.press(.init(.character("k"), modifiers: .ctrl))
    #expect(probe.calls == ["width-80", "width-72"])
    _ = try h.advance(by: .milliseconds(500))
    #expect(h.lines.joined().contains("New tab"))
  }

  @Test func navigationReplacesTheVisiblePublisherAndRestoresItOnReturn() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("scene-navigation"), size: .init(width: 48, height: 10)
    ) { SceneValueNavigation() }
    defer { h.shutdown() }
    #expect(h.runLoop.currentFocusedValues.probeOwner == "source")
    try h.clickText("Push")
    try #require(h.frame.contains("Pop"))
    #expect(h.runLoop.currentFocusedValues.probeOwner == "destination")
    try h.clickText("Pop")
    #expect(h.runLoop.currentFocusedValues.probeOwner == "source")
  }

  @Test func suspendedAndCancelledHeadsDoNotPublishTheirActionsOrDestinations() throws {
    let probe = StagedPublication()
    let root = testIdentity("scene-publication")
    let h = try StressRuntimeHarness(
      rootIdentity: root, size: .init(width: 48, height: 10), selectiveEvaluation: false,
      keyCommands: { values in
        if let action = values.probeAction {
          KeyCommand("Run", key: .character("r"), modifiers: .ctrl, action: action)
        }
      },
      content: { StagedContent(version: probe.version, probe: probe) }
    )
    defer { h.shutdown() }
    let loop = h.runLoop
    func invoke() {
      _ = loop.handleKeyPress(.init(.character("r"), modifiers: .ctrl))
      _ = loop.handleDrop(paths: [DroppedPath("/tmp/file")], context: .init())
    }
    probe.version = "new"
    let head = loop.renderer.prepareFrameHeadForCancellationTesting(
      loop.viewBuilder((state: loop.sceneStateStore.state, focusedIdentity: nil)),
      context: loop.resolveContext(
        for: ScheduledFrame(
          causes: [.invalidation], invalidatedIdentities: [root],
          signalNames: [], externalReasons: [], triggeredDeadline: nil, nextDeadline: nil)),
      proposal: loop.proposal())
    #expect(probe.lastEvaluated == "new")
    #expect(loop.effectiveFocusedValues().probeOwner == "old")
    invoke()
    loop.renderer.abortPreparedFrameHeadForCancellationTesting(head)
    invoke()
    #expect(probe.calls == ["key-old", "drop-old", "key-old", "drop-old"])
    loop.scheduler.requestInvalidation(of: [root])
    try h.render()
    invoke()
    #expect(probe.calls.suffix(2) == ["key-new", "drop-new"])
  }

  @Test func commandBindingWritesOnlyTheSelectedOwnerAndRestoresTheDefault() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("scene-binding"), size: .init(width: 48, height: 10),
      keyCommands: { _ in BindingCommands() },
      content: { SceneBindingPublisher() }
    )
    defer { h.shutdown() }
    try h.focusText("Local")
    try h.pressKey(.init(.character("r"), modifiers: .ctrl))
    #expect(h.frame.contains("scene=0 local=1"))
    try h.focusText("Outside")
    try h.pressKey(.init(.character("r"), modifiers: .ctrl))
    #expect(h.frame.contains("scene=1 local=1"))
    #expect(!h.runLoop.scheduler.hasPendingFrame(at: .now()))
  }

  @Test func commandPropertyWrappersUseTheInnermostSceneAndRestore() {
    let reader = UnboundSceneReader()
    var outer = FocusedValues()
    outer.probeDocument = "outer"
    var inner = FocusedValues()
    inner.probeDocument = "inner"
    withSceneCommandFocusedValues(outer) {
      #expect(reader.document == "outer")
      withSceneCommandFocusedValues(inner) {
        #expect(reader.document == "inner")
      }
      #expect(reader.document == "outer")
    }
    #expect(reader.document == nil)
  }
}

private enum DocumentKey: FocusedValueKey { typealias Value = String }
private enum OwnerKey: FocusedValueKey { typealias Value = String }
private enum SceneActionKey: FocusedValueKey { typealias Value = () -> Void }
private enum ProbeLabelKey: EnvironmentKey { static let defaultValue = "missing" }

extension EnvironmentValues {
  fileprivate var probeLabel: String {
    get { self[ProbeLabelKey.self] }
    set { self[ProbeLabelKey.self] = newValue }
  }
}

extension FocusedValues {
  fileprivate var probeDocument: String? {
    get { self[DocumentKey.self] }
    set { self[DocumentKey.self] = newValue }
  }
  fileprivate var probeOwner: String? {
    get { self[OwnerKey.self] }
    set { self[OwnerKey.self] = newValue }
  }
  fileprivate var probeAction: SceneActionKey.Value? {
    get { self[SceneActionKey.self] }
    set { self[SceneActionKey.self] = newValue }
  }
}

@MainActor
private struct UnboundSceneReader {
  @FocusedValue(\.probeDocument) var document
}

private struct SceneValueReadout: View {
  @FocusedValue(\.probeDocument) private var document
  @FocusedValue(\.probeOwner) private var owner
  var body: some View {
    Text("value=\(document ?? "-")/\(owner ?? "-")")
  }
}

private struct SceneValuePresentation: View {
  @State private var shown = false
  @State private var published = true

  var body: some View {
    VStack {
      Button("Open") { shown = true }
      Button("Remove") { published = false }
      if published {
        Text("Attached").focusedSceneValue(\.probeOwner, "background")
      }
    }
    .focusedSceneValue(\.probeDocument, "scene")
    .sheet(isPresented: $shown) {
      Text("Modal content").focusedSceneValue(\.probeDocument, "modal")
    }
  }
}

@MainActor
private struct AggregateActionPublisher: @MainActor View {
  let probe: StagedPublication
  @State private var first = 0
  @State private var second = 10
  @State private var revision = 0
  @State private var shown = false
  @FocusedBinding(\.probeBinding) private var count
  @FocusedValue(\.probeDocument) private var document
  @FocusedValue(\.probeOwner) private var revisionLabel

  var body: some View {
    let captured = revision
    VStack {
      Text("selected=\(document ?? "-"):\(count ?? -1)")
      Text("revision=\(revisionLabel ?? "-")")
      Button("First") {}
        .focusedValue(\.probeDocument, "first")
        .focusedValue(\.probeBinding, $first)
      Button("Second") {}
        .focusedValue(\.probeDocument, "second")
        .focusedValue(\.probeBinding, $second)
      Button("Open") { shown = true }
      // Replace the publisher every other revision. Commands must refresh
      // both in place and when the owning subtree changes identity.
      Text("Actions")
        .id(captured / 2)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Increment", key: .character("r"), modifiers: .ctrl) {
              probe.calls.append("\(captured)")
              if let count { self.count = count + 1 }
              revision += 1
            }
          ])
    }
    .focusedSceneValue(\.probeOwner, "\(captured)")
    .sheet(isPresented: $shown) {
      SceneValueReadout().focusedSceneValue(\.probeDocument, "modal")
    }
  }
}

private struct SceneActionPublisher: View {
  @State private var result = "initial"
  @State private var count = 0
  @FocusState private var target: Bool
  @Environment(\.probeLabel) private var label
  @FocusedValue(\.probeAction) private var action

  var body: some View {
    let next = count + 1
    VStack {
      Text("action=\(action != nil)")
      Text(result)
      Button("Other") {}
      Button("Target") {}.focused($target)
      Text("target=\(target)")
    }.focusedSceneValue(\.probeAction) {
      count = next
      result = "\(label)-\(next)"
      target = true
    }
  }
}

private struct SceneValueNavigation: View {
  @State private var presented = false
  var body: some View {
    NavigationStack {
      Button("Push") { presented = true }
        .focusedSceneValue(\.probeOwner, "source")
        .navigationDestination(isPresented: $presented) {
          Button("Pop") { presented = false }.focusedSceneValue(\.probeOwner, "destination")
        }
    }
  }
}

@MainActor
private final class StagedPublication {
  var version = "old"
  var lastEvaluated = ""
  var calls: [String] = []
}

@MainActor
private struct StagedContent: @MainActor View {
  let version: String
  let probe: StagedPublication
  var body: some View {
    probe.lastEvaluated = version
    return Text(version)
      .focusedSceneValue(\.probeOwner, version)
      .focusedSceneValue(\.probeAction) { probe.calls.append("key-\(version)") }
      .dropDestination { _ in
        probe.calls.append("drop-\(version)")
        return true
      }
  }
}

private enum ProbeBindingKey: FocusedValueKey { typealias Value = Binding<Int> }

extension FocusedValues {
  fileprivate var probeBinding: Binding<Int>? {
    get { self[ProbeBindingKey.self] }
    set { self[ProbeBindingKey.self] = newValue }
  }
}

private struct SceneBindingPublisher: View {
  @State private var scene = 0
  @State private var local = 0
  var body: some View {
    VStack {
      Button("Local") {}.focusedValue(\.probeBinding, $local)
      Button("Outside") {}
      Text("scene=\(scene) local=\(local)")
    }.focusedSceneValue(\.probeBinding, $scene)
  }
}

private struct BindingCommands: KeyCommands {
  @FocusedBinding(\.probeBinding) private var count
  var body: some KeyCommands {
    if count != nil {
      KeyCommand("Increment", key: .character("r"), modifiers: .ctrl) {
        count = (count ?? 0) + 1
      }
    }
  }
}

@MainActor
private struct GeometryPublisher: @MainActor View {
  @State private var presented = false
  let probe: StagedPublication

  var body: some View {
    GeometryReader { proxy in
      VStack {
        Text("Workspace")
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .focusedSceneValue(\.probeAction) {
        probe.calls.append("width-\(proxy.size.width)")
        presented = true
      }
      .paletteCommand(name: "New tab", action: {})
    }
    .paletteSheet("Workspace commands", isPresented: $presented)
  }
}

private struct ProbeCardPadding: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(2)
  }
}

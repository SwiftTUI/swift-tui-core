@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresentationContinuityTests {
  @Test("A sheet inside GeometryReader preserves the animation and lifecycle of its trigger")
  func lateSheetPreservesAnimationTransaction() throws {
    func journey(inside: Bool) throws -> [Int] {
      let log = GeometrySheetAnimationLog()
      let harness = try RunLoopTestHarness(
        size: .init(width: 80, height: 24), keyCommands: fixtureCommands
      ) { AnimatedGeometrySheet(inside: inside, log: log) }
      defer { harness.shutdown() }
      func markerColumn() throws -> Int {
        let row = try #require(harness.lines.first { $0.contains("@") })
        let marker = try #require(row.firstIndex(of: "@"))
        return row.distance(from: row.startIndex, to: marker)
      }

      var columns = [try markerColumn()]
      for step in 1...2 {
        try harness.press(.init(.character("g"), modifiers: .ctrl))
        #expect(harness.lines.contains { $0.contains("Sheet content") } == (step == 1))
        #expect(log.appearances == 1)
        #expect(log.dismissals == step - 1)
        #expect(log.completions == step - 1)
        // The same transaction moves a visible marker. A replayed or lost
        // transaction would snap it, finish early, or leave a deadline armed.
        try harness.advance(by: .milliseconds(99))
        columns.append(try markerColumn())
        #expect(log.completions == step - 1)
        try harness.advance(by: .milliseconds(220))
        columns.append(try markerColumn())
        #expect(log.completions == step)
        #expect(harness.nextWake == nil)
        #expect(try harness.advance(by: .seconds(1)) == 0)
      }
      #expect(log.appearances == 1)
      #expect(log.dismissals == 1)
      #expect(log.completions == 2)
      return columns
    }

    let ordinary = try journey(inside: false)
    #expect(ordinary[0] < ordinary[1] && ordinary[1] < ordinary[2])
    #expect(ordinary[2] > ordinary[3] && ordinary[3] > ordinary[4])
    #expect(ordinary[0] == ordinary[4])
    #expect(try journey(inside: true) == ordinary)
  }

  @Test("alert activation keeps the displayed base identity stable")
  func alertActivationKeepsDisplayedBaseIdentityStable() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("Root")

    let initialArtifacts = renderer.render(
      alertContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let shownArtifacts = renderer.render(
      alertContinuityRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let dismissedArtifacts = renderer.render(
      alertContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )

    let initialIdentity = try #require(
      initialArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )
    let shownIdentity = try #require(
      shownArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )
    let dismissedIdentity = try #require(
      dismissedArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )

    #expect(shownIdentity == initialIdentity)
    #expect(dismissedIdentity == initialIdentity)
    #expect(shownArtifacts.resolvedTree.descendant(withText: "Alert body") != nil)
  }

  @Test("alert activation preserves base content placement")
  func alertActivationPreservesBaseContentPlacement() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("AlertAnchorRoot")
    let proposal = ProposedSize(width: .finite(120), height: .finite(20))

    let hiddenArtifacts = renderer.render(
      alertAnchorRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: proposal
    )
    let shownArtifacts = renderer.render(
      alertAnchorRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: proposal
    )

    let hiddenBounds = try #require(
      textBounds("[FIRST CELL]", in: hiddenArtifacts.placedTree)
    )
    let shownBounds = try #require(
      textBounds("[FIRST CELL]", in: shownArtifacts.placedTree)
    )

    #expect(shownBounds == hiddenBounds)
    #expect(shownArtifacts.rasterSurface.lines.joined(separator: "\n").contains("Alert title"))
  }

  @Test("sheet activation keeps the displayed base identity stable")
  func sheetActivationKeepsDisplayedBaseIdentityStable() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("Root")

    let initialArtifacts = renderer.render(
      sheetContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let shownArtifacts = renderer.render(
      sheetContinuityRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let dismissedArtifacts = renderer.render(
      sheetContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )

    let initialIdentity = try #require(
      initialArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )
    let shownIdentity = try #require(
      shownArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )
    let dismissedIdentity = try #require(
      dismissedArtifacts.resolvedTree.descendant(withText: "Base probe")?.identity
    )

    #expect(shownIdentity == initialIdentity)
    #expect(dismissedIdentity == initialIdentity)
    #expect(shownArtifacts.resolvedTree.descendant(withText: "Sheet body") != nil)
  }

  @Test("sheet overlay lifecycle starts on presentation and stops on dismissal")
  func sheetOverlayLifecycleStartsAndStopsWithTheOverlay() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("Root")

    _ = renderer.render(
      sheetLifecycleRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let shownArtifacts = renderer.render(
      sheetLifecycleRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )

    let overlayIdentity = try #require(
      shownArtifacts.resolvedTree.descendant(withText: "Sheet overlay probe")?.identity
    )
    let shownOperations = lifecycleOperations(
      for: overlayIdentity,
      in: shownArtifacts
    )

    #expect(shownOperations.filter(isAppear).count == 1)
    #expect(shownOperations.filter(isTaskStart).count == 1)

    let dismissedArtifacts = renderer.render(
      sheetLifecycleRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let dismissedOperations = lifecycleOperations(
      for: overlayIdentity,
      in: dismissedArtifacts
    )

    #expect(dismissedOperations.filter(isTaskCancel).count == 1)
    #expect(dismissedOperations.filter(isDisappear).count == 1)
  }

  @Test("toast activation keeps the focused base control identity stable")
  func toastActivationKeepsFocusedBaseControlIdentityStable() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("Root")

    let initialArtifacts = renderer.render(
      toastContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let shownArtifacts = renderer.render(
      toastContinuityRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let dismissedArtifacts = renderer.render(
      toastContinuityRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )

    let initialFocusedIdentity = try #require(
      initialArtifacts.semanticSnapshot.focusRegions.first?.identity
    )
    let shownFocusedIdentity = try #require(
      shownArtifacts.semanticSnapshot.focusRegions.first?.identity
    )
    let dismissedFocusedIdentity = try #require(
      dismissedArtifacts.semanticSnapshot.focusRegions.first?.identity
    )

    #expect(shownFocusedIdentity == initialFocusedIdentity)
    #expect(dismissedFocusedIdentity == initialFocusedIdentity)
    #expect(
      shownArtifacts.rasterSurface.lines.joined(separator: "\n").contains("Saved successfully"))
  }

  @Test("sheet activation does not emit base lifecycle churn")
  func sheetActivationDoesNotEmitBaseLifecycleChurn() throws {
    let renderer = DefaultRenderer()
    let rootIdentity = testIdentity("Root")

    let initialArtifacts = renderer.render(
      baseLifecycleRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let baseIdentity = try #require(
      initialArtifacts.resolvedTree.descendant(withText: "Base lifecycle probe")?.identity
    )

    let shownArtifacts = renderer.render(
      baseLifecycleRoot(isPresented: true),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )
    let dismissedArtifacts = renderer.render(
      baseLifecycleRoot(isPresented: false),
      context: .init(identity: rootIdentity),
      proposal: continuityProposal
    )

    #expect(lifecycleOperations(for: baseIdentity, in: shownArtifacts).isEmpty)
    #expect(lifecycleOperations(for: baseIdentity, in: dismissedArtifacts).isEmpty)
  }
}

private let continuityProposal = ProposedSize(width: .finite(40), height: .finite(10))

@MainActor
private func alertAnchorRoot(
  isPresented: Bool
) -> some View {
  VStack(alignment: .leading, spacing: 0) {
    Text("Alert anchor stable")
    Text("[FIRST CELL]")
    ForEach(0..<5, id: \.self) { index in
      Text("body row \(index)")
    }
    Button("show alert") {}
  }
  .padding(1)
  .alert(
    "Alert title",
    isPresented: .constant(isPresented),
    actions: {
      Text("OK")
    },
    message: {
      Text("Alert body")
    }
  )
}

@MainActor
private func alertContinuityRoot(
  isPresented: Bool
) -> some View {
  Text("Base probe")
    .alert(
      "Delete project",
      isPresented: .constant(isPresented),
      actions: {
        Button("Delete") {}
      },
      message: {
        Text("Alert body")
      }
    )
    .frame(width: 40, height: 10, alignment: .topLeading)
}

@MainActor
private func sheetContinuityRoot(
  isPresented: Bool
) -> some View {
  Text("Base probe")
    .sheet(
      "Inspector",
      isPresented: .constant(isPresented)
    ) {
      Text("Sheet body")
    }
    .frame(width: 40, height: 10, alignment: .topLeading)
}

@MainActor
private func sheetLifecycleRoot(
  isPresented: Bool
) -> some View {
  Text("Base probe")
    .sheet(
      "Inspector",
      isPresented: .constant(isPresented)
    ) {
      Text("Sheet overlay probe")
        .onAppear {}
        .onDisappear {}
        .task(id: "overlay-load") {}
    }
    .frame(width: 40, height: 10, alignment: .topLeading)
}

@MainActor
private func toastContinuityRoot(
  isPresented: Bool
) -> some View {
  Button("Base button") {}
    .toast(
      "Saved successfully",
      isPresented: .constant(isPresented),
      style: .success,
      duration: nil
    )
    .frame(width: 40, height: 10, alignment: .topLeading)
}

@MainActor
private func baseLifecycleRoot(
  isPresented: Bool
) -> some View {
  Text("Base lifecycle probe")
    .onAppear {}
    .onDisappear {}
    .task(id: "base-load") {}
    .sheet(
      "Inspector",
      isPresented: .constant(isPresented)
    ) {
      Text("Sheet body")
    }
    .frame(width: 40, height: 10, alignment: .topLeading)
}

private func lifecycleOperations(
  for identity: Identity,
  in artifacts: RenderResult
) -> [LifecycleCommitOperation] {
  artifacts.commitEffects.lifecycle
    .filter { $0.identity == identity }
    .map(\.operation)
}

private func isAppear(
  _ operation: LifecycleCommitOperation
) -> Bool {
  if case .appear = operation {
    return true
  }
  return false
}

private func isDisappear(
  _ operation: LifecycleCommitOperation
) -> Bool {
  if case .disappear = operation {
    return true
  }
  return false
}

private func isTaskStart(
  _ operation: LifecycleCommitOperation
) -> Bool {
  if case .taskStart = operation {
    return true
  }
  return false
}

private func isTaskCancel(
  _ operation: LifecycleCommitOperation
) -> Bool {
  if case .taskCancel = operation {
    return true
  }
  return false
}

@MainActor
private final class GeometrySheetAnimationLog {
  var appearances = 0
  var dismissals = 0
  var completions = 0

  func dismissed() { dismissals += 1 }
}

@MainActor
private struct AnimatedGeometrySheet: @MainActor View {
  let inside: Bool
  let log: GeometrySheetAnimationLog
  @State private var shown = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("@").offset(x: shown ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
      if inside {
        GeometryReader { _ in presenting(trigger) }
      } else {
        presenting(GeometryReader { _ in trigger })
      }
    }
  }

  private var trigger: some View {
    Text("Workspace").focusable().focusedSceneValue(\.fixtureCommands, [toggle])
  }

  private func presenting(_ content: some View) -> some View {
    content.sheet(isPresented: $shown, onDismiss: log.dismissed) {
      Text("Sheet content")
        .onAppear { log.appearances += 1 }
        .focusedSceneValue(\.fixtureCommands, [toggle])
    }
  }

  private var toggle: KeyCommand {
    KeyCommand("Toggle sheet", key: .character("g"), modifiers: .ctrl) {
      withAnimation(.linear(duration: .milliseconds(200))) {
        shown.toggle()
      } completion: {
        log.completions += 1
      }
    }
  }
}

private func textBounds(
  _ text: String,
  in node: PlacedNode
) -> CellRect? {
  if case .text(let rendered) = node.drawPayload, rendered == text {
    return node.bounds
  }

  for child in node.children {
    if let match = textBounds(text, in: child) {
      return match
    }
  }

  return nil
}

extension ResolvedNode {
  fileprivate func descendant(
    withText text: String
  ) -> ResolvedNode? {
    if case .text(let value) = drawPayload, value == text {
      return self
    }

    for child in children {
      if let match = child.descendant(withText: text) {
        return match
      }
    }

    return nil
  }
}

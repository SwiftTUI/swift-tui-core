import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresentationFeedbackTests {
  @Test("Controls in a passive toast contribute a label but no tab stop or assistive action")
  func passiveToastContent() throws {
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("ButtonToast"), size: .init(width: 60, height: 16)
    ) {
      Button("Behind") {}
        .toast(isPresented: .constant(true), duration: nil) {
          Button("Notice") {}
        }
    }
    defer { h.shutdown() }
    let snapshot = h.runLoop.routingSemanticSnapshot
    let base = try h.focusIdentity(forText: "Behind")
    #expect(snapshot.focusRegions.map(\.identity) == [base])
    let status = try #require(snapshot.accessibilityNodes.first { $0.role == .status })
    #expect(status.label == "Notice")
    #expect(status.control?.customActions == ["Dismiss"])
  }

  @Test("Stack changes preserve surviving feedback over a modal", arguments: [false, true])
  func feedbackOverModal(removeNewest: Bool) throws {
    let log = FeedbackLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("Feedback"), size: .init(width: 88, height: 28)
    ) { FeedbackScene(log: log) }
    defer { h.shutdown() }
    let base = try #require(h.point(forText: "Background"))
    try h.clickText("Open")
    try h.focusText("Notify")
    try h.pressKey(.init(.return))
    let original = h.runLoop.lifecycleCoordinator.activeTaskDescriptors
    #expect(original.count == 1)
    try h.focusText("Another")
    let focused = try #require(h.runLoop.focusTracker.currentFocusIdentity)
    let scope = try #require(h.runLoop.routingSemanticSnapshot.activeModalScopePath)
    try h.pressKey(.init(.return))
    let initial = h.runLoop.routingSemanticSnapshot
    #expect(initial.activeModalScopePath == scope)
    #expect(h.runLoop.focusTracker.currentFocusIdentity == focused)
    #expect(!initial.accessibilityNodes.contains { $0.label == "Background" })
    let statuses = initial.accessibilityNodes.filter {
      $0.role == .status && $0.liveRegion == .polite
    }
    let first = try #require(statuses.first { $0.label?.contains("Saved") == true })
    let second = try #require(statuses.first { $0.label?.contains("Synced") == true })
    let regional = try #require(statuses.first { $0.label?.contains("Published") == true })
    #expect(first.rect.origin.x == second.rect.origin.x)
    #expect(first.rect.origin.y + first.rect.size.height <= second.rect.origin.y)
    #expect(second.rect.origin.y > 14)
    #expect(regional.rect.origin.x >= 44)
    #expect(regional.rect.origin.y < 14)
    let tasks = h.runLoop.lifecycleCoordinator.activeTaskDescriptors
    #expect(tasks.count == 2)
    #expect(tasks.filter { original[$0.key] != nil } == original)
    try h.click(base)
    #expect(log.base == 0)
    let removed = removeNewest ? "Synced" : "Saved"
    let survivor = removeNewest ? first : second
    try h.clickText(removeNewest ? "Clear newest" : "Clear oldest")
    let remaining = h.runLoop.routingSemanticSnapshot.accessibilityNodes
    #expect(remaining.contains { $0.identity == survivor.identity && $0.label == survivor.label })
    #expect(remaining.contains { $0.identity == regional.identity && $0.label == regional.label })
    #expect(!h.frame.contains(removed))
    #expect(log.dismissals == [removed])
    // Each duration owns one task. Compare its owner and generation, without racing a wall clock.
    let live = h.runLoop.lifecycleCoordinator.activeTaskDescriptors
    #expect(live.count == 1)
    #expect(live == tasks.filter { (original[$0.key] != nil) == removeNewest })
    try h.pressKey(.init(.escape))
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
    #expect(h.frame.contains("Published"))
    #expect(h.frame.contains(removeNewest ? "Saved" : "Synced"))
    #expect(log.dismissals == [removed])
    try h.click(base)
    #expect(log.base == 1)
  }

  @Test("An actionable notice joins the modal's tab order without unblocking the application")
  func actionableNotice() throws {
    let log = FeedbackLog()
    let h = try StressRuntimeHarness(
      rootIdentity: testIdentity("ActionableFeedback"), size: .init(width: 88, height: 28)
    ) { FeedbackScene(log: log) }
    defer { h.shutdown() }
    let base = try #require(h.point(forText: "Background"))
    try h.clickText("Open")
    try h.clickText("Change")
    let undo = try h.focusIdentity(forText: "Undo")
    let snapshot = h.runLoop.routingSemanticSnapshot
    let scope = try #require(snapshot.activeModalScopePath)
    #expect(snapshot.focusRegions.allSatisfy { $0.modalFocusScopePath == scope })
    #expect(!snapshot.accessibilityNodes.contains { $0.label == "Background" })
    try h.click(base)
    #expect(log.base == 0)
    for _ in snapshot.focusRegions {
      try h.pressKey(.init(.tab))
      if h.runLoop.focusTracker.currentFocusIdentity == undo { break }
    }
    #expect(h.runLoop.focusTracker.currentFocusIdentity == undo)
    try h.pressKey(.init(.return))
    #expect(log.undo == 1)
    #expect(!h.frame.contains("Undo"))
    #expect(h.runLoop.routingSemanticSnapshot.activeModalScopePath == scope)
  }
}

@MainActor
private final class FeedbackLog {
  var base = 0
  var undo = 0
  var dismissals: [String] = []
}

@MainActor
private struct FeedbackScene: @MainActor View {
  let log: FeedbackLog
  @State private var modal = false
  @State private var first = false
  @State private var second = false
  @State private var regional = false
  @State private var actionable = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button("Background") { log.base += 1 }
      Button("Open") { modal = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .presentation(isPresented: $modal) {
      VStack(spacing: 0) {
        Button("Notify") {
          first = true
          regional = true
        }
        Button("Another") { second = true }
        Button("Clear oldest") { first = false }
        Button("Clear newest") { second = false }
        Button("Change") { actionable = true }
          .presentation(
            isPresented: $actionable, layout: .container(alignment: .bottomTrailing),
            interaction: .modeless
          ) {
            Button("Undo") {
              log.undo += 1
              actionable = false
            }
          }
      }
    }
    .toast(
      "Saved", isPresented: $first, duration: 60, onDismiss: { log.dismissals.append("Saved") }
    )
    .toast(
      "Synced", isPresented: $second, duration: 120, onDismiss: { log.dismissals.append("Synced") }
    )
    .presentation(
      isPresented: $regional,
      layout: .container(
        in: .init(origin: .top, size: .init(width: 0.5, height: 1)), alignment: .topTrailing),
      interaction: .passive
    ) {
      Text("Published")
    }
  }
}

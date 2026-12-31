import Foundation
import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct ToolbarTests {

  @Test(
    "Sibling toolbar contributors keep independent state across a parent refresh",
    arguments: [false, true])
  func siblingContributorsKeepIndependentStateAfterRefresh(equalTitles: Bool) throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("SiblingContributors"), size: .init(width: 48, height: 10)
    ) { SiblingContributors(equalTitles: equalTitles) }
    defer { harness.shutdown() }

    _ = try harness.clickText(equalTitles ? "Add" : "Add left")
    #expect(harness.frame.contains("left 1 v0"))
    #expect(harness.frame.contains("right 0 v0"))
    _ = try harness.clickText("Refresh")
    #expect(harness.frame.contains("left 1 v1"))
    #expect(harness.frame.contains("right 0 v1"))
    for _ in 0..<2 {
      _ = try harness.clickText(equalTitles ? "Add" : "Add right", chooseLast: true)
    }
    #expect(harness.frame.contains("left 1 v1"))
    #expect(harness.frame.contains("right 2 v1"))
  }

  @Test("navigation title stays before toolbar items and the frame pump settles")
  func navigationTitleOrderAndQuiescence() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("TitleToolbar"), size: .init(width: 48, height: 10)
    ) {
      ToolbarView {
        NavigationStack {
          Text("Content").navigationTitle("MegaTitle")
            .toolbarItem(.init(title: "Save", position: .top, isEnabled: true, action: {}))
        }
      }.toolbarStyle(DefaultTopToolbarStyle())
    }
    defer { harness.shutdown() }
    let row = try #require(harness.frame.split(separator: "\n").first { $0.contains("MegaTitle") })
    let title = try #require(row.range(of: "MegaTitle"))
    let save = try #require(row.range(of: "Save"))
    #expect(title.lowerBound < save.lowerBound)
    var frames = 0
    try harness.runLoop.renderPendingFramesSync(acquiredFrames: &frames)
    #expect(frames == 0)
  }

  @Test("a nested bottom toolbar fills its allocating stack proposal")
  func nestedBottomToolbarFillsStack() {
    let frame = DefaultRenderer().render(
      VStack(spacing: 0) {
        Text("Header")
        ToolbarView {
          Text("Content").toolbarItem(
            .init(
              title: "Save", icon: nil, position: .bottom,
              isEnabled: true, action: {}))
        }.toolbarStyle(DefaultBottomToolbarStyle())
      }, proposal: .init(width: 24, height: 10))
    #expect(frame.rasterSurface.lines.last?.contains("Save") == true)
  }

  @Test("toolbar actions with untracked writes refresh their authoring body")
  func untrackedToolbarActionRefreshesOwner() throws {
    let box = UntrackedToolbarBox()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("UntrackedToolbar"), size: .init(width: 40, height: 8)
    ) { UntrackedToolbarFixture(box: box) }
    defer { harness.shutdown() }
    #expect(harness.frame.contains("count:0"))
    let button = try #require(harness.runLoop.routingSemanticSnapshot.focusRegions.last)
    harness.runLoop.focusTracker.setFocus(to: button.identity)
    _ = try harness.render()
    for expected in 1...2 {
      _ = try harness.pressKey(KeyPress(.space))
      #expect(box.value == expected)
      #expect(harness.frame.contains("count:\(expected)"))
    }
  }

  @Test("DefaultTopToolbarStyle and DefaultBottomToolbarStyle conform to ToolbarStyle")
  func defaultStylesExist() {
    let top: any ToolbarStyle = DefaultTopToolbarStyle()
    let bottom: any ToolbarStyle = DefaultBottomToolbarStyle()
    #expect(top.placement == .top)
    #expect(bottom.placement == .bottom)
  }

  @Test("toolbarItem contributions accumulate up the tree via preference key")
  func toolbarItemsAccumulate() {
    let view = VStack {
      Text("A").toolbarItem(
        .init(
          title: "Item A",
          icon: nil,
          position: .top,
          isEnabled: true,
          action: {}
        )
      )
      Text("B").toolbarItem(
        .init(
          title: "Item B",
          icon: nil,
          position: .top,
          isEnabled: true,
          action: {}
        )
      )
    }
    let context = ResolveContext(identity: testIdentity("toolbar-root"))
    let resolved = Resolver().resolve(AnyView(view), in: context)
    let items = resolved.preferenceValues[ToolbarItemsPreferenceKey.self]
    #expect(items.count == 2)
    #expect(items.map(\.title).contains("Item A"))
    #expect(items.map(\.title).contains("Item B"))
  }

  @Test("ToolbarView absorbs toolbar items from its subtree")
  func toolbarAbsorbsItems() {
    let host =
      ToolbarView {
        Text("content").toolbarItem(
          .init(
            title: "Save",
            icon: nil,
            position: .top,
            isEnabled: true,
            action: {}
          )
        )
      }
      .toolbarStyle(DefaultTopToolbarStyle())

    let context = ResolveContext(identity: testIdentity("toolbar-root"))
    let resolved = Resolver().resolve(AnyView(host), in: context)
    // After the toolbar host consumes the preference, the outer
    // preferenceValues should NOT still contain the toolbar item.
    let leakedItems = resolved.preferenceValues[ToolbarItemsPreferenceKey.self]
    #expect(leakedItems.isEmpty)
  }

  @Test("Unhosted toolbar items emit runtime issues")
  func unhostedToolbarItemEmitsRuntimeIssue() {
    let view = Text("content").toolbarItem(
      .init(
        title: "Save",
        icon: nil,
        position: .top,
        isEnabled: true,
        action: {}
      )
    )

    let artifacts = DefaultRenderer().render(
      view,
      context: ResolveContext(identity: testIdentity("toolbar-unhosted-root"))
    )
    let issue = artifacts.diagnostics.runtime.issues.first
    #expect(artifacts.diagnostics.runtime.issues.count == 1)
    #expect(issue?.typedCode == .Toolbar.unhostedItems)
    #expect(issue?.severity == .warning)
    #expect(issue?.identity != nil)
  }

  @Test("Hosted toolbar items do not emit runtime issues")
  func hostedToolbarItemDoesNotEmitRuntimeIssue() {
    let host =
      ToolbarView {
        Text("content").toolbarItem(
          .init(
            title: "Save",
            icon: nil,
            position: .top,
            isEnabled: true,
            action: {}
          )
        )
      }
      .toolbarStyle(DefaultTopToolbarStyle())

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-hosted-root"))
    )
    #expect(artifacts.diagnostics.runtime.issues.isEmpty)
  }

  @Test("Late toolbar items inside GeometryReader emit unhosted runtime issues")
  func lateToolbarItemInsideGeometryReaderEmitsRuntimeIssue() {
    let artifacts = DefaultRenderer().render(
      GeometryReader { _ in
        Text("content").toolbarItem(
          .init(
            title: "Late Save",
            icon: nil,
            position: .bottom,
            isEnabled: true,
            action: {}
          )
        )
      },
      context: .init(identity: testIdentity("toolbar-late-unhosted-root")),
      proposal: .init(width: 24, height: 4)
    )
    let issue = artifacts.diagnostics.runtime.issues.first

    #expect(artifacts.diagnostics.runtime.issues.count == 1)
    #expect(issue?.typedCode == .Toolbar.unhostedItems)
    #expect(issue?.severity == .warning)
    #expect(issue?.identity != nil)
  }

  @Test("ToolbarView absorbs toolbar items realized inside GeometryReader")
  func toolbarAbsorbsItemsRealizedInsideGeometryReader() {
    let host =
      ToolbarView {
        GeometryReader { proxy in
          Text("body \(proxy.size.width)x\(proxy.size.height)")
            .toolbarItem(
              .init(
                title: "Size \(proxy.size.width)x\(proxy.size.height)",
                icon: nil,
                position: .bottom,
                isEnabled: true,
                action: {}
              )
            )
        }
      }
      .toolbarStyle(DefaultBottomToolbarStyle())
      .frame(width: 30, height: 6)

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-late-hosted-root")),
      proposal: .init(width: 30, height: 6)
    )
    let lines = artifacts.rasterSurface.lines
    let bodyRow = lines.firstIndex { $0.contains("body 30x5") }
    let sizeRow = lines.firstIndex { $0.contains("Size 30x5") }

    #expect(artifacts.diagnostics.runtime.issues.isEmpty)
    #expect(bodyRow != nil)
    #expect(sizeRow != nil)
    if let bodyRow, let sizeRow {
      #expect(bodyRow < sizeRow)
    }
    #expect(
      artifacts.semanticSnapshot.accessibilityNodes.contains { node in
        node.role == .button && node.label == "Size 30x5"
      }
    )
  }

  @Test("Late toolbar items commit their action handlers")
  func lateToolbarItemActionHandlerCommits() throws {
    let actionRegistry = ActionRegistry()
    var actionCount = 0
    let host =
      ToolbarView {
        GeometryReader { proxy in
          Text("body \(proxy.size.width)x\(proxy.size.height)")
            .toolbarItem(
              .init(
                title: "Increment \(proxy.size.width)x\(proxy.size.height)",
                icon: nil,
                position: .bottom,
                isEnabled: true,
                action: {
                  actionCount += 1
                }
              )
            )
        }
      }
      .toolbarStyle(DefaultBottomToolbarStyle())
      .frame(width: 30, height: 6)

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(
        identity: testIdentity("toolbar-late-action-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      ),
      proposal: .init(width: 30, height: 6)
    )
    let button = try #require(
      artifacts.semanticSnapshot.accessibilityNodes.first { node in
        node.role == .button && node.label == "Increment 30x5"
      }
    )

    #expect(actionRegistry.dispatch(identity: button.identity))
    #expect(actionCount == 1)
  }

  @Test("Toolbar strip reuse refreshes current action handlers")
  func toolbarStripReuseRefreshesCurrentActionHandlers() throws {
    let actionRegistry = ActionRegistry()
    let renderer = DefaultRenderer()
    var dispatchedMarkers: [String] = []

    func host(actionMarker: String) -> some View {
      let marker = actionMarker
      return ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Stable",
              icon: nil,
              position: .top,
              isEnabled: true,
              action: {
                dispatchedMarkers.append(marker)
              }
            )
          )
      }
      .toolbarStyle(DefaultTopToolbarStyle())
      .frame(width: 20, height: 5)
    }

    _ = renderer.render(
      host(actionMarker: "first"),
      context: .init(
        identity: testIdentity("toolbar-reuse-action-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )
    let second = renderer.render(
      host(actionMarker: "second"),
      context: .init(
        identity: testIdentity("toolbar-reuse-action-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )
    let button = try #require(
      second.semanticSnapshot.accessibilityNodes.first { node in
        node.role == .button && node.label == "Stable"
      }
    )

    #expect(second.diagnostics.work.resolvedNodesReused > 0)
    #expect(actionRegistry.dispatch(identity: button.identity))
    #expect(dispatchedMarkers == ["second"])
  }

  @Test("Strip reuse refresh pairs discovered identities with enabled items only")
  func toolbarStripReuseRefreshPairsEnabledItems() throws {
    let actionRegistry = ActionRegistry()
    let renderer = DefaultRenderer()
    var dispatchedMarkers: [String] = []

    // Three items with the middle one disabled: a disabled Button never
    // registers an action, so the discovered refresh identities must pair
    // positionally with the ENABLED items — a whole-items zip would
    // re-point "Third"'s registration at "Second"'s (disabled) closure.
    func host(generation: String) -> some View {
      func item(_ title: String, isEnabled: Bool = true) -> ToolbarItemConfig {
        .init(
          title: title,
          icon: nil,
          position: .top,
          isEnabled: isEnabled,
          action: { dispatchedMarkers.append("\(title)-\(generation)") }
        )
      }
      return ToolbarView {
        Text("body")
          .toolbarItem(item("First"))
          .toolbarItem(item("Second", isEnabled: false))
          .toolbarItem(item("Third"))
      }
      .toolbarStyle(DefaultTopToolbarStyle())
      .frame(width: 40, height: 5)
    }

    _ = renderer.render(
      host(generation: "g1"),
      context: .init(
        identity: testIdentity("toolbar-reuse-enabled-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )
    let second = renderer.render(
      host(generation: "g2"),
      context: .init(
        identity: testIdentity("toolbar-reuse-enabled-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )

    #expect(second.diagnostics.work.resolvedNodesReused > 0)
    for title in ["First", "Third"] {
      let button = try #require(
        second.semanticSnapshot.accessibilityNodes.first { node in
          node.role == .button && node.label == title
        },
        "no button node for \(title)"
      )
      #expect(actionRegistry.dispatch(identity: button.identity))
    }
    #expect(dispatchedMarkers == ["First-g2", "Third-g2"])
  }

  @Test("Toolbar strip reuse is frame-product equivalent to fresh resolve")
  func toolbarStripReuseIsFrameProductEquivalent() {
    let actionRegistry = ActionRegistry()
    let renderer = DefaultRenderer()

    func host() -> some View {
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Save",
              icon: nil,
              position: .top,
              isEnabled: true,
              systemHint: "S",
              action: {}
            )
          )
          .toolbarItem(
            .init(
              title: "Reset",
              icon: nil,
              position: .top,
              isEnabled: true,
              systemHint: "R",
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultTopToolbarStyle())
      .frame(width: 30, height: 6)
    }

    let first = renderer.render(
      host(),
      context: .init(
        identity: testIdentity("toolbar-equivalence-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )
    let firstActionRegistrations = actionRegistrationSummary(actionRegistry)

    let second = renderer.render(
      host(),
      context: .init(
        identity: testIdentity("toolbar-equivalence-root"),
        draftActionRegistry: actionRegistry,
        applyEnvironmentValues: true
      )
    )
    let secondActionRegistrations = actionRegistrationSummary(actionRegistry)

    #expect(second.diagnostics.work.resolvedNodesReused > 0)
    #expect(second.resolvedTree == first.resolvedTree)
    #expect(second.measuredTree == first.measuredTree)
    #expect(second.placedTree == first.placedTree)
    #expect(second.semanticSnapshot == first.semanticSnapshot)
    #expect(second.drawTree == first.drawTree)
    #expect(second.rasterSurface == first.rasterSurface)
    #expect(secondActionRegistrations == firstActionRegistrations)
  }

  @Test("Unselected layout-dependent candidates do not leak toolbar items")
  func unselectedLayoutDependentCandidatesDoNotLeakToolbarItems() {
    let host =
      ToolbarView {
        ViewThatFits {
          GeometryReader { proxy in
            Text("wide \(proxy.size.width)x\(proxy.size.height)")
              .toolbarItem(
                .init(
                  title: "Wide",
                  icon: nil,
                  position: .bottom,
                  isEnabled: true,
                  action: {}
                )
              )
          }
          .frame(width: 20, height: 1)

          Text("fit")
        }
        .frame(width: 3, height: 1)
      }
      .toolbarStyle(DefaultBottomToolbarStyle())

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-unselected-candidate-root")),
      proposal: .init(width: 3, height: 1)
    )
    let rendered = artifacts.rasterSurface.lines.joined(separator: "\n")

    #expect(artifacts.diagnostics.runtime.issues.isEmpty)
    #expect(!rendered.contains("Wide"))
    #expect(rendered.contains("fit"))
  }

  @Test("RunLoop forwards runtime issues to the host sink")
  func runLoopForwardsRuntimeIssuesToHostSink() async throws {
    let rootIdentity = testIdentity("toolbar-runloop-root")
    let receivedIssues = LockedBox<[RuntimeIssue]>([])
    let terminalSize = CellSize(width: 24, height: 4)
    let runLoop = RunLoop(
      rootIdentity: rootIdentity,
      host: ToolbarIssueTerminalHost(size: terminalSize),
      terminalInputReader: EmptyToolbarIssueInput(),
      signalReader: EmptyToolbarIssueSignals(),
      scheduler: FrameScheduler(),
      sceneStateStore: SceneStateStore(
        initialState: 0,
        invalidationIdentities: [rootIdentity]
      ),
      focusTracker: FocusTracker(
        invalidationIdentities: [rootIdentity]
      ),
      proposal: .init(width: terminalSize.width, height: terminalSize.height),
      viewBuilder: { _, _ in
        Text("content").toolbarItem(
          .init(
            title: "Save",
            icon: nil,
            position: .top,
            isEnabled: true,
            action: {}
          )
        )
      }
    )
    runLoop.runtimeIssueSink = RuntimeIssueSink { issue in
      receivedIssues.withLock { issues in
        issues.append(issue)
      }
    }

    let result = try await runLoop.run()
    // Filter to the toolbar issue: the soundness probe's counters are
    // process-global, so concurrently-running suites' sampled violations can
    // legitimately reach this run loop's sink too (F34 routing).
    let toolbarIssues = receivedIssues.value.filter { $0.typedCode == .Toolbar.unhostedItems }

    #expect(result.exitReason == .inputEnded)
    #expect(toolbarIssues.count == 1)
    #expect(toolbarIssues.first?.severity == .warning)
  }

  @Test(
    "Toolbar items bubble past a non-toolbar scope and land at the next ancestor with a toolbar")
  func toolbarItemsBubblePastScopeWithoutToolbar() {
    let view =
      ToolbarView {
        Group {
          Text("content").toolbarItem(
            .init(
              title: "Save",
              icon: nil,
              position: .top,
              isEnabled: true,
              action: {}
            )
          )
        }
      }
      .toolbarStyle(DefaultTopToolbarStyle())

    let context = ResolveContext(identity: testIdentity("toolbar-root"))
    let resolved = Resolver().resolve(AnyView(view), in: context)
    let leakedItems = resolved.preferenceValues[ToolbarItemsPreferenceKey.self]
    // A group passes its contributions to the enclosing toolbar.
    #expect(leakedItems.isEmpty)
  }

  @Test("Top toolbar renders item titles in a horizontal strip above the content")
  func toolbarRendersAboveContent() {
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Save",
              icon: nil,
              position: .top,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultTopToolbarStyle())
      .frame(width: 20, height: 5)

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-render-root"))
    )
    let lines = artifacts.rasterSurface.lines
    let saveRow = lines.firstIndex { $0.contains("Save") }
    let bodyRow = lines.firstIndex { $0.contains("body") }
    #expect(saveRow != nil)
    #expect(bodyRow != nil)
    if let saveRow, let bodyRow {
      // Top-placement: toolbar strip must appear above the content.
      #expect(saveRow < bodyRow)
    }
  }

  @Test("Top toolbar reclaims the container's top safe area")
  func topToolbarUsesTopSafeArea() {
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Save",
              icon: nil,
              position: .top,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultTopToolbarStyle())
      .frame(width: 20, height: 5)

    let artifacts = render(
      host,
      terminalSize: .init(width: 20, height: 6),
      safeAreaInsets: .init(top: 1, leading: 0, bottom: 0, trailing: 0)
    )
    let lines = artifacts.rasterSurface.lines
    let saveRow = lines.firstIndex { $0.contains("Save") }
    let bodyRow = lines.firstIndex { $0.contains("body") }

    #expect(saveRow != nil)
    #expect(bodyRow != nil)
    if let saveRow, let bodyRow {
      #expect(saveRow == 0)
      #expect(saveRow < bodyRow)
    }
  }

  @Test("Bottom toolbar pins its strip to the bottom of the proposal when content is short")
  func bottomToolbarPinsToProposalBottom() throws {
    // The gallery calculator regression: a bottom toolbar host whose content
    // does not expand vertically must still claim the full proposed height so
    // the strip renders at the terminal's bottom row, not flush under the
    // content. de259ff0 made zero-inset `.safeAreaIgnoring` intrinsic-sized
    // (correct for the public `.ignoresSafeArea()`), which silently removed
    // the chrome host's fill.
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Save",
              icon: nil,
              position: .bottom,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultBottomToolbarStyle())

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-bottom-pin-root")),
      proposal: .init(width: 20, height: 12)
    )
    let lines = artifacts.rasterSurface.lines
    let saveRow = try #require(lines.firstIndex { $0.contains("Save") })
    let bodyRow = try #require(lines.firstIndex { $0.contains("body") })
    #expect(bodyRow < saveRow)
    #expect(
      saveRow == 11,
      "bottom strip must sit on the last proposed row, got row \(saveRow) of \(lines.count)"
    )
  }

  @Test("Toolbar buttons and content share the enclosing focus scope without adding a boundary")
  func toolbarDoesNotIntroduceAFocusScope() throws {
    let host = ToolbarView {
      Text("body").focusable()
        .toolbarItem(.init(title: "Save", action: {}))
      Text("second row")
    }
    let rendered = DefaultRenderer().render(
      host.focusScope(), context: .init(identity: testIdentity("toolbar-scope-root")),
      proposal: .init(width: 24, height: 6))
    let regions = rendered.semanticSnapshot.focusRegions
    try #require(regions.count == 2)
    #expect(regions[0].scopePath == regions[1].scopePath)
    #expect(regions[0].scopePath.count == 1)
    let frame = rendered.rasterSurface.lines.joined(separator: "\n")
    #expect(frame.contains("body"))
    #expect(frame.contains("second row"))
    #expect(frame.contains("Save"))

    let neutral = DefaultRenderer().render(host, proposal: .init(width: 24, height: 6))
    #expect(neutral.semanticSnapshot.focusRegions.allSatisfy { $0.scopePath.isEmpty })
  }

  @Test("Bottom toolbar renders item titles below the content")
  func toolbarRendersBelowContent() {
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Close",
              icon: nil,
              position: .bottom,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultBottomToolbarStyle())
      .frame(width: 20, height: 5)

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-render-bottom-root"))
    )
    let lines = artifacts.rasterSurface.lines
    let bodyRow = lines.firstIndex { $0.contains("body") }
    let closeRow = lines.firstIndex { $0.contains("Close") }
    #expect(bodyRow != nil)
    #expect(closeRow != nil)
    if let bodyRow, let closeRow {
      // Bottom-placement: toolbar strip must appear below the content.
      #expect(bodyRow < closeRow)
    }
  }

  @Test("Toolbar strip lays out multiple items as distinct siblings")
  func toolbarRendersMultipleItemsWithoutOverlap() {
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Reset counter",
              icon: nil,
              position: .bottom,
              isEnabled: true,
              action: {}
            )
          )
          .toolbarItem(
            .init(
              title: "⌃K Palette",
              icon: nil,
              position: .bottom,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultBottomToolbarStyle())
      .frame(width: 40, height: 6)

    let artifacts = DefaultRenderer().render(
      host,
      context: .init(identity: testIdentity("toolbar-multi-item-root"))
    )
    let lineContainingBoth = artifacts.rasterSurface.lines.first {
      $0.contains("Reset counter") && $0.contains("⌃K Palette")
    }

    #expect(lineContainingBoth != nil)
  }

  @Test("Bottom toolbar reclaims the container's bottom safe area")
  func bottomToolbarUsesBottomSafeArea() {
    let host =
      ToolbarView {
        Text("body")
          .toolbarItem(
            .init(
              title: "Close",
              icon: nil,
              position: .bottom,
              isEnabled: true,
              action: {}
            )
          )
      }
      .toolbarStyle(DefaultBottomToolbarStyle())
      .frame(width: 20, height: 5)

    let artifacts = render(
      host,
      terminalSize: .init(width: 20, height: 6),
      safeAreaInsets: .init(top: 0, leading: 0, bottom: 1, trailing: 0)
    )
    let lines = artifacts.rasterSurface.lines
    let bodyRow = lines.firstIndex { $0.contains("body") }
    let closeRow = lines.firstIndex { $0.contains("Close") }

    #expect(closeRow != nil)
    #expect(bodyRow != nil)
    if let bodyRow, let closeRow {
      #expect(closeRow == lines.index(before: lines.endIndex))
      #expect(bodyRow < closeRow)
    }
  }
}

private struct SiblingContributors: View {
  let equalTitles: Bool
  @State private var revision = 0

  var body: some View {
    ToolbarView {
      HStack {
        SiblingCounter(label: "left", revision: revision, equalTitles: equalTitles)
        SiblingCounter(label: "right", revision: revision, equalTitles: equalTitles)
      }
      Button("Refresh") { revision += 1 }
    }
  }
}

private struct SiblingCounter: View {
  let label: String
  let revision: Int
  let equalTitles: Bool
  @State private var count = 0

  var body: some View {
    Text("\(label) \(count) v\(revision)")
      .toolbarItem(.init(title: equalTitles ? "Add" : "Add \(label)", action: { count += 1 }))
  }
}

private struct ToolbarActionRegistrationSummary: Equatable {
  var identity: Identity
  var followUpInvalidationIdentity: Identity?
}

@MainActor
private func actionRegistrationSummary(
  _ registry: ActionRegistry
) -> [ToolbarActionRegistrationSummary] {
  registry.snapshot()
    .map { identity, registration in
      ToolbarActionRegistrationSummary(
        identity: identity,
        followUpInvalidationIdentity: registration.followUpInvalidationIdentity
      )
    }
    .sorted { lhs, rhs in lhs.identity < rhs.identity }
}

private final class ToolbarIssueTerminalHost: TerminalHost {
  let surfaceSize: CellSize
  let capabilityProfile: TerminalCapabilityProfile = .previewUnicode
  let appearance: TerminalAppearance = .fallback

  init(size: CellSize) {
    surfaceSize = size
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func writeInvalidatingBaseline(_: String) throws {}
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}

  @discardableResult
  func present(_: RasterSurface) throws -> HostOutputMetrics {
    .init(bytesWritten: 0, linesTouched: 0, cellsChanged: 0, strategy: .fullRepaint)
  }
}

private final class EmptyToolbarIssueInput: TerminalInputReading {
  func inputEvents() -> AsyncStream<InputEvent> {
    AsyncStream { continuation in
      continuation.finish()
    }
  }
}

private final class EmptyToolbarIssueSignals: SignalReading {
  func events() -> AsyncStream<String> {
    AsyncStream { continuation in
      continuation.finish()
    }
  }
}

@MainActor
private func render<V: View>(
  _ view: V,
  terminalSize: CellSize,
  safeAreaInsets: EdgeInsets
) -> RenderResult {
  var environmentValues = EnvironmentValues()
  environmentValues.terminalSize = terminalSize
  environmentValues.safeAreaInsets = safeAreaInsets
  return DefaultRenderer().render(
    view,
    context: .init(
      identity: testIdentity("toolbar-safe-area-root"),
      environmentValues: environmentValues
    ),
    proposal: .init(
      width: terminalSize.width,
      height: terminalSize.height
    )
  )
}

@MainActor
private final class UntrackedToolbarBox { var value = 0 }

@MainActor
private struct UntrackedToolbarFixture: @MainActor View {
  let box: UntrackedToolbarBox
  var body: some View {
    ToolbarView {
      Text("count:\(box.value)")
        .toolbarItem(.init(title: "Bump", action: { box.value += 1 }))
    }
    .toolbarStyle(DefaultBottomToolbarStyle())
  }
}

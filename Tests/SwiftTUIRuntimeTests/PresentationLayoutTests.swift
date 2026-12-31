import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite(.serialized)
struct PresentationLayoutTests {
  private let context = ResolveContext(
    identity: testIdentity("PresentationLayout"), applyEnvironmentValues: true)

  private func corners(_ frame: RenderResult) -> [CellPoint] {
    frame.rasterSurface.lines.enumerated().flatMap { y, line in
      line.enumerated().compactMap { x, glyph in
        glyph == "┌" || glyph == "┘" ? CellPoint(x: x, y: y) : nil
      }
    }
  }

  private func panel(_ label: String) -> some View {
    Text(label).padding(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .border(.red)
  }

  @Test(arguments: [false, true])
  func bothBindingsPlaceEveryShape(item: Bool) {
    let preview = UnitRect(origin: .top, size: .init(width: 0.5, height: 1))
    let examples: [(String, PresentationLayout, [CellPoint])] = [
      ("Cover", .fill, [.init(x: 0, y: 0), .init(x: 39, y: 11)]),
      (
        "Palette", .container(pinned: [.top, .horizontal], height: .fit(max: 10)),
        [.init(x: 0, y: 0), .init(x: 39, y: 2)]
      ),
      (
        "Side", .container(pinned: [.trailing, .vertical], width: .cells(9)),
        [.init(x: 31, y: 0), .init(x: 39, y: 11)]
      ),
      (
        "Sheet", .container(pinned: .bottom, width: .cells(30)),
        [.init(x: 5, y: 9), .init(x: 34, y: 11)]
      ),
      ("Dialog", .container(width: .fit(max: 24)), [.init(x: 16, y: 4), .init(x: 23, y: 6)]),
      (
        "Popover", .besideSource(.bottom, width: .fit(max: 20)),
        [.init(x: 0, y: 2), .init(x: 8, y: 4)]
      ),
      (
        "Toast", .container(in: preview, alignment: .bottom),
        [.init(x: 26, y: 8), .init(x: 32, y: 10)]
      ),
    ]
    for (name, layout, expected) in examples {
      let source = Text("Source")
      let interaction: PresentationInteraction = name == "Toast" ? .passive : .modal
      let result: RenderResult
      if item {
        let root = source.presentation(
          item: .constant(LayoutItem(id: name)), layout: layout, interaction: interaction
        ) { value in panel(value.id) }
        result = DefaultRenderer().render(
          root.frame(width: 40, height: 12, alignment: .topLeading), context: context,
          proposal: .init(width: 40, height: 12))
      } else {
        let root = source.presentation(
          isPresented: .constant(true), layout: layout, interaction: interaction
        ) { panel(name) }
        result = DefaultRenderer().render(
          root.frame(width: 40, height: 12, alignment: .topLeading), context: context,
          proposal: .init(width: 40, height: 12))
      }
      #expect(corners(result) == expected, "\(name): \(result.rasterSurface.lines)")
      #expect(result.rasterSurface.lines.joined().contains(name))
    }
  }

  @Test func opposingPinsOverrideLengthsAndOnlyFreeEdgesReserveInsets() {
    func render(_ pins: Edge.Set) -> RenderResult {
      let scene = Text("Base").presentation(
        isPresented: .constant(true),
        layout: .container(
          pinned: pins, alignment: .bottomTrailing, inset: 2, width: .cells(8), height: .cells(3))
      ) { panel("Panel") }.frame(width: 21, height: 10)
      return DefaultRenderer().render(
        scene, context: context, proposal: .init(width: 21, height: 10))
    }
    #expect(corners(render([])) == [.init(x: 11, y: 5), .init(x: 18, y: 7)])
    #expect(corners(render([.top, .leading])) == [.init(x: 0, y: 0), .init(x: 7, y: 2)])
    #expect(corners(render([.bottom, .trailing])) == [.init(x: 13, y: 7), .init(x: 20, y: 9)])
    let all = render(.all)
    #expect(corners(all) == [.init(x: 0, y: 0), .init(x: 20, y: 9)])
    let reasons = all.diagnostics.runtime.issues.filter {
      $0.typedCode == .Argument.invalidValue
    }.compactMap { $0.reason?.rawValue }
    #expect(Set(reasons) == ["presentation.width", "presentation.height"])
  }

  @Test func zeroSizePresenterWrapsAfterWidthChangesWithoutMovingBase() {
    let renderer = DefaultRenderer()
    func render(width: Int, shown: Bool) -> RenderResult {
      let scene = VStack(alignment: .leading, spacing: 0) {
        Text("Before")
        Text("").frame(width: 0, height: 0)
          .presentation(
            isPresented: .constant(shown),
            layout: .container(pinned: .bottom, width: .cells(30))
          ) { panel("A sentence that wraps at a narrow width") }
        Text("After")
      }.frame(width: width, height: 12, alignment: .topLeading)
      return renderer.render(scene, context: context, proposal: .init(width: width, height: 12))
    }
    let original = render(width: 40, shown: false)
    let wide = render(width: 40, shown: true)
    #expect(wide.rasterSurface.lines.prefix(2) == original.rasterSurface.lines.prefix(2))
    #expect(corners(wide) == [.init(x: 5, y: 8), .init(x: 34, y: 11)])
    let narrow = render(width: 19, shown: true)
    #expect(corners(narrow) == [.init(x: 1, y: 7), .init(x: 17, y: 11)])
    #expect(corners(render(width: 40, shown: true)) == corners(wide))
  }

  @Test func tinyViewportRetainsEscapeForOversizeContent() throws {
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("TinyPanel"), size: .init(width: 2, height: 1)
    ) { TinyPanel() }
    defer { harness.shutdown() }
    #expect(harness.runLoop.routingSemanticSnapshot.activeModalScopePath != nil)
    _ = try harness.pressKey(.init(.escape))
    #expect(harness.frame.contains("OK"))
    #expect(harness.runLoop.routingSemanticSnapshot.activeModalScopePath == nil)
  }

  @Test func sourceRelocatesAndFallbackDependsOnInteraction() {
    let renderer = DefaultRenderer()
    func render(_ width: Int, _ height: Int, _ position: Alignment, passive: Bool = false)
      -> RenderResult
    {
      let root = Text("Source").presentation(
        isPresented: .constant(true), layout: .besideSource(.bottom),
        interaction: passive ? .passive : .modeless
      ) { panel("Popover") }.frame(width: width, height: height, alignment: position)
      return renderer.render(root, context: context, proposal: .init(width: width, height: height))
    }
    #expect(corners(render(40, 12, .topLeading)) == [.init(x: 0, y: 2), .init(x: 8, y: 4)])
    #expect(corners(render(40, 12, .bottomTrailing)) == [.init(x: 31, y: 7), .init(x: 39, y: 9)])
    #expect(corners(render(12, 5, .center)) == [.init(x: 1, y: 1), .init(x: 9, y: 3)])
    let hidden = render(12, 5, .center, passive: true)
    #expect(corners(hidden).isEmpty)
    #expect(!hidden.rasterSurface.lines.joined().contains("Popover"))
    #expect(!hidden.semanticSnapshot.accessibilityNodes.contains { $0.role == .status })
    #expect(corners(render(40, 12, .topLeading, passive: true)).count == 2)
  }

  @Test func pointAndSubrectangleUseTheRenderedSourceAndRespectLargeGaps() {
    let bounds = CellRect(origin: .init(x: 4, y: 3), size: .init(width: 30, height: 9))
    let source = CellRect(origin: .init(x: 9, y: 5), size: .init(width: 12, height: 5))
    func origin(_ anchor: PopoverAttachmentAnchor, gap: Int = 1) -> CellPoint? {
      presentationSourceOrigin(
        for: .init(width: 4, height: 2), source: (source, source), anchor: anchor,
        in: bounds, preferredEdge: .bottom, gap: gap, passive: true)
    }
    #expect(origin(.point(.bottomTrailing), gap: 0) == .init(x: 19, y: 10))
    #expect(origin(.rect(.bounds)) == .init(x: 22, y: 6))
    let topHalf = UnitRect(origin: .zero, size: .init(width: 1, height: 0.4))
    #expect(origin(.rect(topHalf)) == .init(x: 13, y: 8))
    #expect(origin(.rect(.bounds), gap: .max) == nil)
  }

  @Test func scrollingHidesTheHintWithoutRemountingOrDismissingIt() throws {
    let probe = AnchorProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("ClippedAnchor"), size: .init(width: 40, height: 16)
    ) { ScrollingAnchor(probe: probe) }
    defer { harness.shutdown() }
    try #require(harness.frame.contains("Hint"))
    #expect(
      harness.runLoop.routingSemanticSnapshot.accessibilityNodes.contains { $0.role == .status })
    let scrolled = try harness.clickText("Down")
    #expect(!scrolled.contains("Source"))
    #expect(!scrolled.contains("Hint"), "\(scrolled)")
    #expect(
      !harness.runLoop.routingSemanticSnapshot.accessibilityNodes.contains { $0.role == .status })
    #expect(probe.dismissals == 0)
    #expect(try harness.clickText("Up").contains("Hint"))
    #expect(probe.appearances == 1)
    #expect(probe.dismissals == 0)
    #expect(try !harness.clickText("Remove").contains("Hint"))
    #expect(probe.dismissals == 1)
  }

  @Test func aPointingTipWaitsForSpaceWhileAChoiceRemainsReachable() {
    let renderer = DefaultRenderer()
    func render(width: Int, height: Int, actions: [PopoverTipAction] = []) -> RenderResult {
      let view = Text("Source").focusable()
        .popoverTip(LayoutTip(actions: actions), arrowEdge: .bottom)
        .frame(width: width, height: height)
      return renderer.render(view, context: context, proposal: .init(width: width, height: height))
    }
    let hidden = render(width: 12, height: 5)
    #expect(hidden.rasterSurface.lines.joined().contains("Source"))
    #expect(!hidden.rasterSurface.lines.joined().contains("Hint"))
    #expect(!hidden.semanticSnapshot.accessibilityNodes.contains { $0.role == .popover })
    #expect(hidden.semanticSnapshot.focusRegions.count == 1)
    #expect(renderer.topmostEscapeDismissAction() == nil)
    let visible = render(width: 40, height: 12)
    #expect(visible.rasterSurface.lines.joined().contains("Hint"))
    #expect(visible.semanticSnapshot.focusRegions.count == 1)
    #expect(renderer.topmostEscapeDismissAction() != nil)
    let choice = render(width: 12, height: 5, actions: [.init(id: "ok", title: "OK")])
    #expect(choice.rasterSurface.lines.joined().contains("OK"))
    #expect(choice.semanticSnapshot.activeModalScopePath != nil)
  }
}

private struct LayoutItem: Identifiable, Sendable { let id: String }

private struct LayoutTip: PopoverTip {
  let id = "layout"
  var title: Text { Text("Hint") }
  var actions: [PopoverTipAction]
}

private struct TinyPanel: View {
  @State private var open = true
  var body: some View {
    Text("OK").presentation(
      isPresented: $open, layout: .container(inset: .max, width: .cells(.max))
    ) { Text(String(repeating: "Long content ", count: 40)) }
  }
}

@MainActor private final class AnchorProbe {
  var appearances = 0
  var dismissals = 0
}

@MainActor
private struct ScrollingAnchor: @MainActor View {
  let probe: AnchorProbe
  @State private var removed = false

  var body: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Button("Down") { _ = proxy.scrollTo(edge: .bottom) }
          Button("Up") { _ = proxy.scrollTo(edge: .top) }
          Button("Remove") { removed = true }
        }
        Text("Header").frame(height: 5)
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            if !removed {
              Text("Source").presentation(
                isPresented: .constant(true), layout: .besideSource(.trailing),
                interaction: .passive, onDismiss: { probe.dismissals += 1 }
              ) { Text("Hint").onAppear { probe.appearances += 1 } }
            }
            ForEach(0..<6, id: \.self) { row in Text("Row \(row)") }
          }
        }.scrollIndicators(.hidden).frame(width: 24, height: 4, alignment: .topLeading)
      }
    }
  }
}

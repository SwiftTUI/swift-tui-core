@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite("Scroll indicator dragging")
struct ScrollIndicatorDraggingTests {
  @Test("A bordered ScrollView shares its trailing column with the draggable indicator")
  func borderTrack() throws {
    final class Box { var position = ScrollCellOffset.zero }
    let box = Box()
    let pointers = PointerHandlerRegistry()
    let id = testIdentity("BorderScroll")
    var context = ResolveContext(identity: testIdentity("BorderScrollRoot"))
    context.draftPointerHandlerRegistry = pointers
    let result = DefaultRenderer().render(
      ScrollView(.vertical, position: Binding(get: { box.position }, set: { box.position = $0 })) {
        VStack(spacing: 0) {
          ForEach(0..<24) { _ in Text("123456789") }
        }
      }
      .id(id)
      .border(style: .rounded, placement: .outset)
      .scrollViewStyle(.inBorder)
      .frame(width: 11, height: 8, alignment: .topLeading),
      context: context, proposal: .init(width: 11, height: 8))
    let region = try #require(
      result.semanticSnapshot.interactionRegions.first {
        $0.identity == verticalScrollIndicatorIdentity(for: id)
      })
    let route = try #require(result.semanticSnapshot.scrollRoutes.first { $0.identity == id })
    #expect(region.rect.origin.x == 10)
    #expect(route.viewportRect.size.width == 9)
    #expect(result.rasterSurface.lines[1].hasPrefix("│123456789"))
    #expect(result.rasterSurface.cells[1][10].character != "│")
    #expect(result.rasterSurface.cells[5][10].character == "│")
    // The snapshot renderer is gone. A real press establishes the
    // transient grab point before this retained route receives movement.
    let fallbacks = SoundnessProbeConfiguration.stateSeedFallbackViolationCount
    var event = LocalPointerEvent(
      kind: .down(.primary), location: .cellFallback(.init(x: 10, y: 2)),
      targetRect: region.rect,
      scrollContext: .init(viewportRect: route.viewportRect, contentBounds: route.contentBounds))
    #expect(pointers.dispatch(route: region.route, event: event).wantsPointerStream)
    #expect(box.position == .zero)
    event.kind = .dragged(.primary)
    event.location = .cellFallback(.init(x: 10, y: 5))
    #expect(pointers.dispatch(route: region.route, event: event).wantsPointerStream)
    let dragged = box.position
    #expect(dragged.y > 0)
    event.kind = .up(.primary)
    #expect(pointers.dispatch(route: region.route, event: event).wantsPointerStream)
    #expect(box.position == dragged)
    #expect(SoundnessProbeConfiguration.stateSeedFallbackViolationCount == fallbacks)
  }

  @Test("A short document keeps its last cell, and an unbordered scroll view keeps its track")
  func fallbackAndNoOverflow() {
    let short = DefaultRenderer().render(
      ScrollView { Text("123456789") }.border(style: .rounded, placement: .outset)
        .scrollViewStyle(.inBorder))
    #expect(short.rasterSurface.lines == ["╭─────────╮", "│123456789│", "╰─────────╯"])
    let tall = ScrollView { Text("A\nB\nC\nD\nE\nF\nG") }.frame(width: 12, height: 4)
    let automatic = DefaultRenderer().render(tall)
    let fallback = DefaultRenderer().render(tall.scrollViewStyle(.inBorder))
    #expect(fallback.rasterSurface.lines == automatic.rasterSurface.lines)
    #expect(
      fallback.semanticSnapshot.scrollRoutes.first?.viewportRect
        == automatic.semanticSnapshot.scrollRoutes.first?.viewportRect)
  }

  @Test("Bordered collections place the thumb on their own frame")
  func collectionBorderTracks() throws {
    let list = List(0..<40, id: \.self) { Text("Row \($0)") }
    let table = Table(0..<40, id: \.self, columns: [.init("Name", width: 6)]) {
      Text("Row \($0)")
    }
    func check(_ view: some View, x: Int) throws {
      let result = DefaultRenderer().render(
        view.scrollViewStyle(.inBorder),
        context: .init(identity: testIdentity("CollectionBorder")),
        proposal: .init(width: 18, height: 9))
      let route = try #require(result.semanticSnapshot.scrollRoutes.first)
      let thumb = try #require(
        result.semanticSnapshot.interactionRegions.first {
          $0.identity == verticalScrollIndicatorIdentity(for: route.identity)
        })
      #expect(thumb.rect.origin.x == x)
      #expect(result.rasterSurface.cells[thumb.rect.origin.y][x].character != "│")
      let harness = try RunLoopTestHarness(size: .init(width: 18, height: 9)) {
        view.scrollViewStyle(.inBorder)
      }
      defer { harness.shutdown() }
      let start = Point(x: Double(x), y: Double(thumb.rect.origin.y + 1))
      let end = Point(x: Double(x), y: Double(thumb.rect.maxY - 1))
      let before = harness.lines
      try harness.send(.init(kind: .down(.primary), location: start))
      try harness.send(.init(kind: .up(.primary), location: start))
      #expect(harness.lines == before)
      try harness.send(.init(kind: .down(.primary), location: start))
      try harness.send(.init(kind: .dragged(.primary), location: end))
      try harness.send(.init(kind: .up(.primary), location: end))
      #expect(harness.lines.contains { $0.contains("Row 39") })
    }
    try check(list, x: 17)
    try check(table, x: 9)
  }

  @Test("ScrollView indicator drag uses fractional pointer locations")
  func scrollViewIndicatorDragUsesFractionalPointerLocations() throws {
    final class ScrollBox {
      var position = ScrollCellOffset.zero
    }

    let box = ScrollBox()
    let pointerRegistry = PointerHandlerRegistry()
    let rootIdentity = testIdentity("ScrollIndicatorDragRoot")
    let scrollIdentity = testIdentity("PreciseScroll")
    var environmentValues = EnvironmentValues()
    environmentValues.terminalSize = .init(width: 16, height: 10)

    var context = ResolveContext(
      identity: rootIdentity,
      environmentValues: environmentValues,
      applyEnvironmentValues: true
    )
    context.draftPointerHandlerRegistry = pointerRegistry

    // This case injects a drag without a preceding press to check the
    // absolute mapping. Keep the owner of the initially empty anchor live.
    let renderer = DefaultRenderer()
    defer { withExtendedLifetime(renderer) {} }
    let fallbacks = SoundnessProbeConfiguration.stateSeedFallbackViolationCount
    let artifacts = renderer.render(
      ScrollView(
        .vertical,
        position: Binding(
          get: { box.position },
          set: { box.position = $0 }
        )
      ) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(0..<24) { index in
            Text("Row \(index)")
          }
        }
      }
      .id(scrollIdentity)
      .frame(width: 10, height: 8, alignment: .topLeading),
      context: context,
      proposal: .init(width: 16, height: 10)
    )

    let indicatorRegion = try #require(
      artifacts.semanticSnapshot.interactionRegions.first { region in
        region.identity == verticalScrollIndicatorIdentity(for: scrollIdentity)
      }
    )
    let scrollRoute = try #require(
      artifacts.semanticSnapshot.scrollRoutes.first { route in
        route.identity == scrollIdentity
      }
    )

    #expect(
      pointerRegistry.dispatch(
        route: indicatorRegion.route,
        event: .init(
          kind: .dragged(.primary),
          location: .subCell(
            location: .init(
              x: Double(indicatorRegion.rect.origin.x) + 0.5,
              y: Double(indicatorRegion.rect.origin.y) + 3.5
            ),
            source: .webPixels,
            metrics: .init(width: 10, height: 20, source: .reported)
          ),
          targetRect: indicatorRegion.rect,
          scrollContext: .init(
            viewportRect: scrollRoute.viewportRect,
            contentBounds: scrollRoute.contentBounds
          )
        )
      ).wantsPointerStream
    )
    #expect(box.position.y == 8)
    #expect(SoundnessProbeConfiguration.stateSeedFallbackViolationCount == fallbacks)
  }
}

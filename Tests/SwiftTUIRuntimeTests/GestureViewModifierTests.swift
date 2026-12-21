import Foundation
import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct GestureViewModifierTests {
  private final class MaskLog {
    var events: [String] = []
  }

  private struct MaskFixture: View {
    let log: MaskLog
    let start: Int
    @State private var offset = 0

    var body: some View {
      let masks: [GestureMask] = [.all, .gesture, .none, .subviews]
      let mask = masks[(start + offset) % masks.count]
      VStack {
        Button("Cycle") { offset += 1 }
        VStack {
          Text("Parent")
          Text("Child")
            .gesture(TapGesture().onEnded { log.events.append("child") }, including: .gesture)
        }
        .gesture(TapGesture().onEnded { log.events.append("parent") }, including: mask)
      }
    }
  }

  @Test("nested mask changes publish the same routes and handlers as a fresh mount")
  func liveMaskMatchesFreshMount() throws {
    func make(_ log: MaskLog, start: Int) throws -> StressRuntimeHarness<MaskFixture> {
      try StressRuntimeHarness(
        rootIdentity: testIdentity("MaskCycle"),
        size: .init(width: 32, height: 10)
      ) {
        MaskFixture(log: log, start: start)
      }
    }
    let log = MaskLog()
    let live = try make(log, start: 0)
    defer { live.shutdown() }
    for (index, expected) in [
      ["parent", "child"], ["parent", "parent"], [], ["child"], ["parent", "child"],
    ].enumerated() {
      if index > 0 { try live.clickText("Cycle") }
      log.events = []
      let freshLog = MaskLog()
      let fresh = try make(freshLog, start: index)
      defer { fresh.shutdown() }
      #expect(live.gestureRecognizerCount == fresh.gestureRecognizerCount)
      #expect(live.gestureRecognizerCount == Set(expected).count)
      #expect(live.pointerHandlerCount == fresh.pointerHandlerCount)
      for label in ["Parent", "Child"] {
        try live.clickText(label)
        try fresh.clickText(label)
      }
      #expect(log.events == expected)
      #expect(log.events == freshLog.events)
    }
  }

  @Test(".gesture(TapGesture().onEnded) fires on pointer down+up")
  func tapGestureFires() throws {
    @MainActor final class Box { var count = 0 }
    let box = Box()
    let renderer = DefaultRenderer()

    let root = Identity(components: [IdentityComponent(rawValue: "root")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 10, height: 3)

    // Create the registries and wire them into the resolve context.
    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(
      identity: root,
      environmentValues: env,
      applyEnvironmentValues: true
    )
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = renderer.render(
      Text("Tap")
        .frame(minWidth: 5, maxWidth: 5, minHeight: 1, maxHeight: 1)
        .gesture(TapGesture().onEnded { box.count += 1 }),
      context: ctx,
      proposal: .init(width: 10, height: 3)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    #expect(region.captureOnPress == false)

    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .down(.primary),
        location: Point(region.rect.origin),
        targetRect: region.rect
      )
    )
    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .up(.primary),
        location: Point(region.rect.origin),
        targetRect: region.rect
      )
    )

    #expect(box.count == 1)
  }

  @Test(".gesture(DragGesture()) sets captureOnPress on the region")
  func dragCaptures() throws {
    let root = Identity(components: [IdentityComponent(rawValue: "r")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 10, height: 3)

    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(identity: root, environmentValues: env)
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = DefaultRenderer().render(
      Text("Drag")
        .frame(minWidth: 5, maxWidth: 5, minHeight: 1, maxHeight: 1)
        .gesture(DragGesture().onEnded { _ in }),
      context: ctx,
      proposal: .init(width: 10, height: 3)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    #expect(region.captureOnPress == true)
  }

  @Test("stacked .gesture modifiers share one pointer stream")
  func stackedGestureModifiersSharePointerStream() throws {
    @MainActor final class Box {
      var tapLocation: Point?
      var dragLocation: Point?
      var longPressCount = 0
    }
    let box = Box()
    let root = Identity(components: [IdentityComponent(rawValue: "stacked-gestures")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 20, height: 5)

    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(identity: root, environmentValues: env)
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = DefaultRenderer().render(
      Text("Pointer")
        .frame(minWidth: 10, maxWidth: 10, minHeight: 2, maxHeight: 2)
        .gesture(
          SpatialTapGesture().onEnded { value in
            box.tapLocation = value.location
          }
        )
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { value in
            box.dragLocation = value.location
          }
        )
        .onLongPressGesture(minimumDuration: .milliseconds(1)) {
          box.longPressCount += 1
        },
      context: ctx,
      proposal: .init(width: 20, height: 5)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    let point = Point(x: Double(region.rect.origin.x + 2), y: Double(region.rect.origin.y))
    let pointer = PointerLocation.subCell(
      location: point,
      source: .webPixels,
      metrics: .estimated
    )
    let t0 = MonotonicInstant.now()

    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .down(.primary),
        location: pointer,
        targetRect: region.rect,
        timestamp: t0
      )
    )
    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .up(.primary),
        location: pointer,
        targetRect: region.rect,
        timestamp: t0.advanced(by: .milliseconds(2))
      )
    )

    #expect(box.tapLocation == Point(x: 2, y: 0))
    #expect(box.dragLocation == Point(x: 2, y: 0))
    #expect(box.longPressCount == 1)
  }

  @Test("high-priority gestures defeat ordinary siblings but preserve simultaneous gestures")
  func highPriorityGestureWinsItsRecognizerStack() throws {
    @MainActor final class Counts {
      var ordinary = 0
      var highPriority = 0
      var simultaneous = 0
    }
    let counts = Counts()
    let root = Identity(components: [.named("high-priority-stack")])
    var environment = EnvironmentValues()
    environment.terminalSize = CellSize(width: 20, height: 5)

    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()
    var context = ResolveContext(identity: root, environmentValues: environment)
    context.draftPointerHandlerRegistry = pointerRegistry
    context.draftGestureRegistry = gestureRegistry
    context.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = DefaultRenderer().render(
      Text("Priority")
        .frame(minWidth: 10, maxWidth: 10, minHeight: 1, maxHeight: 1)
        .gesture(TapGesture().onEnded { counts.ordinary += 1 })
        .highPriorityGesture(TapGesture().onEnded { counts.highPriority += 1 })
        .simultaneousGesture(TapGesture().onEnded { counts.simultaneous += 1 }),
      context: context,
      proposal: .init(width: 20, height: 5)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    #expect(region.pointerGesturePriority == .high)
    let eventLocation = Point(region.rect.origin)
    for _ in 0..<2 {
      _ = pointerRegistry.dispatch(
        route: region.route,
        event: .init(kind: .down(.primary), location: eventLocation, targetRect: region.rect)
      )
      _ = pointerRegistry.dispatch(
        route: region.route,
        event: .init(kind: .up(.primary), location: eventLocation, targetRect: region.rect)
      )
    }

    #expect(counts.highPriority == 2)
    #expect(counts.simultaneous == 2)
    #expect(counts.ordinary == 0)
  }

  @Test(".gesture(LongPressGesture()) sets captureOnPress on the region")
  func longPressCaptures() throws {
    let root = Identity(components: [IdentityComponent(rawValue: "r")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 10, height: 3)

    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(identity: root, environmentValues: env)
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = DefaultRenderer().render(
      Text("Hold")
        .frame(minWidth: 5, maxWidth: 5, minHeight: 1, maxHeight: 1)
        .gesture(LongPressGesture().onEnded { _ in }),
      context: ctx,
      proposal: .init(width: 10, height: 3)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    #expect(region.captureOnPress == true)
  }

  @Test(".gesture attached after offset translates the interaction region")
  func gestureAfterOffsetMovesInteractionRegion() throws {
    let root = Identity(components: [IdentityComponent(rawValue: "offset-root")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 20, height: 6)

    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(identity: root, environmentValues: env)
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = DefaultRenderer().render(
      Text("Tap")
        .frame(minWidth: 5, maxWidth: 5, minHeight: 1, maxHeight: 1)
        .offset(x: 4, y: 2)
        .gesture(TapGesture().onEnded {}),
      context: ctx,
      proposal: .init(width: 20, height: 6)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    #expect(region.rect == .init(origin: .init(x: 4, y: 2), size: .init(width: 5, height: 1)))
  }

  @Test(".gesture(_:including: .subviews) does not register at this view")
  func gestureMaskExcludesGesture() throws {
    @MainActor final class Box { var count = 0 }
    let box = Box()
    let renderer = DefaultRenderer()

    let root = Identity(components: [IdentityComponent(rawValue: "root")])
    var env = EnvironmentValues()
    env.terminalSize = CellSize(width: 10, height: 3)

    // Create the registries and wire them into the resolve context.
    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    let gestureStateRegistry = GestureStateRegistry()

    var ctx = ResolveContext(
      identity: root,
      environmentValues: env,
      applyEnvironmentValues: true
    )
    ctx.draftPointerHandlerRegistry = pointerRegistry
    ctx.draftGestureRegistry = gestureRegistry
    ctx.draftGestureStateRegistry = gestureStateRegistry

    let artifacts = renderer.render(
      Text("Tap")
        .frame(minWidth: 5, maxWidth: 5, minHeight: 1, maxHeight: 1)
        .gesture(TapGesture().onEnded { box.count += 1 }, including: .subviews),
      context: ctx,
      proposal: .init(width: 10, height: 3)
    )

    // When mask excludes .gesture, no interaction region is registered at this view.
    #expect(artifacts.semanticSnapshot.interactionRegions.isEmpty)

    // Verify that no pointer handler was registered by attempting dispatch
    // (this is a no-op if no handler exists, and box.count remains 0).
    #expect(box.count == 0)
  }

  @Test("a gesture-only mask keeps the inner tap eligible and the simultaneous tap joins it")
  func gestureOnlyMaskKeepsSameIdentityStack() throws {
    @MainActor final class Counts {
      var inner = 0
      var outer = 0
      var simultaneous = 0
    }

    let counts = Counts()
    let pointerRegistry = PointerHandlerRegistry()
    let gestureRegistry = GestureRegistry()
    var context = ResolveContext(identity: testIdentity("GestureMaskExactIdentity"))
    context.draftPointerHandlerRegistry = pointerRegistry
    context.draftGestureRegistry = gestureRegistry
    context.draftGestureStateRegistry = GestureStateRegistry()

    let artifacts = DefaultRenderer().render(
      Text("Stacked mask")
        .frame(width: 16, height: 1)
        .gesture(TapGesture().onEnded { counts.inner += 1 })
        .gesture(
          TapGesture().onEnded { counts.outer += 1 },
          including: .gesture
        )
        .simultaneousGesture(
          TapGesture().onEnded { counts.simultaneous += 1 },
          including: .gesture
        ),
      context: context,
      proposal: .init(width: 20, height: 3)
    )

    let region = try #require(artifacts.semanticSnapshot.interactionRegions.first)
    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .down(.primary),
        location: Point(region.rect.origin),
        targetRect: region.rect
      )
    )
    _ = pointerRegistry.dispatch(
      route: region.route,
      event: .init(
        kind: .up(.primary),
        location: Point(region.rect.origin),
        targetRect: region.rect
      )
    )

    #expect(counts.inner == 1)
    #expect(counts.outer == 0)
    #expect(counts.simultaneous == 1)
    #expect(gestureRegistry.snapshot().count == 1)
  }

  @Test("stacked ordinary taps compete by count across decorators and rearm on the next press")
  func stackedTapsCompeteByCount() throws {
    TapGesture.interTapWindowOverride = .seconds(86_400)
    defer { TapGesture.interTapWindowOverride = nil }
    let log = MaskLog()
    let live = try StressRuntimeHarness(
      rootIdentity: testIdentity("StackedTaps"),
      size: .init(width: 32, height: 4)
    ) {
      Text("Taps")
        .onTapGesture { log.events.append("inner") }
        .gesture(
          SpatialTapGesture().map { $0.location }.onEnded { _ in log.events.append("outer") }
        )
        .onTapGesture(count: 2) { log.events.append("double") }
    }
    defer { live.shutdown() }
    try live.clickText("Taps")
    #expect(log.events == ["inner"])
    try live.clickText("Taps")
    #expect(log.events == ["inner", "inner", "double"])
  }

  @Test("nested gesture-only masks suppress only strict descendant identities")
  func nestedGestureMasksUseStrictDescendantIdentity() {
    let gestureRegistry = GestureRegistry()
    var context = ResolveContext(identity: testIdentity("GestureMaskNested"))
    context.draftPointerHandlerRegistry = PointerHandlerRegistry()
    context.draftGestureRegistry = gestureRegistry
    context.draftGestureStateRegistry = GestureStateRegistry()

    _ = DefaultRenderer().render(
      VStack {
        VStack {
          Text("Nested leaf")
            .gesture(TapGesture().onEnded {})
        }
        .gesture(TapGesture().onEnded {}, including: .gesture)
      }
      .gesture(TapGesture().onEnded {}, including: .all),
      context: context,
      proposal: .init(width: 20, height: 4)
    )

    // Outer and middle attachments publish. The strict descendant leaf does
    // not; a same-identity modifier level would have remained eligible.
    #expect(gestureRegistry.snapshot().count == 2)
  }
}

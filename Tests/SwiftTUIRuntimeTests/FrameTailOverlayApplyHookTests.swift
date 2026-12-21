import Foundation
import Synchronization
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Regression guard for the `beforeOverlayApply` frame-tail render hook.
///
/// The hook (`FrameTailRenderHooks.beforeOverlayApply`) fires on the frame-tail
/// worker immediately before `applyPlacedAnimationOverlaySnapshot` decorates the
/// placed tree — i.e. just before the off-main `Boxed._modify` writes that the
/// run-loop memory-corruption investigation (`SwiftTUI/swift-tui#12`,
/// swift-tui-org/docs/swift-tui/KNOWN-TEST-FLAKES.md) is built around. Production default is `nil`
/// (no-op); these tests pin the wiring and ordering so the seam cannot silently
/// rot, and document the forced-repro experiment it exists to enable.
///
/// ## Forced-repro experiment (next deliberate step — not yet landed)
///
/// The seam exists so a test can *park* the worker inside the open box-mutation
/// window while the main actor concurrently reads the aliased
/// `AnimationController.previousPlacedRoot` (captured from the same
/// `layout.baselinePlaced` the worker decorates — see
/// `DefaultRendererFrameTailCoordinator.prepareAnimationOverlaySnapshot`). The
/// harness shape, mirroring `AsyncFrameTailBlockingGate`:
///   1. Drive a frame whose placed tree carries a *non-empty*
///      `PlacedAnimationOverlaySnapshot` (a `withAnimation` removal/opacity
///      transition; an empty overlay never calls `applyOpacityCascadingPlaced`,
///      so there is nothing to race — assert non-empty first).
///   2. `beforeOverlayApply` signals a `MainActorConditionSignal`/`AsyncEvent`
///      that the worker entered, then blocks on a release event behind a
///      *far-future hang-detection deadline* (never a fixed sleep — that would
///      trip `Scripts/check_test_sync_policies.sh`), holding the window open.
///   3. On main, tight-loop the removal-detection read
///      (`AnimationTreeQueries.findPlacedSubtree(in: previousPlacedRoot, …)`,
///      forcing `drawMetadata.heavyFields` snapshot reads) so it overlaps the
///      worker's `_modify`. Release, await, repeat N interleaves.
///   4. PASS criterion = process survival; a repro is a `SIGSEGV`/`SIGBUS`. Run
///      in **release/optimized** mode under
///      `Scripts/repeat_async_flake_registry.sh` with
///      `SWIFTTUI_SWIFT_TEST_SERIALIZED=1`.
///
/// Open question the experiment settles empirically: whether `Boxed`'s
/// copy-on-write (`isKnownUniquelyReferenced` + non-atomic `_storage` store,
/// `Sources/SwiftTUIPrimitives/Support/Boxed.swift:36-43`) actually tears across the
/// main/worker seam, or whether the corruptor is instead the genuinely
/// unsynchronized `assumeIsolated` dictionary writes
/// (`ForEachIndexedChildSource.cache`, and — until F11 deleted it —
/// `LayoutProxyBox.cachedStates`) — the second, stronger candidate, which
/// needs a `ForEach`/`AnyLayout`-driven tree reaching the worker and a
/// different (layout-stage) parking seam.
@Suite("FrameTailOverlayApplyHook", .serialized)
@MainActor
struct FrameTailOverlayApplyHookTests {
  @Test("every overlay channel traverses a deep chain on a 512 KiB worker")
  func deepOverlayChain() async {
    let leaf = testIdentity("overlay", "leaf")
    let ancestor = testIdentity("overlay", "ancestor")
    let bounds = CellRect(origin: .zero, size: .init(width: 8, height: 2))
    let result = await withCheckedContinuation { continuation in
      let worker = Thread {
        var chain = PlacedNode(identity: leaf, bounds: bounds)
        for _ in 0..<2048 {
          chain = PlacedNode(identity: ancestor, bounds: bounds, children: [chain])
        }
        let roll = TextRollValue(text: "x", transition: .init(kind: .opacity))
        var snapshot = PlacedAnimationOverlaySnapshot(
          removalOverlays: [
            .init(
              parentIdentity: leaf, childIndex: 0, snapshot: chain,
              modifiers: .init(opacity: 0.5, offsetX: 1))
          ],
          insertionOffsets: [.init(identity: ancestor, dx: 2, dy: 0)],
          insertionScales: [.init(identity: ancestor, scale: 0.5, anchor: .topLeading)],
          matchedGeometryOffsets: [.init(identity: leaf, dx: 3, dy: 0)],
          adoptionOffsets: [.init(identity: ancestor, dx: 1, dy: 0)],
          textRolls: [leaf: roll],
          tintStyles: [leaf: AnyShapeStyle(Color.red)])
        applyPlacedAnimationOverlaySnapshot(snapshot, to: &chain)
        snapshot.removalOverlays[0].snapshot.flattenForRelease()
        var node = chain
        for _ in 0..<2048 {
          guard let next = node.children.first else { break }
          node = next
        }
        let painted =
          node.drawMetadata.textRoll == roll
          && node.environmentSnapshot.style.tintStyle == AnyShapeStyle(Color.red)
        let position = node.bounds.origin.x
        let width = chain.bounds.size.width
        let opacity = node.children.first?.drawMetadata.baseStyle.explicitOpacity
        while let next = node.children.first { node = next }
        chain.flattenForRelease()
        continuation.resume(
          returning: painted && position == 6 && width == 4
            && opacity == 0.5 && node.isTransient)
      }
      worker.stackSize = 512 << 10
      worker.start()
    }
    #expect(result)
  }

  @Test("beforeOverlayApply fires on the frame tail, before beforeRaster")
  func beforeOverlayApplyFiresBeforeRaster() async {
    let renderer = DefaultRenderer()
    let order = Mutex<[String]>([])
    renderer.setFrameTailRenderHooks(
      .init(
        beforeOverlayApply: { order.withLock { $0.append("overlay") } },
        beforeRaster: { order.withLock { $0.append("raster") } }
      )
    )
    defer { renderer.setFrameTailRenderHooks(nil) }

    let draft = renderer.prepareFrameHeadForCancellationTesting(Text("hi"))
    await renderer.renderPreparedFrameTailForCancellationTesting(draft)

    // The overlay-apply seam must fire exactly once, on the same tail, strictly
    // before the raster seam — so a future repro can bracket the box mutation
    // that `beforeRaster` (which fires after the overlay write) cannot.
    #expect(order.withLock { $0 } == ["overlay", "raster"])
  }

  @Test("beforeOverlayApply defaults to a no-op (nil hook does not crash)")
  func beforeOverlayApplyDefaultsToNoOp() async {
    let renderer = DefaultRenderer()
    // No hooks installed: the nil default must render a frame tail without
    // firing or trapping (proves production behaviour is unchanged).
    let draft = renderer.prepareFrameHeadForCancellationTesting(Text("hi"))
    await renderer.renderPreparedFrameTailForCancellationTesting(draft)
  }
}

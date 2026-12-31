import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// The frame tail reads only values: lazy rows and layout-dependent content
/// that only the frame head can realize reach layout through realization
/// requests, which the head fulfills between passes. These tests pin that a
/// lazy collection realized during layout lays out and renders exactly as it
/// does from a fully pre-realized value snapshot, and that layout itself
/// never realizes.
@MainActor
@Suite(.serialized)
struct LayoutRealizationRequestTests {
  private struct Document: View {
    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text("header")
          List(0..<60, id: \.self) { index in
            Text("item \(index)")
          }
          .frame(height: 4)
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(0..<200, id: \.self) { index in
              Text("row \(index)")
            }
          }
        }
      }
    }
  }

  private static let proposal = ProposedSize(width: .finite(32), height: .finite(12))

  private func placedFrames(_ root: PlacedNode) -> [String] {
    var frames: [String] = []
    var pending = [root]
    while let node = pending.popLast() {
      frames.append("\(node.identity.path) \(node.bounds)")
      pending.append(contentsOf: node.children.reversed())
    }
    return frames
  }

  @Test("a lazy collection realized on request lays out like its pre-realized snapshot")
  func requestFulfillMatchesPreRealizedSnapshot() {
    let context = ResolveContext(identity: testIdentity("RealizationRequests"))
    let live = Resolver().resolve(Document(), in: context)

    // Layout alone realizes nothing: the first pass only records requests.
    IndexedChildRealizationProbe.reset()
    let probePass = LayoutPassContext()
    _ = LayoutEngine().measure(live, proposal: Self.proposal, passContext: probePass)
    #expect(IndexedChildRealizationProbe.realizedChildCount == 0)
    #expect(!probePass.realizationRequests.indexedChildren.isEmpty)

    let passContext = LayoutPassContext()
    let realized = LayoutEngine().measureAndPlaceRealizing(
      live,
      proposal: Self.proposal,
      passContext: passContext
    )
    #expect(passContext.workMetrics.layoutRealizationReruns >= 1)
    #expect(!passContext.hasRealizationRequests)
    // Windowed: the request path realizes the visible bands, not the data.
    #expect(IndexedChildRealizationProbe.realizedChildCount < 100)

    let snapshot = indexedChildSourceWorkerSnapshot(of: Resolver().resolve(Document(), in: context))
    let referencePass = LayoutPassContext()
    let referenceMeasured = LayoutEngine().measure(
      snapshot,
      proposal: Self.proposal,
      passContext: referencePass
    )
    let reference = LayoutEngine().place(
      snapshot,
      measured: referenceMeasured,
      passContext: referencePass
    )
    #expect(!referencePass.hasRealizationRequests)

    #expect(realized.measured.measuredSize == referenceMeasured.measuredSize)
    #expect(placedFrames(realized.placed) == placedFrames(reference))
  }

  @Test("the composed renderer commits the request/fulfill layout on both tail paths")
  func rendererPathsAgree() async {
    let context = ResolveContext(
      identity: testIdentity("RealizationRequestRenderer"),
      applyEnvironmentValues: false
    )
    let sync = DefaultRenderer().renderArtifacts(
      Document(),
      context: context,
      proposal: Self.proposal
    )
    let async = await DefaultRenderer().renderArtifactsAsync(
      Document(),
      context: context,
      proposal: Self.proposal
    )
    #expect(sync.rasterSurface.lines == async.rasterSurface.lines)
    #expect(sync.rasterSurface.lines.contains { $0.contains("row 0") })
    #expect(sync.rasterSurface.lines.contains { $0.contains("item 0") })
  }

  @Test("layout-dependent content is realized on request, once per geometry")
  func layoutDependentContentRealizesOnRequest() {
    let context = ResolveContext(
      identity: testIdentity("RealizationRequestGeometry"),
      applyEnvironmentValues: false
    )
    let artifacts = DefaultRenderer().renderArtifacts(
      GeometryReader { proxy in
        Text("width \(proxy.size.width)")
      },
      context: context,
      proposal: .init(width: .finite(20), height: .finite(3))
    )
    #expect(artifacts.rasterSurface.lines.contains { $0.contains("width 20") })
    #expect(artifacts.diagnostics.work.layoutDependentRealizations == 1)
  }

  @Test("the frame tail's layout loop reruns once per newly reached band")
  func frameTailLayoutLoopCountsReruns() {
    let renderer = DefaultRenderer()
    let draft = renderer.prepareFrameHeadForCancellationTesting(
      Document(),
      context: .init(identity: testIdentity("RealizationRequestLoop")),
      proposal: Self.proposal
    )
    defer { renderer.abortPreparedFrameHeadForCancellationTesting(draft) }
    let output = renderer.frameTailRenderer.renderLayout(
      draft.frameTailInput,
      clock: nil,
      liveGraphs: draft.resolveContext.viewGraph?.liveGraphs
    )
    // Lazy stack band and list window are requested in the same pass; a
    // nested band (the list inside the stack's scroll content) may need one
    // more. Anything near the pass limit means the loop is not converging.
    #expect(output.layoutWork.layoutRealizationReruns >= 1)
    #expect(output.layoutWork.layoutRealizationReruns <= 3)
    #expect(output.layoutWork.layoutRealizationRequestsFulfilled > 0)
    #expect(!draft.frameTailInput.layoutPassContext.hasRealizationRequests)
  }
}

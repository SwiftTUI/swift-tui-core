import Foundation
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// A conic gradient travels clockwise from the middle of the trailing edge.
@MainActor
struct BorderGradientTests {
  @Test("A conic gradient paints opposite edges of an outset border")
  func borderGradientBasicRendering() {
    let view = Text("hi").border(
      .conicGradient(colors: [.red, .blue, .red]), placement: .outset)
    let artifacts = DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity("BorderGradientBasic"))
    )
    let cells = artifacts.rasterSurface.cells
    // Trimmed frame is 4x3 ("hi" content + 1-cell .single border).
    #expect(artifacts.rasterSurface.size.width == 4)
    #expect(artifacts.rasterSurface.size.height == 3)

    let leading = cells[1][0].style?.foregroundColor
    let trailing = cells[1][3].style?.foregroundColor
    #expect(leading != nil)
    #expect(trailing != nil)
    #expect(leading != trailing)
  }

  @Test("Rotating a conic gradient by half a turn swaps opposite colors")
  func borderGradientShiftsStart() {
    func render(_ angle: Angle) -> RasterSurface {
      DefaultRenderer().render(
        Text("hi").border(
          .conicGradient(colors: [.red, .blue, .red], angle: angle),
          placement: .outset),
        context: .init(identity: testIdentity("BorderGradientRotation"))
      ).rasterSurface
    }
    let start = render(.degrees(0))
    let rotated = render(.degrees(180))
    #expect(start.lines == rotated.lines)
    #expect(start.cells[1][0].style?.foregroundColor == rotated.cells[1][3].style?.foregroundColor)
    #expect(start.cells[1][3].style?.foregroundColor == rotated.cells[1][0].style?.foregroundColor)
  }

  @Test("Animating a border's gradient angle enqueues an active request")
  func borderGradientAnimationEnqueuesActiveRequest() {
    let renderer = DefaultRenderer()
    let controller = renderer.internalAnimationController
    let animation = Animation.linear(duration: .milliseconds(1000))
    controller.register(animation)

    let colors: [Color] = [.red, .green, .blue, .red]
    let rootIdentity = testIdentity("BorderGradientAnimated")

    // Frame 1 (seed): phase 0, no animation intent.
    _ = renderer.render(
      Text("hi").border(.conicGradient(colors: colors, angle: .degrees(0)), placement: .outset),
      context: .init(identity: rootIdentity)
    )

    // Frame 2: phase 1.0 under withAnimation.  The controller records
    // a diff of phase 0 → 1.0 and enqueues a linear animation.
    var transaction = TransactionSnapshot()
    transaction.animationRequest = .animate(animation.animationBox)
    _ = renderer.render(
      Text("hi").border(.conicGradient(colors: colors, angle: .degrees(360)), placement: .outset),
      context: .init(identity: rootIdentity, transaction: transaction)
    )
    #expect(
      controller.activeAnimationCount > 0,
      "controller must hold an active animation after the animated phase change"
    )
  }

  @Test("A gradient border honors the selected sides")
  func borderGradientSidesMask() {
    let view = Text("hi").border(
      .conicGradient(colors: [.red, .blue]), placement: .outset, sides: .top)
    let artifacts = DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity("BorderGradientTopOnly"))
    )
    // Frame: 2 wide ("hi"), 2 tall (1 top border + 1 content row).
    let size = artifacts.rasterSurface.size
    #expect(size.width == 2)
    #expect(size.height == 2)

    #expect(artifacts.rasterSurface.lines == ["──", "hi"])
    let cells = artifacts.rasterSurface.cells
    #expect(cells[0][0].style?.foregroundColor != nil)
    #expect(cells[0][1].style?.foregroundColor != nil)
  }
}

import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph

@Suite
struct LayoutBehaviorBorderEqualityTests {
  @Test("LayoutBehavior.border is equal when all fields match")
  func layoutBehaviorBorderEquality() {
    let a = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: AnyShapeStyle(Color.red), sides: .all
    )
    let b = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: AnyShapeStyle(Color.red), sides: .all
    )
    #expect(a == b)
  }

  @Test("LayoutBehavior.border differs when set differs")
  func layoutBehaviorBorderDifferentSet() {
    let a = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let b = LayoutBehavior.border(
      .rounded,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    #expect(a != b)
  }

  @Test("A rotating border gradient changes paint while preserving layout")
  func layoutBehaviorBorderDifferentAngle() {
    func border(_ degrees: Double) -> LayoutBehavior {
      .border(
        .single, placement: .outset,
        foreground: .angularGradient(
          AngularGradient(colors: [.red, .blue], angle: .degrees(degrees))),
        sides: .all)
    }
    let a = border(0)
    let b = border(180)
    #expect(a != b)
    #expect(a.isEquivalentForMeasurement(to: b))
    #expect(a.isEquivalentForPlacement(to: b))
  }

  @Test("LayoutBehavior.border differs when sides differ")
  func layoutBehaviorBorderDifferentSides() {
    let a = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let b = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .horizontal
    )
    #expect(a != b)
  }

  @Test("LayoutBehavior.border differs when foreground differs")
  func layoutBehaviorBorderDifferentForeground() {
    let a = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let b = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: AnyShapeStyle(Color.red), sides: .all
    )
    #expect(a != b)
  }

  // MARK: - placement field in equivalence predicates

  @Test("LayoutBehavior.border != when placement differs (.outset vs .inset)")
  func layoutBehaviorBorderDifferentPlacementNotEqual() {
    let outset = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let inset = LayoutBehavior.border(
      .single,
      placement: .inset,
      foreground: .semantic(.foreground), sides: .all
    )
    #expect(outset != inset)
  }

  @Test("isEquivalentForMeasurement returns false when placement differs")
  func isEquivalentForMeasurementFalseWhenPlacementDiffers() {
    let outset = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let inset = LayoutBehavior.border(
      .single,
      placement: .inset,
      foreground: .semantic(.foreground), sides: .all
    )
    #expect(!outset.isEquivalentForMeasurement(to: inset))
  }

  @Test("isEquivalentForPlacement returns false when placement differs")
  func isEquivalentForPlacementFalseWhenPlacementDiffers() {
    let outset = LayoutBehavior.border(
      .single,
      placement: .outset,
      foreground: .semantic(.foreground), sides: .all
    )
    let inset = LayoutBehavior.border(
      .single,
      placement: .inset,
      foreground: .semantic(.foreground), sides: .all
    )
    #expect(!outset.isEquivalentForPlacement(to: inset))
  }
}

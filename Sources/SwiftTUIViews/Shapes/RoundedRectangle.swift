public import SwiftTUICore

/// A rectangle with rounded corners expressed in terminal cells.
///
/// The analytic renderer treats a positive radius as one rounded corner cell.
/// It uses the same arc at every positive radius where the stroke palette
/// supports an arc. A zero or negative radius requests square geometry.
/// For a curve that spans multiple cells, draw a custom path.
public struct RoundedRectangle: InsettableShape, ResolvableView {
  public var cornerRadius: Int

  public init(cornerRadius: Int) {
    self.cornerRadius = cornerRadius
  }

  public var geometry: ShapeGeometry {
    .roundedRectangle(cornerRadius: max(0, cornerRadius))
  }
}

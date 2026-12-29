extension Rasterizer {
  /// A single sampled color, or the two inks of a half-cell gradient.
  struct FillSamples {
    let first: Color?
    let second: Color?
    let horizontal: Bool

    init(_ first: Color?, _ second: Color? = nil, horizontal: Bool = false) {
      self.first = first
      self.second = second == first ? nil : second
      self.horizontal = horizontal
    }

    var distance: Double {
      guard let first, let second else { return 0 }
      let delta = SIMD4(
        first.red - second.red, first.green - second.green,
        first.blue - second.blue, first.alpha - second.alpha)
      return (delta * delta).sum()
    }
  }

  /// Choose the axis with the greatest variation across this cell. A linear
  /// gradient has a constant derivative. For radial and angular fills use the
  /// local radius or tangent, including the physical cell aspect ratio.
  private func fillAxis(_ mode: ResolvedShapeColorMode, bounds: CellRect, x: Int, y: Int) -> Bool? {
    switch mode {
    case .constant, .tile: return false
    case .accessibility(let inner, _), .opaque(let inner):
      return fillAxis(inner, bounds: bounds, x: x, y: y)
    case .sampled(let gradient):
      let dx = abs(gradient.endPoint.x - gradient.startPoint.x) / Double(bounds.size.width)
      let dy = abs(gradient.endPoint.y - gradient.startPoint.y) / Double(bounds.size.height)
      return dx > dy
    case .sampledRadial(let prepared):
      let dx = Double(x) + 0.5 - prepared.centerX
      let dy = Double(y) + 0.5 - prepared.centerY
      return abs(dx) > abs(dy) * prepared.aspectRatio * prepared.aspectRatio
    case .sampledAngular(let gradient, _):
      let dx =
        Double(x) + 0.5 - (Double(bounds.origin.x) + gradient.center.x * Double(bounds.size.width))
      let dy =
        Double(y) + 0.5 - (Double(bounds.origin.y) + gradient.center.y * Double(bounds.size.height))
      return abs(dy) > abs(dx)
    case .sampledMesh:
      // A mesh can change direction within one patch. Compare both pairs.
      return nil
    }
  }

  func fillSamples(
    _ mode: ResolvedShapeColorMode, bounds: CellRect, x: Int, y: Int,
    tier: GlyphTier
  ) -> FillSamples {
    guard tier >= .basic else {
      return FillSamples(resolveColor(from: mode, bounds: bounds, sampleX: x, sampleY: y))
    }
    func pair(horizontal: Bool) -> FillSamples {
      let offset = horizontal ? Point(x: 0.25, y: 0.5) : Point(x: 0.5, y: 0.25)
      let first = resolveColor(from: mode, bounds: bounds, sampleX: x, sampleY: y, offset: offset)
      let second = resolveColor(
        from: mode, bounds: bounds, sampleX: x, sampleY: y,
        offset: Point(x: 1 - offset.x, y: 1 - offset.y))
      return FillSamples(first, second, horizontal: horizontal)
    }
    if let horizontal = fillAxis(mode, bounds: bounds, x: x, y: y) {
      return pair(horizontal: horizontal)
    }
    let vertical = pair(horizontal: false)
    let horizontal = pair(horizontal: true)
    return horizontal.distance > vertical.distance ? horizontal : vertical
  }
}

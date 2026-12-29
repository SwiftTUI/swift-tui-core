#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import WASILibc
#elseif canImport(ucrt)
  import ucrt
#endif

extension Rasterizer {
  /// Shared physical-pixel geometry for the Braille and tile capsule paths.
  static func capsuleCapParameters(
    subpixelWidth: Int, subpixelHeight: Int, metrics: CellPixelMetrics
  ) -> (isHorizontal: Bool, radiusX: Int, radiusY: Int) {
    let cellWidth = max(1, (Int128(subpixelWidth) + 1) / 2)
    let cellHeight = max(1, (Int128(subpixelHeight) + 3) / 4)
    let pixelWidth = cellWidth * Int128(metrics.width)
    let pixelHeight = cellHeight * Int128(metrics.height)
    let capRadius = min(pixelWidth, pixelHeight) / 2
    // Preserve the inclusive-bound clamp used by the Braille renderer.
    return (
      pixelWidth >= pixelHeight,
      Int(clamping: max(0, capRadius / Int128(max(1, metrics.width / 2)) - 1)),
      Int(clamping: max(0, capRadius / Int128(max(1, metrics.height / 4)) - 1))
    )
  }

  package struct SubpixelRadii: Equatable {
    package let rx: Int
    package let ry: Int
  }

  /// The 2×2 grid samples each quadrant at its center. Measure in cell units
  /// with separate horizontal and vertical radii for physical aspect ratio.
  /// A circle needs at least one cell on either axis to survive sampling.
  struct SolidCurve {
    private let cx: Double
    private let cy: Double
    private let rx: Double
    private let ry: Double
    private let straightX: Double
    private let straightY: Double

    init?(_ geometry: ShapeGeometry, size: CellSize, metrics: CellPixelMetrics) {
      guard size.width > 0, size.height > 0 else { return nil }
      cx = Double(size.width) / 2
      cy = Double(size.height) / 2
      switch geometry {
      case .ellipse:
        rx = cx
        ry = cy
      case .circle, .capsule:
        let aspect =
          metrics.width > 0 && metrics.height > 0
          ? metrics.aspectRatio : CellPixelMetrics.estimated.aspectRatio
        rx = max(0.5, min(cx, cy * aspect))
        ry = max(0.5, min(cy, cx / aspect))
      case .rectangle, .roundedRectangle, .path, .trimmed:
        return nil
      }
      straightX = geometry == .capsule ? cx - rx : 0
      straightY = geometry == .capsule ? cy - ry : 0
    }

    func mask(cellX: Int, cellY: Int) -> UInt16 {
      // Fold onto the center of the nearest cap. For circles and ellipses
      // this is simply the center of the frame.
      func squaredDistance(_ position: Double, straight: Double, radius: Double) -> Double {
        let distance = max(0, abs(position) - straight) / radius
        return distance * distance
      }
      let x = Double(cellX) - cx
      let y = Double(cellY) - cy
      let left = squaredDistance(x + 0.25, straight: straightX, radius: rx)
      let right = squaredDistance(x + 0.75, straight: straightX, radius: rx)
      let top = squaredDistance(y + 0.25, straight: straightY, radius: ry)
      let bottom = squaredDistance(y + 0.75, straight: straightY, radius: ry)
      var mask: UInt16 = 0
      if left + top <= 1 { mask |= 1 }
      if right + top <= 1 { mask |= 2 }
      if left + bottom <= 1 { mask |= 4 }
      if right + bottom <= 1 { mask |= 8 }
      return mask
    }
  }

  /// Inclusive 2×4 sample geometry shared by the painter, tile fills and clips.
  /// A capsule adds a second ellipse and the rectangle joining their centers.
  struct BrailleCurve {
    let rx: Int
    let ry: Int
    let center: CellPoint
    let otherCap: CellPoint?
    let body: CellRect?
    let horizontal: Bool

    init?(_ geometry: ShapeGeometry, size: CellSize, metrics: CellPixelMetrics) {
      let width = SaturatingConversion.multiplying(size.width, 2)
      let height = SaturatingConversion.multiplying(size.height, 4)
      guard width > 0, height > 0 else { return nil }
      let cx = (width - 1) / 2
      let cy = (height - 1) / 2
      switch geometry {
      case .circle, .ellipse:
        let radii =
          geometry == .circle
          ? Rasterizer.subpixelCircleRadii(frameCells: size, metrics: metrics)
          : Rasterizer.subpixelEllipseRadii(frameCells: size, metrics: metrics)
        rx = max(0, radii.rx - 1)
        ry = max(0, radii.ry - 1)
        center = CellPoint(x: cx, y: cy)
        otherCap = nil
        body = nil
        horizontal = false
      case .capsule:
        let cap = Rasterizer.capsuleCapParameters(
          subpixelWidth: width, subpixelHeight: height, metrics: metrics)
        rx = cap.radiusX
        ry = cap.radiusY
        horizontal = cap.isHorizontal
        if horizontal {
          let right = width - 1 - rx
          center = CellPoint(x: rx, y: cy)
          otherCap = CellPoint(x: right, y: cy)
          body =
            right > rx
            ? CellRect(
              origin: .init(x: rx, y: max(0, cy - ry)),
              size: .init(width: right - rx + 1, height: ry > cy ? height : 2 * ry + 1))
            : nil
        } else {
          let bottom = height - 1 - ry
          center = CellPoint(x: cx, y: ry)
          otherCap = CellPoint(x: cx, y: bottom)
          body =
            bottom > ry
            ? CellRect(
              origin: .init(x: max(0, cx - rx), y: ry),
              size: .init(width: rx > cx ? width : 2 * rx + 1, height: bottom - ry + 1))
            : nil
        }
      case .rectangle, .roundedRectangle, .path, .trimmed:
        return nil
      }
    }

    func fill(into canvas: inout BrailleCanvas, offset: CellPoint) {
      func fillEllipse(at point: CellPoint) {
        canvas.fillEllipse(
          centerX: SaturatingConversion.subtracting(point.x, offset.x),
          centerY: SaturatingConversion.subtracting(point.y, offset.y),
          radiusX: rx, radiusY: ry)
      }
      fillEllipse(at: center)
      if let otherCap { fillEllipse(at: otherCap) }
      if let body {
        canvas.fillRect(
          x: body.origin.x - offset.x, y: body.origin.y - offset.y,
          width: body.size.width, height: body.size.height)
      }
    }

    func covers(cellX: Int, cellY: Int) -> Bool {
      let left = SaturatingConversion.multiplying(cellX, 2)
      let top = SaturatingConversion.multiplying(cellY, 4)
      let right = SaturatingConversion.adding(left, 1)
      let bottom = SaturatingConversion.adding(top, 3)
      if let body, left < body.maxX, right >= body.origin.x, top < body.maxY,
        bottom >= body.origin.y
      {
        return true
      }

      // The row closest to the center has the widest span in this cell.
      // Use the painter's exact integer span, including zero-radius axes.
      func intersects(_ point: CellPoint) -> Bool {
        let dy = SaturatingConversion.subtracting(min(max(point.y, top), bottom), point.y)
        guard dy <= ry, dy >= -ry else { return false }
        let span = EllipseRasterization.halfSpan(radiusX: rx, radiusY: ry, offsetY: dy)
        return point.x >= left - span && point.x <= SaturatingConversion.adding(right, span)
      }
      return intersects(center) || otherCap.map(intersects) == true
    }
  }

  /// Given a cell frame and the current cell-pixel metrics, computes the
  /// largest pixel-true circle's radii in Braille sub-pixel units.
  /// Sub-pixel dimensions are `cellPixelMetrics.width / 2` and
  /// `cellPixelMetrics.height / 4`.
  package static func subpixelCircleRadii(
    frameCells: CellSize,
    metrics: CellPixelMetrics
  ) -> SubpixelRadii {
    let subpixelPxWidth = max(1, metrics.width / 2)
    let subpixelPxHeight = max(1, metrics.height / 4)
    let pxWidth = Int128(frameCells.width) * Int128(metrics.width)
    let pxHeight = Int128(frameCells.height) * Int128(metrics.height)
    let diameterPx = max(0, min(pxWidth, pxHeight))
    let radiusPx = diameterPx / 2
    return SubpixelRadii(
      rx: Int(clamping: radiusPx / Int128(subpixelPxWidth)),
      ry: Int(clamping: radiusPx / Int128(subpixelPxHeight))
    )
  }

  /// Converts a frame's pixel semi-axes to Braille sub-pixel units. Both
  /// solid fills and cell masks subtract one for inclusive-bound semantics.
  package static func subpixelEllipseRadii(
    frameCells: CellSize,
    metrics: CellPixelMetrics
  ) -> SubpixelRadii {
    let subpixelPxWidth = max(1, metrics.width / 2)
    let subpixelPxHeight = max(1, metrics.height / 4)
    let halfWidthPx = (Int128(frameCells.width) * Int128(metrics.width)) / 2
    let halfHeightPx = (Int128(frameCells.height) * Int128(metrics.height)) / 2
    return SubpixelRadii(
      rx: Int(clamping: halfWidthPx / Int128(subpixelPxWidth)),
      ry: Int(clamping: halfHeightPx / Int128(subpixelPxHeight))
    )
  }
}

extension BrailleCanvas {
  /// Retains the full shape's parametric samples even at the flat tip of a
  /// long, thin ellipse. Each quadrant is monotone in both coordinates:
  /// search for the steps crossing the viewport and skip runs of identical
  /// rounded samples. Connecting consecutive distinct samples lights exactly
  /// the same dots as walking the entire quadrant.
  mutating func strokeShapeEllipse(
    centerX cx: Int, centerY cy: Int, radiusX rx: Int, radiusY ry: Int
  ) {
    let width = subpixelWidth
    let height = subpixelHeight
    let (sum, overflow) = rx.addingReportingOverflow(ry)
    guard rx > 0, ry > 0, !overflow, sum <= Int.max / 4,
      !ClippedRaster.usesExactOutline(radiusX: rx, radiusY: ry, width: width, height: height)
    else {
      strokeEllipse(centerX: cx, centerY: cy, radiusX: rx, radiusY: ry)
      return
    }
    let steps = 4 * sum
    let quarter = steps / 4
    func sample(_ i: Int) -> CellPoint {
      let angle = (2.0 * .pi) * Double(i) / Double(steps)
      return CellPoint(
        x: SaturatingConversion.adding(cx, Int((Double(rx) * cos(angle)).rounded())),
        y: SaturatingConversion.adding(cy, Int((Double(ry) * sin(angle)).rounded())))
    }
    func first(_ start: Int, _ end: Int, where matches: (CellPoint) -> Bool) -> Int {
      var low = start
      var high = end + 1
      while low < high {
        let middle = low + (high - low) / 2
        if matches(sample(middle)) { high = middle } else { low = middle + 1 }
      }
      return low
    }
    for quadrant in 0..<4 {
      let start = quadrant * quarter
      let end = start + quarter
      let xIncreasing = quadrant >= 2
      let yIncreasing = quadrant == 0 || quadrant == 3
      let xEntry = first(start, end) { xIncreasing ? $0.x >= 0 : $0.x < width }
      let yEntry = first(start, end) { yIncreasing ? $0.y >= 0 : $0.y < height }
      let xExit = first(start, end) { xIncreasing ? $0.x >= width : $0.x < 0 }
      let yExit = first(start, end) { yIncreasing ? $0.y >= height : $0.y < 0 }
      // Include either end of a crossing line even if no endpoint lies inside.
      var index = max(start, max(xEntry, yEntry) - 1)
      let last = min(end, xExit, yExit)
      guard index <= last else { continue }
      var previous = sample(index)
      setPixel(x: previous.x, y: previous.y)
      while index < last {
        index = first(index + 1, last) { $0 != previous }
        guard index <= last else { break }
        let next = sample(index)
        line(from: (previous.x, previous.y), to: (next.x, next.y))
        previous = next
      }
    }
  }
}

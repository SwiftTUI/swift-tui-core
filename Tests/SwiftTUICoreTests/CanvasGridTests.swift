import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph

@Suite("CanvasGrid")
struct CanvasGridTests {
  @Test("CanvasGrid styles report their in-cell subdivisions")
  func subdivisions() {
    #expect(CanvasGrid.braille2x4.subdivisionsX == 2)
    #expect(CanvasGrid.braille2x4.subdivisionsY == 4)
    #expect(CanvasGrid.octant2x4.subdivisionsX == 2)
    #expect(CanvasGrid.octant2x4.subdivisionsY == 4)
    #expect(CanvasGrid.sextant2x3.subdivisionsX == 2)
    #expect(CanvasGrid.sextant2x3.subdivisionsY == 3)
    #expect(CanvasGrid.quadrant2x2.subdivisionsX == 2)
    #expect(CanvasGrid.quadrant2x2.subdivisionsY == 2)
    #expect(CanvasGrid.verticalHalfBlock.subdivisionsX == 1)
    #expect(CanvasGrid.verticalHalfBlock.subdivisionsY == 2)
    #expect(CanvasGrid.horizontalHalfBlock.subdivisionsX == 2)
    #expect(CanvasGrid.horizontalHalfBlock.subdivisionsY == 1)
    #expect(CanvasGrid.fullCell.subdivisionsX == 1)
    #expect(CanvasGrid.fullCell.subdivisionsY == 1)
  }

  @Test("CanvasGridBuffer preserves Braille masks for the default grid")
  func brailleGlyph() {
    var buffer = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .braille2x4)

    buffer.setPixel(x: 0, y: 0)
    buffer.setPixel(x: 1, y: 3)

    let scalar = buffer.character(x: 0, y: 0)?.unicodeScalars.first?.value ?? 0
    #expect(scalar == 0x2800 + 0x81)
  }

  @Test("CanvasGridBuffer packs quadrant block masks")
  func quadrantGlyph() {
    var buffer = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .quadrant2x2)

    buffer.setPixel(x: 0, y: 0)
    buffer.setPixel(x: 1, y: 1)

    #expect(buffer.character(x: 0, y: 0) == "▚")
  }

  @Test("CanvasGridBuffer packs vertical half blocks")
  func verticalHalfBlockGlyphs() {
    var top = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .verticalHalfBlock)
    top.setPixel(x: 0, y: 0)

    var bottom = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .verticalHalfBlock)
    bottom.setPixel(x: 0, y: 1)

    var full = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .verticalHalfBlock)
    full.setPixel(x: 0, y: 0)
    full.setPixel(x: 0, y: 1)

    #expect(top.character(x: 0, y: 0) == "▀")
    #expect(bottom.character(x: 0, y: 0) == "▄")
    #expect(full.character(x: 0, y: 0) == "█")
  }

  @Test("CanvasGridBuffer packs horizontal half blocks")
  func horizontalHalfBlockGlyphs() {
    var left = CanvasGridBuffer(
      size: CellSize(width: 1, height: 1),
      grid: .horizontalHalfBlock
    )
    left.setPixel(x: 0, y: 0)

    var right = CanvasGridBuffer(
      size: CellSize(width: 1, height: 1),
      grid: .horizontalHalfBlock
    )
    right.setPixel(x: 1, y: 0)

    var full = CanvasGridBuffer(
      size: CellSize(width: 1, height: 1),
      grid: .horizontalHalfBlock
    )
    full.setPixel(x: 0, y: 0)
    full.setPixel(x: 1, y: 0)

    #expect(left.character(x: 0, y: 0) == "▌")
    #expect(right.character(x: 0, y: 0) == "▐")
    #expect(full.character(x: 0, y: 0) == "█")
  }

  @Test("CanvasGridBuffer packs full-cell and sextant glyphs")
  func fullCellAndSextantGlyphs() {
    var fullCell = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .fullCell)
    fullCell.setPixel(x: 0, y: 0)
    #expect(fullCell.character(x: 0, y: 0) == "█")

    var sextant = CanvasGridBuffer(size: CellSize(width: 1, height: 1), grid: .sextant2x3)
    sextant.setPixel(x: 0, y: 0)
    #expect(sextant.character(x: 0, y: 0) == Character(UnicodeScalar(0x1FB00)!))

    sextant.setPixel(x: 0, y: 1)
    sextant.setPixel(x: 0, y: 2)
    #expect(sextant.character(x: 0, y: 0) == "▌")
  }

  @Test("Every solid grid mask uses the character named by Unicode 18")
  func solidGridMasks() throws {
    // Suffixes of BLOCK SEXTANT-* and BLOCK OCTANT-* from Unicode 18 NamesList,
    // in code point order. Decode the names independently of the packing code.
    let sextants = """
      1 2 12 3 13 23 123 4 14 24 124 34 134 234 1234 5 15 25 125 35 235 1235 45 145 245 1245 345
      1345 2345 12345 6 16 26 126 36 136 236 1236 46 146 1246 346 1346 2346 12346 56 156 256
      1256 356 1356 2356 12356 456 1456 2456 12456 3456 13456 23456
      """
    let octants = """
      3 23 123 4 14 124 34 134 234 5 15 25 125 135 235 1235 45 145 245 1245 345 1345 2345 12345
      6 16 26 126 36 136 236 1236 146 246 1246 346 1346 2346 12346 56 156 256 1256 356 1356 2356
      12356 456 1456 2456 12456 3456 13456 23456 17 27 127 37 137 237 1237 47 147 247 1247 347
      1347 2347 12347 157 257 1257 357 2357 12357 457 1457 12457 3457 13457 23457 67 167 267
      1267 367 1367 2367 12367 467 1467 2467 12467 3467 13467 23467 123467 567 1567 2567 12567
      3567 13567 23567 123567 4567 14567 24567 124567 34567 134567 234567 1234567 18 28 128 38
      138 238 1238 48 148 248 1248 348 1348 2348 12348 58 158 258 1258 358 1358 2358 12358 458
      1458 2458 12458 3458 13458 23458 123458 168 268 1268 368 2368 12368 468 1468 12468 3468
      13468 23468 568 1568 2568 12568 3568 13568 23568 123568 4568 14568 24568 124568 34568
      134568 234568 1234568 178 278 1278 378 1378 2378 12378 478 1478 2478 12478 3478 13478
      23478 123478 578 1578 2578 12578 3578 13578 23578 123578 4578 14578 24578 124578 34578
      134578 234578 1234578 678 1678 2678 12678 3678 13678 23678 123678 4678 14678 24678 124678
      34678 134678 234678 1234678 15678 25678 125678 35678 235678 1235678 45678 145678 1245678
      1345678 2345678
      """
    let sextantAliases: [Int: Character] = [0: " ", 21: "▌", 42: "▐", 63: "█"]
    let octantAliases: [Int: Character] = [
      0x00: " ", 0x01: "\u{1CEA8}", 0x02: "\u{1CEAB}", 0x03: "\u{1FB82}",
      0x05: "▘", 0x0A: "▝", 0x0F: "▀", 0x14: "\u{1FBE6}", 0x28: "\u{1FBE7}",
      0x3F: "\u{1FB85}", 0x40: "\u{1CEA3}", 0x50: "▖", 0x55: "▌", 0x5A: "▞",
      0x5F: "▛", 0x80: "\u{1CEA0}", 0xA0: "▗", 0xA5: "▚", 0xAA: "▐", 0xAF: "▜",
      0xC0: "▂", 0xF0: "▄", 0xF5: "▙", 0xFA: "▟", 0xFC: "▆", 0xFF: "█",
    ]
    for (grid, first, names, aliases) in [
      (CanvasGrid.sextant2x3, 0x1FB00, sextants, sextantAliases),
      (CanvasGrid.octant2x4, 0x1CD00, octants, octantAliases),
    ] {
      var expected = aliases
      for (index, digits) in names.split(whereSeparator: { $0.isWhitespace }).enumerated() {
        var mask = 0
        for digit in digits {
          let number = try #require(digit.wholeNumberValue)
          mask |= 1 << (number - 1)
        }
        expected[mask] = Character(try #require(UnicodeScalar(first + index)))
      }
      let bits = 2 * grid.subdivisionsY
      try #require(expected.count == 1 << bits)
      for mask in 0..<(1 << bits) {
        var buffer = CanvasGridBuffer(size: .init(width: 1, height: 1), grid: grid)
        for bit in 0..<bits where mask & (1 << bit) != 0 {
          buffer.setPixel(x: bit % 2, y: bit / 2)
        }
        #expect((buffer.character(x: 0, y: 0) ?? " ") == expected[mask], "mask \(mask)")
      }
    }
  }

  @Test("CanvasContext projects continuous cell coordinates into the active grid")
  func contextGridPointProjection() {
    let context = CanvasContext(
      canvas: CanvasGridBuffer(size: CellSize(width: 4, height: 2), grid: .quadrant2x2),
      foreground: .white,
      background: nil
    )
    let pointer = PointerLocation.subCell(
      location: Point(x: 1.75, y: 0.25),
      source: .webPixels,
      metrics: CellPixelMetrics(width: 10, height: 20, source: .reported)
    )

    #expect(context.size == CellSize(width: 4, height: 2))
    #expect(context.gridSample(for: Point(x: 1.75, y: 0.25)) == GridSample(x: 3, y: 0))
    #expect(context.gridSample(for: pointer) == GridSample(x: 3, y: 0))
  }

  // MARK: - Bounded continuous and grid primitives (STUI-753)

  @Test("CanvasContext draws nothing for non-finite geometry, without trapping")
  func contextNonFiniteGeometryDrawsNothing() async {
    await #expect(processExitsWith: .success) {
      var context = brailleGridContext()
      context.strokeEllipse(center: Point(x: 1, y: 1), radiusX: .infinity, radiusY: 1)
      context.strokeCircle(center: Point(x: 1, y: 1), radius: -.infinity)
      context.line(from: Point(x: .nan, y: 0), to: Point(x: 1, y: 1))
      context.line(from: Point(x: 0, y: 0), to: Point(x: .infinity, y: 1))
      context.fillEllipse(center: Point(x: 1, y: 1), radiusX: .nan, radiusY: 1)
      #expect(litGridSamples(context.canvas).isEmpty)
    }
  }

  @Test("CanvasContext treats a NaN radius as unusable instead of a one-sample dot")
  func contextNaNRadiusDrawsNothing() {
    var context = brailleGridContext()
    context.strokeCircle(center: Point(x: 1, y: 1), radius: .nan)
    context.strokeEllipse(center: Point(x: 1, y: 1), radiusX: .nan, radiusY: 1)
    #expect(litGridSamples(context.canvas).isEmpty)
  }

  @Test("CanvasContext huge finite geometry costs the buffer and keeps its direction")
  func contextHugeFiniteGeometryIsBounded() {
    var line = brailleGridContext()
    line.line(from: Point(x: 0, y: 0.1), to: Point(x: 1e300, y: 0.1))
    #expect(litGridSamples(line.canvas) == clippedRasterPixels((0..<8).map { ($0, 0) }))
    var vertical = brailleGridContext()
    vertical.line(from: Point(x: 1.25, y: -1e300), to: Point(x: 1.25, y: 1e300))
    #expect(litGridSamples(vertical.canvas) == clippedRasterPixels((0..<8).map { (2, $0) }))
    let everything = Rect(
      origin: Point(x: -1e300, y: -1e300), size: Size(width: 2e300, height: 2e300))
    var stroked = brailleGridContext()
    stroked.strokeRect(everything)
    #expect(litGridSamples(stroked.canvas).isEmpty)
    var filled = brailleGridContext()
    filled.fillRect(everything)
    #expect(litGridSamples(filled.canvas).count == 64)
    var flat = brailleGridContext()
    flat.fillEllipse(center: .zero, radiusX: 1e300, radiusY: 0)
    #expect(litGridSamples(flat.canvas) == clippedRasterPixels((0..<8).map { ($0, 0) }))
  }

  // STUI-1249: a sloped line whose endpoints both lie far outside the canvas
  // lights the samples of the in-range line with the same exact direction.
  // The diagonal from the Double extremes drew nothing. Dyadic slopes keep the
  // clipped endpoints exact, so the walks agree sample for sample.
  @Test("CanvasContext sloped lines with both endpoints far outside keep their position")
  func contextFarSlopedLinesKeepTheirPosition() {
    func lit(_ start: Point, _ end: Point) -> Set<ClippedRasterPixel> {
      var context = brailleGridContext()
      context.line(from: start, to: end)
      return litGridSamples(context.canvas)
    }
    for (dx, dy) in [(1.0, 1.0), (2.0, 1.0), (1.0, 2.0), (4.0, -1.0)] {
      let near = lit(Point(x: -8 * dx, y: -8 * dy), Point(x: 8 * dx, y: 8 * dy))
      #expect(!near.isEmpty, "direction \(dx), \(dy)")
      for far in [1e300, 0x1p70, 0x1p1020] {
        #expect(
          lit(Point(x: -far * dx, y: -far * dy), Point(x: far * dx, y: far * dy)) == near,
          "direction \(dx), \(dy), far \(far)")
      }
    }
  }

  @Test("CanvasGridBuffer primitives that overhang the buffer match the unclipped walks")
  func gridPrimitivesMatchReference() {
    var random = ClippedRasterReference.Random(state: 0xC0FF_EE11)
    func fresh() -> CanvasGridBuffer {
      CanvasGridBuffer(size: CellSize(width: 3, height: 2), grid: .braille2x4)
    }
    for index in 0..<800 {
      let span = index < 50 ? -1_000...1_000 : -14...22
      let start = (x: random.next(span), y: random.next(span))
      let end = (x: random.next(span), y: random.next(span))
      var buffer = fresh()
      var reference = ClippedRasterReference.Buffer(width: 6, height: 8)
      buffer.line(from: start, to: end)
      reference.line(from: start, to: end)
      #expect(litGridSamples(buffer) == reference.pixels, "line \(start) \(end)")
    }
    for _ in 0..<300 {
      let x = random.next(-14...20)
      let y = random.next(-14...22)
      let width = random.next(-2...24)
      let height = random.next(-2...24)
      var buffer = fresh()
      var reference = ClippedRasterReference.Buffer(width: 6, height: 8)
      buffer.strokeRect(x: x, y: y, width: width, height: height)
      reference.strokeRect(x: x, y: y, width: width, height: height)
      #expect(litGridSamples(buffer) == reference.pixels, "strokeRect \(x) \(y) \(width) \(height)")
      buffer = fresh()
      reference = ClippedRasterReference.Buffer(width: 6, height: 8)
      buffer.fillRect(x: x, y: y, width: width, height: height)
      reference.fillRect(x: x, y: y, width: width, height: height)
      #expect(litGridSamples(buffer) == reference.pixels, "fillRect \(x) \(y) \(width) \(height)")
    }
    for _ in 0..<300 {
      let cx = random.next(-14...20)
      let cy = random.next(-14...22)
      let rx = random.next(-1...16)
      let ry = random.next(-1...16)
      var buffer = fresh()
      var reference = ClippedRasterReference.Buffer(width: 6, height: 8)
      buffer.strokeEllipse(centerX: cx, centerY: cy, radiusX: rx, radiusY: ry)
      reference.gridStrokeEllipse(centerX: cx, centerY: cy, radiusX: rx, radiusY: ry)
      #expect(litGridSamples(buffer) == reference.pixels, "strokeEllipse \(cx) \(cy) \(rx) \(ry)")
      buffer = fresh()
      reference = ClippedRasterReference.Buffer(width: 6, height: 8)
      buffer.fillEllipse(centerX: cx, centerY: cy, radiusX: rx, radiusY: ry)
      reference.fillEllipse(centerX: cx, centerY: cy, radiusX: rx, radiusY: ry)
      #expect(litGridSamples(buffer) == reference.pixels, "fillEllipse \(cx) \(cy) \(rx) \(ry)")
    }
  }
}

/// A 4 x 2 cell Braille context: 8 x 8 grid samples.
private func brailleGridContext() -> CanvasContext {
  CanvasContext(
    canvas: CanvasGridBuffer(size: CellSize(width: 4, height: 2), grid: .braille2x4),
    foreground: .white,
    background: nil
  )
}

/// The lit samples of a Braille-grid buffer.
private func litGridSamples(_ buffer: CanvasGridBuffer) -> Set<ClippedRasterPixel> {
  var lit: Set<ClippedRasterPixel> = []
  for y in 0..<buffer.pixelHeight {
    for x in 0..<buffer.pixelWidth {
      let bit = UInt16(BrailleCell.bitMask(x: x % 2, y: y % 4) ?? 0)
      if buffer.mask(x: x / 2, y: y / 4) & bit != 0 {
        lit.insert(ClippedRasterPixel(x: x, y: y))
      }
    }
  }
  return lit
}

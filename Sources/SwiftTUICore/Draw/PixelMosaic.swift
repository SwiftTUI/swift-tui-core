/// Fits one two-color glyph to a row-major 2×2, 2×3 or 2×4 image tile.
/// Both Canvas and the terminal image fallback use this solver and the
/// existing CanvasGrid alphabet.
package enum PixelMosaic {
  private typealias Sample = SIMD4<Double>

  /// Minimize squared error in premultiplied sRGB and alpha. The mean is
  /// optimal for each fixed group. A missing sample reserves the transparent
  /// group so a small hole is never painted over by a nearby opaque color.
  package static func cell(
    rows: Int, tier: GlyphTier, pixel: (Int, Int) -> Color?
  ) -> CanvasCell? {
    let count = rows * 2
    var values = [Sample]()
    values.reserveCapacity(count)
    var mask = 0
    var sum = Sample.zero
    for index in 0..<count {
      let sample = vector(pixel(index % 2, index / 2))
      values.append(sample)
      if sample.w > 0 {
        mask |= 1 << index
        sum += sample
      }
    }
    guard mask != 0 else { return nil }
    if tier == .ascii {
      return CanvasCell(background: color(sum, count: count))
    }
    if tier < .legacy, rows > 2 {
      // Integrate the original rows over the two quadrant rows. A sextant's
      // middle row contributes half of its area to each.
      return cell(rows: 2, tier: tier) { x, y in
        let outer = values[x + (y == 0 ? 0 : count - 2)]
        let inner = values[x + (y == 0 ? 2 : count - 4)]
        if outer == inner { return color(outer, count: 1) }
        return rows == 3 ? color(outer + outer + inner, count: 3) : color(outer + inner, count: 2)
      }
    }
    let grid: CanvasGrid = rows == 2 ? .quadrant2x2 : rows == 3 ? .sextant2x3 : .octant2x4
    if mask.nonzeroBitCount != count {
      // Do not round a single ink by adding then dividing repeated copies.
      let first = values[mask.trailingZeroBitCount]
      let solid = values.allSatisfy { $0.w == 0 || $0 == first }
      return CanvasCell(
        character: CanvasGridBuffer.glyph(mask: UInt16(mask), grid: grid) ?? " ",
        foreground: solid ? color(first, count: 1) : color(sum, count: mask.nonzeroBitCount))
    }
    // Two-color pixel art is already exact. Preserve the top-left ink and
    // choose the same orientation for the exhaustive search below.
    var exactMask = 1
    var second: Sample?
    var exact = true
    for i in 1..<count {
      if values[i] == values[0] {
        exactMask |= 1 << i
      } else if let second {
        if second != values[i] {
          exact = false
          break
        }
      } else {
        second = values[i]
      }
    }
    if exact {
      guard let second else { return CanvasCell(background: color(values[0], count: 1)) }
      return CanvasCell(
        character: CanvasGridBuffer.glyph(mask: UInt16(exactMask), grid: grid) ?? " ",
        foreground: color(values[0], count: 1), background: color(second, count: 1))
    }

    // Enumerate each partition once in Gray-code order. Adjacent partitions
    // move one sample. Minimize SSE by maximizing the between-group term,
    // |sum(A)|²/|A| + |sum(B)|²/|B|, without rescanning either group.
    var best = -Double.infinity
    var bestMask = 1
    var bestSum = values[0]
    var a = values[0]
    var group = 1
    for step in 0..<(1 << (count - 1)) {
      if step > 0 {
        let bit = step.trailingZeroBitCount + 1
        group ^= 1 << bit
        a += group & (1 << bit) == 0 ? -values[bit] : values[bit]
      }
      let n = group.nonzeroBitCount
      if n == count { continue }
      let b = sum - a
      let score = (a * a).sum() / Double(n) + (b * b).sum() / Double(count - n)
      if score > best {
        best = score
        bestMask = group
        bestSum = a
      }
    }
    let n = bestMask.nonzeroBitCount
    return CanvasCell(
      character: CanvasGridBuffer.glyph(mask: UInt16(bestMask), grid: grid) ?? " ",
      foreground: color(bestSum, count: n), background: color(sum - bestSum, count: count - n))
  }

  private static func vector(_ input: Color?) -> Sample {
    guard let input else { return .zero }
    let color =
      input.profile == .sRGB
      ? input.withFiniteChannels
      : input.withFiniteChannels.converted(to: .sRGB, gamutMapping: .clip)
    return Sample(
      color.red * color.alpha, color.green * color.alpha,
      color.blue * color.alpha, color.alpha)
  }

  private static func color(_ sum: Sample, count: Int) -> Color? {
    guard sum.w > 0 else { return nil }
    return Color(
      red: sum.x / sum.w, green: sum.y / sum.w, blue: sum.z / sum.w,
      alpha: sum.w / Double(count))
  }
}

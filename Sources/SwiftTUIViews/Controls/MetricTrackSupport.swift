import SwiftTUICore

package func progressFraction(
  value: Double,
  total: Double
) -> Double {
  guard !value.isNaN, !total.isNaN else { return 0 }
  guard total > 0 else {
    return value > 0 ? 1 : 0
  }

  let fraction = value / total
  return fraction.isNaN ? 0 : min(max(fraction, 0), 1)
}

package func metricValueString(
  _ value: Double
) -> String {
  guard value.isFinite else { return "0" }
  // One decimal is useful for ordinary counts, but a fixed decimal place
  // cannot describe sub-unit totals. Keep their significant digits.
  let rounded =
    abs(value) >= 1 && (value * 10).isFinite
    ? (value * 10).rounded() / 10 : value
  return trimmedControlString(rounded)
}

package func progressSummaryText(
  value: Double,
  total: Double
) -> String {
  let rawFraction = progressFraction(value: value, total: total)
  let fraction = rawFraction.isFinite ? rawFraction : 0
  guard total.isFinite, total > 0 else {
    return "\(Int((fraction * 100).rounded()))%"
  }
  return "\(metricValueString(fraction * total))/\(metricValueString(total))"
}

package func meterSummaryText(
  value: Double,
  total: Double
) -> String {
  let percentage = Int((progressFraction(value: value, total: total) * 100).rounded())
  return "\(percentage)%"
}

extension StyleEnvironmentSnapshot {
  // A wide glyph would shift the rendered marker away from the slider's input route.
  func metricCell(_ key: WritableKeyPath<ChromeGlyphs.Symbols, Character>) -> String {
    let glyph = chromeGlyphs[dynamicMember: key]
    return Self.isMetricCell(glyph)
      ? String(glyph) : String(ChromeGlyphs.standard(for: glyphTier)[dynamicMember: key])
  }

  func progressRing(fraction: Double) -> String {
    let rings = chromeGlyphs.progressRings
    guard !rings.isEmpty,
      rings.allSatisfy({ $0.count == 1 && $0.first.map(Self.isMetricCell) == true })
    else {
      return Self.ring(in: ChromeGlyphs.standard(for: glyphTier).progressRings, fraction: fraction)
    }
    return Self.ring(in: rings, fraction: fraction)
  }

  private static func ring(in rings: [String], fraction: Double) -> String {
    rings[Int((fraction * Double(rings.count - 1)).rounded())]
  }

  private static func isMetricCell(_ glyph: Character) -> Bool {
    cellWidth(of: glyph) == 1
      && glyph.unicodeScalars.allSatisfy {
        let category = $0.properties.generalCategory
        return category != .control && category != .lineSeparator && category != .paragraphSeparator
      }
  }
}

package func metricTrackString(
  fraction: Double,
  barWidth: Int,
  environment: StyleEnvironmentSnapshot = .init()
) -> (filled: String, empty: String) {
  let segmentCount = max(1, barWidth)
  let normalized = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
  let mark = environment.metricCell(\.progressFill)
  // An authored mark defines a whole cell. Keep it consistent across the bar.
  let tier: GlyphTier = mark == "█" ? environment.glyphTier : .ascii
  let cells = SubcellFill(length: normalized * Double(segmentCount), tier: tier)
  let filled =
    tier == .ascii ? String(repeating: mark, count: cells.count) : String(cells.map(\.glyph))
  return (
    filled: filled,
    empty: String(
      repeating: environment.metricCell(\.metricTrack), count: segmentCount - cells.count)
  )
}

@MainActor
package func isEmptyView<V: View>(
  _ view: V
) -> Bool {
  let erased: Any = view
  return erased is EmptyView
}

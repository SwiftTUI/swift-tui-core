/// Width decisions are scoped to one render. Concurrent scenes can target
/// terminals with different advance rules in the same process.
package struct TextWidthPolicy: Sendable, Hashable {
  package var wideAmbiguous: Bool
  package var joinsEmoji: Bool
  package var narrowVariation: Bool

  package init(wideAmbiguous: Bool = false, joinsEmoji: Bool = true, narrowVariation: Bool = false)
  {
    self.wideAmbiguous = wideAmbiguous
    self.joinsEmoji = joinsEmoji
    self.narrowVariation = narrowVariation
  }

  @TaskLocal package static var current = TextWidthPolicy()
}

package func cellWidth(of character: Character) -> Int {
  let scalars = character.unicodeScalars

  // Fast path: single ASCII scalar covers common terminal text and avoids
  // Unicode property lookups for the hot path.
  let first = scalars.first
  guard let first else {
    return 0
  }
  if first.value < 0x80, scalars.dropFirst().isEmpty {
    return first.value == 0 ? 0 : 1
  }

  // Multi-scalar or non-ASCII width is intentionally approximate: it follows
  // the terminal behavior this renderer has historically depended on for
  // emoji, VS16, East Asian wide ranges, and pure zero-width clusters.
  let policy = TextWidthPolicy.current
  var containsJoiner = false
  var componentColumns = 0
  var containsEmojiPresentation = false
  var containsEmoji = false
  var containsTextPresentation = false
  var containsVS16 = false
  var containsWide = false
  var allZeroWidth = true

  for scalar in scalars {
    if scalar.value == 0x200D { containsJoiner = true }
    if scalar.properties.isEmojiPresentation {
      containsEmojiPresentation = true
    }
    if scalar.properties.isEmoji {
      containsEmoji = true
    }
    if scalar.value == 0xFE0E {
      containsTextPresentation = true
    }
    if scalar.value == 0xFE0F {
      containsVS16 = true
    }
    // Some nonspacing marks (including U+16FE4) have East Asian Width W.
    // A combining mark contributes no columns of its own to the cluster.
    if !isZeroWidthScalar(scalar) {
      allZeroWidth = false
      let category = EastAsianWidth.classify(scalar.value)
      let wide = category.isWide || (policy.wideAmbiguous && category == .ambiguous)
      if wide { containsWide = true }
      if !policy.joinsEmoji && !scalar.properties.isEmojiModifier {
        componentColumns += wide || scalar.properties.isEmojiPresentation ? 2 : 1
      }
    }
  }

  if containsJoiner && containsEmoji && !policy.joinsEmoji {
    return componentColumns
  }
  if containsTextPresentation {
    if containsWide {
      return 2
    }
    return allZeroWidth ? 0 : 1
  }
  if containsEmojiPresentation {
    return 2
  }
  if containsVS16 && containsEmoji {
    return policy.narrowVariation && !containsWide ? 1 : 2
  }
  if containsWide {
    return 2
  }
  if allZeroWidth {
    return 0
  }

  return 1
}

private func isZeroWidthScalar(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.properties.generalCategory {
  case .nonspacingMark, .enclosingMark, .format:
    return true
  default:
    return false
  }
}

extension EastAsianWidth {
  var isWide: Bool {
    self == .wide || self == .fullwidth
  }

  package static func classify(_ codePoint: UInt32) -> Self {
    // The first run starts at zero. Find the last run starting at or before this code point.
    let table = transitions
    var low = 0
    var high = table.count
    while low + 1 < high {
      let middle = low + (high - low) / 2
      if table[middle] >> 3 > codePoint {
        high = middle
      } else {
        low = middle
      }
    }
    return Self(rawValue: UInt8(table[low] & 7)) ?? .neutral
  }
}

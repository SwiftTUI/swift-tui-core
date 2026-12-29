// Compare the production lookup against the uncompressed Unicode property.
// Gaps in EastAsianWidth.txt default to Neutral, including unassigned scalars.
@main
private struct UnicodeWidthConformance {
  static func main() {
    let classes: [Substring: EastAsianWidth] = [
      "N": .neutral, "Na": .narrow, "H": .halfwidth, "A": .ambiguous, "W": .wide, "F": .fullwidth,
    ]
    var expected = Array(repeating: EastAsianWidth.neutral, count: 0x110000)
    while let line = readLine() {
      let fields = line.prefix { $0 != "#" }.split { $0 == " " || $0 == ";" }
      if fields.isEmpty { continue }
      let bounds = fields[0].split(separator: ".")
      let first = Int(bounds.first!, radix: 16)!
      let last = Int(bounds.last!, radix: 16)!
      let width = classes[fields[1]]!
      for code in first...last {
        expected[code] = width
      }
    }
    for (code, width) in expected.enumerated() {
      let actual = EastAsianWidth.classify(UInt32(code))
      precondition(
        actual == width && actual.isWide == (width == .wide || width == .fullwidth),
        "East Asian width mismatch for U+\(String(code, radix: 16)): \(actual), expected \(width)")
    }
    print("\(expected.count) code points, all six East Asian width classes")
  }
}

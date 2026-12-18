// Scripts/check_string_identity.sh builds this file alongside the shipped helper.
// Keep the comparison in its own compilation unit. The loop checks every result.
import Foundation

private typealias Comparison = (String, String) -> Bool
private typealias Pair = (String, String)

private func bytesOnly(_ a: String, _ b: String) -> Bool {
  a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
}

private func buffer(_ a: String, _ b: String) -> Bool {
  let shared =
    a.utf8.withContiguousStorageIfAvailable { lhs in
      b.utf8.withContiguousStorageIfAvailable { lhs.isTriviallyIdentical(to: $0) } ?? false
    } ?? false
  return shared || bytesOnly(a, b)
}

private func verifyRepresentations() {
  var pairs = 0
  func verify(_ a: String, _ b: String) {
    pairs += 1
    precondition(a.hasSameEditingBytes(as: b) == a.utf8.elementsEqual(b.utf8))
    #if NATIVE_REFERENCE
      if #available(macOS 27, *) {
        precondition(a.hasIdenticalStorage(to: b) == a.isTriviallyIdentical(to: b))
      }
    #endif
  }

  let inputs = [
    "", "a", "é", "e\u{301}", "e\u{301}\u{327}", "e\u{327}\u{301}", "👩🏿‍💻", "👩🏽‍🚀",
    "🇸🇪", "العربية", "\r\n", "東", "\0", "\u{FEFF}",
  ]
  for a in inputs {
    for b in inputs { verify(a, b) }
  }
  for part in inputs.dropFirst() {
    for count in Array(0...64) + [127, 128, 129, 512, 2048] {
      let text = String(repeating: part, count: count)
      var copy = text
      let bridge = (text as NSString) as String
      let foreign = NSString(characters: Array(text.utf16), length: text.utf16.count) as String
      let mutable = NSMutableString(string: text)
      let snapshot = mutable as String
      mutable.append("abc")
      let slice = String((":" + text + "#").dropFirst().dropLast())
      let rebuilt = String(decoding: Array(text.utf8), as: UTF8.self)
      for other in [copy, bridge, foreign, snapshot, slice, rebuilt, mutable as String] {
        verify(text, other)
        verify(other, text)
        verify(other, other)
      }
      copy.append("z")
      verify(text, copy)
      copy.removeLast()
      verify(text, copy)
    }
  }
  print("Checked", pairs, "string pairs")
}

@inline(never)
private func batch(_ pairs: [Pair], expected: Bool, count: Int, check: Comparison) -> Double {
  var hits = 0
  let start = DispatchTime.now().uptimeNanoseconds
  for i in 0..<count {
    let pair = pairs[i & 15]
    hits &+= check(pair.0, pair.1) ? 1 : 0
  }
  let elapsed = DispatchTime.now().uptimeNanoseconds - start
  precondition(hits == (expected ? count : 0))
  return Double(elapsed)
}

private func measure(
  _ name: String, size: Int, equal: Bool, makePair: (String) -> Pair
) {
  let pairs = "abcdefghijklmnop".map { makePair(String(repeating: String($0), count: size)) }
  var methods: [(String, Comparison)] = [
    ("production", { $0.hasSameEditingBytes(as: $1) }), ("bytes", bytesOnly), ("buffer", buffer),
  ]
  #if NATIVE_REFERENCE
    if #available(macOS 27, *) {
      methods.append(("native", { $0.isTriviallyIdentical(to: $1) || bytesOnly($0, $1) }))
    }
  #endif

  // Calibrate separately so a full byte scan of a MiB never runs millions of times.
  var counts = [Int]()
  for (_, check) in methods {
    var n = 4
    while n < 1 << 20 && batch(pairs, expected: equal, count: n, check: check) < 500_000 {
      n *= 4
    }
    counts.append(n)
  }
  var samples = Array(repeating: [Double](), count: methods.count)
  for round in 0..<(methods.count * 4) {
    for offset in methods.indices {
      let k = (round + offset) % methods.count
      let ns = batch(pairs, expected: equal, count: counts[k], check: methods[k].1)
      samples[k].append(ns / Double(counts[k]))
    }
  }
  let medians = samples.map { $0.sorted()[$0.count / 2] }
  for (i, method) in methods.enumerated() {
    print(name, size, method.0, medians[i], "ns/comparison")
  }
  // Compare against the same machine's scan. Leave ample headroom for CI noise.
  if name == "shared" {
    precondition(medians[0] * 2 < medians[1], "Lost identity shortcut at \(size) bytes")
    if let native = methods.firstIndex(where: { $0.0 == "native" }) {
      precondition(medians[0] < 2 * medians[native], "Slower than native identity at \(size) bytes")
    }
  }
}

@main
private enum Benchmark {
  static func main() {
    verifyRepresentations()
    for size in [8, 4096, 1 << 20] {
      measure("shared", size: size, equal: true) { ($0, $0) }
    }
    measure("separate", size: 4096, equal: true) {
      ($0, String(decoding: Array($0.utf8), as: UTF8.self))
    }
    measure("short-edit", size: 7, equal: false) { ($0 + "x", $0 + "y") }
    measure("first-edit", size: 4095, equal: false) { ("x" + $0, "y" + $0) }
    measure("last-edit", size: 4095, equal: false) { ($0 + "x", $0 + "y") }
    measure("append", size: 4096, equal: false) { ($0, $0 + "z") }
    measure("normalization", size: 1, equal: false) {
      ($0 + "e\u{301}\u{327}", $0 + "e\u{327}\u{301}")
    }
  }
}

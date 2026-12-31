import Testing

@testable import SwiftTUICore

/// The process-shared render caches must work from any isolation domain, not
/// only the main actor, so sessions on different actors can share them.
@Suite
struct CacheIsolationTests {
  private static let options = TextLayoutOptions(width: 6)

  /// Stands in for one session's isolation domain.
  private actor TextSession {
    func layout(_ cache: TextLayoutCache, texts: [String]) -> [[String]] {
      texts.map { cache.layout(for: $0, options: CacheIsolationTests.options).lines.map(\.text) }
    }

    func layoutShared(_ text: String) -> [String] {
      TextLayoutCache.shared.layout(for: text, options: CacheIsolationTests.options)
        .lines.map(\.text)
    }
  }

  /// Stands in for one session's isolation domain.
  private actor MeshSession {
    func prepare(
      _ cache: PreparedMeshGradientCache,
      input: MeshGradientRasterInput,
      widths: [Int]
    ) -> Int {
      for width in widths {
        _ = cache.prepared(
          for: input,
          bounds: CellRect(origin: .zero, size: .init(width: width, height: 4))
        )
      }
      return widths.count
    }
  }

  @Test("two actors share a text layout cache within its bound")
  func textLayoutCacheAcrossActors() async {
    let capacity = 16
    let cache = TextLayoutCache(capacity: capacity)
    let texts = (0..<200).map { "word \($0) more words \($0 % 7)" }
    let first = TextSession()
    let second = TextSession()

    async let firstLines = first.layout(cache, texts: texts)
    async let secondLines = second.layout(cache, texts: texts.reversed())
    let (a, b) = await (firstLines, secondLines)

    let fresh = TextLayoutCache(capacity: capacity)
    let expected = texts.map { fresh.layout(for: $0, options: Self.options).lines.map(\.text) }
    #expect(a == expected)
    #expect(Array(b.reversed()) == expected)

    let metrics = cache.metrics
    #expect(metrics.lookups == texts.count * 2)
    #expect(metrics.lookups == metrics.hits + metrics.misses)
    #expect(metrics.entries <= capacity)
  }

  @Test("the shared text layout cache serves two actors")
  func sharedTextLayoutCacheAcrossActors() async {
    async let first = TextSession().layoutShared("shared cache text")
    async let second = TextSession().layoutShared("shared cache text")
    let (a, b) = await (first, second)
    #expect(a == b)
    #expect(!a.isEmpty)
  }

  @Test("two actors share the mesh preparation cache within its bound")
  func meshCacheAcrossActors() async {
    let capacity = 4
    let cache = PreparedMeshGradientCache(capacity: capacity)
    let input = MeshGradientRasterInput(
      width: 2,
      height: 2,
      points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
      colors: [.red, .green, .blue, .white],
      background: .black,
      smoothsColors: true,
      colorSpace: .device
    )
    let widths = Array(1...24)
    let first = MeshSession()
    let second = MeshSession()

    async let firstCount = first.prepare(cache, input: input, widths: widths)
    async let secondCount = second.prepare(cache, input: input, widths: widths.reversed())
    let total = await firstCount + secondCount

    let metrics = cache.metrics
    #expect(metrics.lookups == total)
    #expect(metrics.lookups == metrics.hits + metrics.misses)
    #expect(metrics.entries <= capacity)
  }
}

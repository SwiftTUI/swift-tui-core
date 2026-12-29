import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite("Ellipse cell masks at reported pixel metrics")
struct EllipseMetricContainmentTests {
  @Test("Tile fills and clipping use the pixel-corrected ellipse", arguments: 0..<4)
  func tileAndClipMasks(metricIndex: Int) {
    // An ellipse stretches to its cell frame. Varying the host pixel aspect
    // changes its physical proportions without moving the sampled quadrants.
    let (width, height) = [(8, 16), (9, 16), (8, 19), (9, 19)][metricIndex]
    let expected = [
      "  ########  ", "############", "############",
      "############", "############", "  ########  ",
    ]
    var environment = EnvironmentValues()
    environment.cellPixelMetrics = .init(width: width, height: height, source: .reported)
    let tiled = DefaultRenderer().render(
      Ellipse().fill(TileStyle(.init(rows: ["#"]), foreground: Color.white))
        .frame(width: 12, height: 6), context: .init(environmentValues: environment))
    let clipped = DefaultRenderer().render(
      Text(Array(repeating: "############", count: 6).joined(separator: "\n"))
        .clipShape(Ellipse()), context: .init(environmentValues: environment))
    let solid = DefaultRenderer().render(
      Ellipse().fill(Color.white).frame(width: 12, height: 6),
      context: .init(environmentValues: environment))

    #expect(tiled.rasterSurface.cells.map { String($0.map(\.character)) } == expected)
    #expect(clipped.rasterSurface.cells.map { String($0.map(\.character)) } == expected)
    let silhouette = solid.rasterSurface.cells.map { row in
      String(row.map { $0.character == " " ? Character(" ") : Character("#") })
    }
    #expect(silhouette == expected)
  }
}

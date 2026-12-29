import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Returns the number of Braille dots lit in a raster cell, or 0 if
/// the cell does not contain a Braille glyph. Blank cells (`U+2800`)
/// report 0 because the zero-dot Braille glyph has no bits set.
private func brailleDotCount(_ cell: RasterCell) -> Int {
  guard let scalar = cell.character.unicodeScalars.first?.value,
    scalar >= 0x2800,
    scalar <= 0x28FF
  else {
    return 0
  }
  return Int(scalar - 0x2800).nonzeroBitCount
}

private func brailleDotIsLit(_ cell: RasterCell, x: Int, y: Int) -> Bool {
  guard let scalar = cell.character.unicodeScalars.first?.value,
    scalar >= 0x2800,
    scalar <= 0x28FF,
    let mask = BrailleCell.bitMask(x: x, y: y)
  else {
    return false
  }
  return UInt8(scalar - 0x2800) & mask != 0
}

private func filledCellsInRow(_ artifacts: RenderResult, row: Int) -> Int {
  artifacts.rasterSurface.cells[row].filter { $0.character != " " }.count
}

@MainActor
@Suite("Circle, Ellipse, Capsule rendering")
struct CircleEllipseCapsuleTests {

  // MARK: - Circle

  @Test("A filled circle has symmetric quadrant edges and solid interior blocks")
  func circleFillRendersSolid() {
    let result = DefaultRenderer().render(
      Circle().fill(Color.white).frame(width: 10, height: 5))
    #expect(
      result.rasterSurface.cells.map { String($0.map(\.character)) } == [
        " ▗▄████▄▖ ", "▟████████▙", "██████████", "▜████████▛", " ▝▀████▀▘ ",
      ])
  }

  @Test("The shape fill choice reaches a subtree without changing strokes")
  func brailleOptIn() throws {
    let result = DefaultRenderer().render(
      HStack(spacing: 0) {
        Circle().fill(Color.white).frame(width: 10, height: 5)
          .environment(\.shapeFillGlyphs, .braille)
        Circle().fill(Color.white).frame(width: 10, height: 5)
      })
    let cells = result.rasterSurface.cells
    try #require(cells.count == 5 && cells[2].count == 20)
    #expect(cells[2][5].character == "⣿")
    #expect(cells[2][15].character == "█")
    let outline = Circle().stroke(Color.white).frame(width: 10, height: 5)
    let standard = DefaultRenderer().render(outline)
    let dotted = DefaultRenderer().render(outline.environment(\.shapeFillGlyphs, .braille))
    #expect(standard.rasterSurface == dotted.rasterSurface)
    #expect(standard.rasterSurface.cells.joined().contains { brailleDotCount($0) > 0 })
  }

  @Test(
    "Solid, pattern, clip and inset masks agree for thin and ordinary curves",
    arguments: [ShapeFillGlyphs.quadrants, .braille])
  func thinCurves(glyphs: ShapeFillGlyphs) {
    var environment = EnvironmentValues()
    environment.shapeFillGlyphs = glyphs
    func check(_ shape: some Shape, width: Int, height: Int) {
      let tile = TileStyle(.init(rows: ["#"]), foreground: Color.white)
      let text = Array(repeating: String(repeating: "#", count: width), count: height)
        .joined(separator: "\n")
      let solid = DefaultRenderer().render(
        shape.fill(Color.white).frame(width: width, height: height),
        context: .init(environmentValues: environment))
      let tiled = DefaultRenderer().render(
        shape.fill(tile).frame(width: width, height: height),
        context: .init(environmentValues: environment))
      let clipped = DefaultRenderer().render(
        Text(text).clipShape(shape), context: .init(environmentValues: environment))
      let insetBounds = CellRect(origin: .zero, size: .init(width: width + 2, height: height + 2))
      let rasterizer = Rasterizer()
      let inset = (0..<height).map { y in
        (0..<width).map { x in
          rasterizer.shapeContains(
            pointX: x + 1, pointY: y + 1, in: insetBounds, geometry: shape.geometry,
            fillMode: .interior(strokeWidth: 1), glyphs: glyphs)
        }
      }
      let coverage = solid.rasterSurface.cells.map { $0.map { $0.character != " " } }
      let detail = "\(type(of: shape)) \(width)×\(height) \(glyphs)"
      #expect(coverage.joined().contains(true), "\(detail)")
      #expect(
        tiled.rasterSurface.cells.map { $0.map { $0.character == "#" } } == coverage, "\(detail)")
      #expect(
        clipped.rasterSurface.cells.map { $0.map { $0.character == "#" } } == coverage, "\(detail)")
      #expect(inset == coverage, "\(detail)")
    }
    for (width, height) in [(1, 1), (1, 2), (1, 7), (2, 1), (9, 1), (7, 4), (4, 9)] {
      check(Circle(), width: width, height: height)
      check(Ellipse(), width: width, height: height)
      check(Capsule(), width: width, height: height)
    }
  }

  @Test("Circle().fill with zero-sized frame renders nothing without crashing")
  func circleFillEmptyFrame() {
    let artifacts = DefaultRenderer().render(
      Circle().fill(Color.white).frame(width: 0, height: 0),
      context: .init(identity: testIdentity("CircleEmpty"))
    )
    // No cell should be painted.
    for row in artifacts.rasterSurface.cells {
      for cell in row {
        #expect(cell.character == " ")
      }
    }
  }

  @Test("Circle().strokeBorder renders a ring instead of a disc")
  func circleStrokeRendersRing() {
    let fillArtifacts = DefaultRenderer().render(
      Circle().fill(Color.white).frame(width: 10, height: 5),
      context: .init(identity: testIdentity("CircleFillForDiff"))
    )
    let strokeArtifacts = DefaultRenderer().render(
      Circle().strokeBorder(Color.white).frame(width: 10, height: 5),
      context: .init(identity: testIdentity("CircleStrokeForDiff"))
    )
    #expect(fillArtifacts.rasterSurface.cells[2][5].character == "█")
    #expect(strokeArtifacts.rasterSurface.cells[2][5].character == " ")
  }

  // MARK: - Ellipse

  @Test("Ellipse().fill renders into its frame")
  func ellipseFillWideFrame() {
    let artifacts = DefaultRenderer().render(
      Ellipse().fill(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("EllipseWide"))
    )
    #expect(artifacts.rasterSurface.size.width == 20)
    #expect(artifacts.rasterSurface.size.height == 3)
    // The middle row should span the frame.
    #expect(filledCellsInRow(artifacts, row: 1) == 20)
  }

  @Test("Ellipse().fill fills more horizontal cells than Circle in a wide frame")
  func ellipseVsCircleShape() {
    let circleArtifacts = DefaultRenderer().render(
      Circle().fill(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("CircleInWideFrame"))
    )
    let ellipseArtifacts = DefaultRenderer().render(
      Ellipse().fill(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("EllipseInWideFrame"))
    )
    let circleLit = filledCellsInRow(circleArtifacts, row: 1)
    let ellipseLit = filledCellsInRow(ellipseArtifacts, row: 1)
    // An ellipse inscribed in a wide frame should reach the frame's full
    // horizontal extent, while a circle is capped at the short axis.
    #expect(ellipseLit > circleLit)
  }

  @Test("Ellipse().fill in a 1x1 frame renders without crashing")
  func ellipseFillTinyFrame() {
    let artifacts = DefaultRenderer().render(
      Ellipse().fill(Color.white).frame(width: 1, height: 1),
      context: .init(identity: testIdentity("EllipseTiny"))
    )
    #expect(artifacts.rasterSurface.cells[0][0].character == "█")
  }

  // MARK: - Capsule

  @Test("Capsule().fill lights the middle of a wide frame")
  func capsuleFillEnds() {
    let artifacts = DefaultRenderer().render(
      Capsule().fill(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("CapsuleWide"))
    )
    // The middle column of the middle row is well inside the capsule
    // body for a 20x3 frame.
    let middle = artifacts.rasterSurface.cells[1][10]
    #expect(middle.character == "█")
  }

  @Test("Capsule().fill renders in a tall frame without crashing")
  func capsuleTallFrame() {
    let artifacts = DefaultRenderer().render(
      Capsule().fill(Color.white).frame(width: 3, height: 10),
      context: .init(identity: testIdentity("CapsuleTall"))
    )
    #expect(artifacts.rasterSurface.size.width == 3)
    #expect(artifacts.rasterSurface.size.height == 10)
    // The center of a tall capsule body should be lit.
    let middle = artifacts.rasterSurface.cells[5][1]
    #expect(middle.character == "█")
  }

  @Test("Capsule().strokeBorder renders a pill outline, not a solid pill")
  func capsuleStrokeOutline() {
    let fillArt = DefaultRenderer().render(
      Capsule().fill(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("CapsuleFillForDiff"))
    )
    let strokeArt = DefaultRenderer().render(
      Capsule().strokeBorder(Color.white).frame(width: 20, height: 3),
      context: .init(identity: testIdentity("CapsuleStrokeForDiff"))
    )
    #expect(fillArt.rasterSurface.cells[1][10].character == "█")
    #expect(strokeArt.rasterSurface.cells[1][10].character == " ")
  }

  @Test("Capsule().strokeBorder does not draw internal cap seams")
  func capsuleStrokeBorderOmitsInternalCapSeams() {
    let wideArt = DefaultRenderer().render(
      Capsule().strokeBorder(Color.white).frame(width: 16, height: 3),
      context: .init(identity: testIdentity("CapsuleWideStrokeSeams"))
    )
    #expect(!brailleDotIsLit(wideArt.rasterSurface.cells[1][5], x: 0, y: 1))
    #expect(!brailleDotIsLit(wideArt.rasterSurface.cells[1][10], x: 1, y: 1))

    let tallArt = DefaultRenderer().render(
      Capsule().strokeBorder(Color.white).frame(width: 3, height: 8),
      context: .init(identity: testIdentity("CapsuleTallStrokeSeams"))
    )
    #expect(!brailleDotIsLit(tallArt.rasterSurface.cells[1][1], x: 0, y: 0))
    #expect(!brailleDotIsLit(tallArt.rasterSurface.cells[6][1], x: 0, y: 3))
  }
}

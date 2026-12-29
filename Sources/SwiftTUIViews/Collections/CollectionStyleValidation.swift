import SwiftTUICore

extension ResolvedListStyle {
  package var validationProblems: [String] {
    var problems = collectionInsetProblems(contentInsets)
    if let container {
      let maximum = ResolvedAnchoredSurfaceStyle.representableCellCount
      if !(0...maximum).contains(container.insetAmount) {
        problems.append("container.insetAmount must be a nonnegative, representable cell count")
      }
      if case .interior(let width) = container.fillMode, !(0...maximum).contains(width) {
        problems.append("container.fillMode strokeWidth must be nonnegative and representable")
      }
      if case .roundedRectangle(let radius) = container.geometry,
        !(0...maximum).contains(radius)
      {
        problems.append("container cornerRadius must be nonnegative and representable")
      }
    }
    return problems
  }
}

extension ResolvedTableStyle {
  package var validationProblems: [String] {
    var problems = collectionInsetProblems(contentInsets)
    let glyphs = borderGlyphs
    let pens: [(String, BorderSet)] = [
      ("outline", glyphs.outline), ("columns", glyphs.columns),
      ("headerRule", glyphs.headerRule), ("rowRule", glyphs.rowRule),
      ("headerFrame", glyphs.headerFrame ?? .none),
    ]
    for (name, pen) in pens where pen != .none {
      let characters = [
        pen.top, pen.bottom, pen.left, pen.right,
        pen.topLeading, pen.topTrailing, pen.bottomLeading, pen.bottomTrailing,
      ]
      if characters.contains(where: {
        cellWidth(of: $0) != 1 || !collectionSingleLineText(String($0))
      }) {
        problems.append("borderGlyphs.\(name) must use printable single-cell strokes")
      }
    }
    return problems
  }
}

extension ResolvedOutlineStyle {
  package var validationProblems: [String] {
    let fields = [
      ("continuingIndenter", continuingIndenter), ("emptyIndenter", emptyIndenter),
      ("branchConnector", branchConnector), ("leafConnector", leafConnector),
    ]
    return fields.compactMap { name, text in
      collectionSingleLineText(text) ? nil : "\(name) must contain only printable single-line text"
    }
  }
}

private func collectionInsetProblems(_ insets: EdgeInsets) -> [String] {
  let maximum = ResolvedAnchoredSurfaceStyle.representableCellCount
  let values = [insets.top, insets.leading, insets.bottom, insets.trailing]
  return values.allSatisfy { (0...maximum).contains($0) }
    ? [] : ["contentInsets must be nonnegative, representable cell counts"]
}

private func collectionSingleLineText(_ text: String) -> Bool {
  text.allSatisfy { (1...2).contains(cellWidth(of: $0)) }
    && text.unicodeScalars.allSatisfy {
      let category = $0.properties.generalCategory
      return category != .control && category != .lineSeparator && category != .paragraphSeparator
    }
}

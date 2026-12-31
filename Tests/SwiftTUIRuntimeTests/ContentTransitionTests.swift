import Foundation
@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// N0 pins for `ContentTransition` (plan 2026-08-25-004 §4), driven through a
/// real `RunLoop` so the button's `withAnimation` write, the controller's
/// `.textRoll` slot, draw extraction, and the raster all take part.
///
/// The fixture lays out a reference `Text` on row 0 (its foreground is the
/// undimmed colour), the transitioning `Text` on row 1, and the button that
/// flips the string on row 2. A cell is "dimmed" when its resolved
/// foreground differs from the reference cell's: the raster bakes fractional
/// opacity into the foreground colour.
@MainActor
@Suite(.serialized)
struct ContentTransitionTests {

  @Test("opacity transitions keep target geometry when strings have different widths")
  func opacityTargetGeometry() {
    for (old, new) in [("420", "41"), ("ab😀", "xy"), ("a", "abcd"), ("😀", "x"), ("x", "😀")] {
      let roll = TextRollValue(
        previous: old, text: new,
        transition: .init(kind: .opacity), phase: 0.25)
      #expect(roll.renderedText == new)
      #expect(roll.renderedColumns().allSatisfy { $0.opacity == 0.25 })
    }
  }

  private static let bumpLabel = "bump"
  private static let duration: Duration = .milliseconds(600)

  @Test("rich labels preserve phase styles, including a colour-only run change")
  func richOpacity() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 26, height: 5)) {
      StyledTransitionScene(animated: true)
    }
    defer { harness.shutdown() }
    for forward in [true, false] {
      let before = harness.frame.cells
      try harness.press(KeyPress(.character("t")))
      let atWrite = harness.frame.cells
      #expect(atWrite[1][0].style == before[1][0].style)
      #expect(atWrite[0][0].style?.emphasis.contains(.bold) == true)
      _ = try harness.advance(by: .milliseconds(66))
      let outgoing = harness.frame.cells
      #expect(outgoing[0][6].character == (forward ? "P" : "R"))
      #expect(outgoing[0][0].style?.emphasis.contains(.bold) == true)
      #expect(outgoing[1][0].style?.foregroundColor != before[1][0].style?.foregroundColor)
      _ = try harness.advance(by: .milliseconds(66))
      let incoming = harness.frame.cells
      #expect(incoming[0][6].character == (forward ? "R" : "P"))
      #expect(incoming[0][0].style?.emphasis.contains(.bold) == true)
      #expect(incoming[1][0].style?.foregroundColor != outgoing[1][0].style?.foregroundColor)
      _ = try harness.advance(by: .milliseconds(99))
      let end = harness.frame.cells
      #expect(end[1][0].style?.foregroundColor != incoming[1][0].style?.foregroundColor)
      #expect(end[1][0].style?.foregroundColor == end[2][0].style?.foregroundColor)
      #expect(harness.lines[0].hasPrefix(forward ? "Space Resume" : "Space Pause"))
      #expect(harness.nextWake == nil)
    }
  }

  @Test("a live reader samples foreground with its sibling and keeps its width")
  func readerForeground() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 26, height: 5)) {
      StyledTransitionScene(animated: true)
    }
    defer { harness.shutdown() }
    let blue = harness.frame.cells[2][0].style?.foregroundColor
    try harness.press(KeyPress(.character("t")))
    #expect(
      harness.frame.cells[3][0].style?.foregroundColor
        == harness.frame.cells[2][0].style?.foregroundColor)
    _ = try harness.advance(by: .milliseconds(99))
    let mid = harness.frame.cells[2][0].style?.foregroundColor
    #expect(mid != blue)
    #expect(harness.frame.cells[3][0].style?.foregroundColor == mid)
    _ = try harness.advance(by: .milliseconds(132))
    let red = harness.frame.cells[2][0].style?.foregroundColor
    #expect(red != mid && red != blue)
    #expect(harness.frame.cells[3][0].style?.foregroundColor == red)
    try harness.resize(to: .init(width: 18, height: 5))
    #expect(harness.lines[3] == String(repeating: "-", count: 18))
  }

  @Test(
    "unanimated and reduced motion writes cut rich content and reader colour",
    arguments: [false, true])
  func styledImmediate(reduced: Bool) throws {
    let harness = try RunLoopTestHarness(
      size: .init(width: 26, height: 5), motion: reduced ? .reduced : .normal
    ) { StyledTransitionScene(animated: reduced) }
    defer { harness.shutdown() }
    try harness.press(KeyPress(.character("t")))
    let cells = harness.frame.cells
    #expect(harness.lines[0].hasPrefix("Space Resume"))
    #expect(cells[1][0].style?.foregroundColor == cells[2][0].style?.foregroundColor)
    #expect(cells[3][0].style?.foregroundColor == cells[2][0].style?.foregroundColor)
    #expect(harness.nextWake == nil)
  }

  // MARK: - numericText

  @Test("numericText rolls only the changed column and lands on the new string")
  func numericTextRollsTheChangedColumn() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "41", to: "42", transition: .numericText())
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "42")
    #expect(rows.last?.text == "42", "rows: \(rows.map(\.text))")
    #expect(Set(rows.map(\.text)).isSubset(of: ["41", "42"]), "rows: \(rows.map(\.text))")
    #expect(rows.contains { $0.text == "41" }, "the roll must start from the old string")
    #expect(
      rows.contains { $0.text == "42" && $0.dimmed[1] },
      "the changed column dims mid-roll: \(rows)"
    )
    #expect(rows.allSatisfy { !$0.dimmed[0] }, "the unchanged column is untouched: \(rows)")
    #expect(rows.last.map { !$0.dimmed[1] } == true, "the roll ends undimmed: \(rows)")
  }

  @Test("numericText counts up through the intermediate digits")
  func numericTextCountsUp() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "7", to: "0", transition: .numericText())
    }
    defer { harness.shutdown() }

    let digits = try await Self.rowsAfterBump(harness, restingOn: "0").map(\.text)
    Self.expectRun(digits, along: ["7", "8", "9", "0"])
    #expect(digits.contains("8") || digits.contains("9"), "no intermediate digit: \(digits)")
  }

  @Test("numericText(countsDown:) counts down through the intermediate digits")
  func numericTextCountsDown() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "7", to: "0", transition: .numericText(countsDown: true))
    }
    defer { harness.shutdown() }

    let digits = try await Self.rowsAfterBump(harness, restingOn: "0").map(\.text)
    Self.expectRun(digits, along: ["7", "6", "5", "4", "3", "2", "1", "0"])
    #expect(digits.contains("6") || digits.contains("5"), "no intermediate digit: \(digits)")
  }

  @Test("numericText(value:) takes its direction from the sign of the change")
  func numericTextValuePicksDirectionFromTheDelta() async throws {
    let down = try AnimatorRuntimeHarness {
      RollFixture(from: "7", to: "0", fromValue: 7, toValue: 0)
    }
    let downDigits = try await Self.rowsAfterBump(down, restingOn: "0").map(\.text)
    down.shutdown()
    Self.expectRun(downDigits, along: ["7", "6", "5", "4", "3", "2", "1", "0"])
    #expect(downDigits.contains("6") || downDigits.contains("5"), "digits: \(downDigits)")

    let up = try AnimatorRuntimeHarness {
      RollFixture(from: "7", to: "0", fromValue: 7, toValue: 10)
    }
    defer { up.shutdown() }
    let upDigits = try await Self.rowsAfterBump(up, restingOn: "0").map(\.text)
    Self.expectRun(upDigits, along: ["7", "8", "9", "0"])
    #expect(upDigits.contains("8") || upDigits.contains("9"), "digits: \(upDigits)")
  }

  @Test("a length change lays out at the new width from the first tick")
  func lengthChangeLaysOutAtTheNewWidth() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "99", to: "100", transition: .numericText())
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "100").drop { $0.text == "99" }
    #expect(rows.last?.text == "100", "rows: \(rows.map(\.text))")
    #expect(
      rows.allSatisfy { $0.text.count == 3 && $0.text.first == "1" },
      "every post-write frame is three columns wide with the added column present: \(rows.map(\.text))"
    )
    #expect(
      rows.contains { $0.text == "199" || $0.text == "100" && $0.dimmed[1] },
      "the shared columns roll: \(rows)"
    )
  }

  @Test("non-digit columns cross-fade while digit columns roll")
  func nonDigitColumnsCrossFade() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "1,5", to: "2.5", transition: .numericText())
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "2.5")
    #expect(rows.last?.text == "2.5", "rows: \(rows.map(\.text))")
    let separators = rows.map { String($0.text.dropFirst().prefix(1)) }
    Self.expectRun(separators, along: [",", "."])
    #expect(
      rows.allSatisfy { $0.text.last == "5" && !$0.dimmed[2] }, "the suffix is untouched: \(rows)")
    #expect(
      rows.allSatisfy { ["1", "2"].contains($0.text.first.map(String.init)) }, "rows: \(rows)")
    #expect(
      rows.contains { $0.dimmed[1] }, "the separator column dims through the cross-fade: \(rows)")
  }

  // MARK: - opacity, identity, and the cut cases

  @Test("opacity dims the old string out and the new string in, never a mix")
  func opacityCrossFadesTheWholeString() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "41", to: "42", transition: .opacity)
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "42")
    #expect(rows.last?.text == "42", "rows: \(rows.map(\.text))")
    Self.expectRun(rows.map(\.text), along: ["41", "42"])
    #expect(
      rows.contains { $0.text == "41" && $0.dimmed[0] && $0.dimmed[1] }, "old string dims: \(rows)")
    #expect(
      rows.contains { $0.text == "42" && $0.dimmed[0] && $0.dimmed[1] },
      "new string dims in: \(rows)")
    #expect(rows.last.map { !$0.dimmed[0] && !$0.dimmed[1] } == true, "ends undimmed: \(rows)")
  }

  @Test("identity cuts inside an animated transaction")
  func identityCuts() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "41", to: "42", transition: .identity)
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "42")
    Self.expectRun(rows.map(\.text), along: ["41", "42"])
    #expect(rows.last?.text == "42", "rows: \(rows)")
    #expect(rows.allSatisfy { !$0.dimmed.contains(true) }, "a cut never dims: \(rows)")
  }

  @Test("an unanimated write cuts")
  func unanimatedWriteCuts() async throws {
    let harness = try AnimatorRuntimeHarness {
      RollFixture(from: "41", to: "42", transition: .numericText(), animation: nil)
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "42")
    Self.expectRun(rows.map(\.text), along: ["41", "42"])
    #expect(rows.last?.text == "42", "rows: \(rows)")
    #expect(rows.allSatisfy { !$0.dimmed.contains(true) }, "a cut never dims: \(rows)")
  }

  @Test("reduce motion snaps to the new string")
  func reduceMotionSnaps() async throws {
    let harness = try AnimatorRuntimeHarness(motion: .reduced) {
      RollFixture(from: "41", to: "42", transition: .numericText())
    }
    defer { harness.shutdown() }

    let rows = try await Self.rowsAfterBump(harness, restingOn: "42")
    Self.expectRun(rows.map(\.text), along: ["41", "42"])
    #expect(rows.last?.text == "42", "rows: \(rows)")
    #expect(rows.allSatisfy { !$0.dimmed.contains(true) }, "a cut never dims: \(rows)")
  }

  // MARK: - Support

  /// Row 1 of every surface presented after the button write, as text plus a
  /// per-column "dimmed" flag against the reference row.
  ///
  /// The wait is on the transition's rest state — `restingOn` shown with no
  /// column dimmed — rather than on a fixed span of wall clock. A starved
  /// driver delivers fewer animation frames per millisecond than an idle one,
  /// so a wall-clock hold returned mid-roll whenever the machine was busy (the
  /// release soundness lane runs the whole suite in parallel; every roll pin
  /// failed there while passing locally). A roll that never reaches rest now
  /// raises the harness timeout, which names the stall instead of leaving a
  /// half-finished frame to fail an unrelated expectation.
  private static func rowsAfterBump(
    _ harness: AnimatorRuntimeHarness<RollFixture>,
    restingOn finalText: String
  ) async throws -> [ObservedRow] {
    let before = harness.surfaces.count
    try harness.clickText(bumpLabel)
    try await harness.wait(until: {
      guard harness.surfaces.count > before, let last = harness.surfaces.last else {
        return false
      }
      let row = ObservedRow(last)
      return row.text == finalText && !row.dimmed.contains(true)
    })
    let observed = harness.surfaces.dropFirst(before).map(ObservedRow.init)
    try #require(!observed.isEmpty, "no frame was presented after the write")
    return Array(observed)
  }

  /// `values` must walk `path` forward without ever stepping back.
  private static func expectRun(
    _ values: [String], along path: [String],
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    var cursor = 0
    for value in values {
      guard let index = path.firstIndex(of: value) else {
        Issue.record(
          "\(value) is not on the path \(path): \(values)", sourceLocation: sourceLocation)
        return
      }
      if index < cursor {
        Issue.record("\(values) steps back along \(path)", sourceLocation: sourceLocation)
        return
      }
      cursor = index
    }
  }
}

private struct ObservedRow: CustomStringConvertible {
  var text: String
  var dimmed: [Bool]

  init(_ surface: RasterSurface) {
    let reference = surface.cells[0][0].style?.foregroundColor
    let cells = surface.cells[1].prefix { $0.character != " " }
    text = String(cells.map(\.character))
    dimmed = cells.map { $0.style?.foregroundColor != reference }
  }

  var description: String {
    "\(text)\(dimmed.map { $0 ? "*" : "." }.joined())"
  }
}

/// Row 0: the undimmed reference. Row 1: the transitioning text. Row 2: the
/// button whose action flips the string (inside `withAnimation` unless
/// `animation` is nil).
@MainActor
private struct RollFixture: @MainActor View {
  var from: String
  var to: String
  var transition: ContentTransition
  var animation: Animation?
  var fromValue: Double?
  var toValue: Double?
  @State private var showsTarget = false

  init(
    from: String,
    to: String,
    transition: ContentTransition,
    animation: Animation? = .linear(duration: .milliseconds(600))
  ) {
    self.from = from
    self.to = to
    self.transition = transition
    self.animation = animation
  }

  /// The `numericText(value:)` form: the value flips with the string.
  init(from: String, to: String, fromValue: Double, toValue: Double) {
    self.from = from
    self.to = to
    self.transition = .numericText(value: fromValue)
    self.animation = .linear(duration: .milliseconds(600))
    self.fromValue = fromValue
    self.toValue = toValue
  }

  private var effectiveTransition: ContentTransition {
    if let fromValue, let toValue {
      return .numericText(value: showsTarget ? toValue : fromValue)
    }
    return transition
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("ref")
      Text(showsTarget ? to : from)
        .contentTransition(effectiveTransition)
      Button("bump") {
        if let animation {
          withAnimation(animation) { showsTarget = true }
        } else {
          showsTarget = true
        }
      }
    }
  }
}

private struct StyledTransitionScene: View {
  let animated: Bool
  @State private var changed = false

  var body: some View {
    let label = changed ? "Resume" : "Pause"
    let colour = changed ? Color.red : .blue
    VStack(alignment: .leading, spacing: 0) {
      Text("\(Text("Space").bold()) \(label)").contentTransition(.opacity)
      // Resolved strong and emphasis runs as supplied by a Markdown renderer.
      Text("\(Text("strong").bold().foregroundStyle(colour)) \(Text("em").italic())")
        .contentTransition(.opacity)
      Text("sibling").foregroundStyle(colour)
      GeometryReader { proxy in
        Text(String(repeating: "-", count: proxy.size.width)).foregroundStyle(colour)
      }.frame(height: 1)
      Text("toggle").focusable().onKeyPress(.character("t")) { _ in
        if animated {
          withAnimation(.linear(duration: .milliseconds(200))) { changed.toggle() }
        } else {
          changed.toggle()
        }
        return .handled
      }
    }
  }
}

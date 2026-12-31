@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Byte-exact pins of the list and table treatments the A1 List/Table style
/// split must preserve (control-style plan 2026-08-12-002).
///
/// These surfaces were captured before the split. They must not change when
/// `ListStyle` is rewritten and `Table` stops reading `listStyle`; the table
/// fixture that authored `.listStyle` on an ancestor migrates to the
/// equivalent `tableStyle` per the proposal's mapping while keeping the same
/// pinned output.
@MainActor
@Suite
struct CollectionStyleCharacterizationTests {
  /// Renders at a fixed proposal and normalizes trailing blank space, which
  /// is not part of the styling under pin and would make the literals
  /// fragile to whitespace-trimming tooling.
  private func normalizedSurface(
    _ view: some View,
    identity: String,
    width: Int = 30,
    height: Int = 14
  ) -> String {
    let artifacts = DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity(identity), applyEnvironmentValues: false),
      proposal: .init(width: .finite(width), height: .finite(height))
    )
    var lines = artifacts.rasterSurface.lines.map { line in
      var trimmed = Substring(line)
      while trimmed.last == " " {
        trimmed.removeLast()
      }
      return String(trimmed)
    }
    while lines.last?.isEmpty == true {
      lines.removeLast()
    }
    return lines.joined(separator: "\n")
  }

  private var listRows: some View {
    List {
      Text("Alpha")
      Text("Beta")
      Text("Gamma")
    }
  }

  private var table: some View {
    Table(0..<2, id: \.self, columns: [.init("Value", width: 8)]) { row in
      Text("Row \(row)")
    }
  }

  private static let roundedList = """
    ╭────────────────────────────╮
    │  Alpha                     │
    │  Beta                      │
    │  Gamma                     │
    ╰────────────────────────────╯
    """

  private static let separatorList = """
      Alpha
    ──────────────────────────────
      Beta
    ──────────────────────────────
      Gamma
    """

  private static let roundedTable = """
    ╭──────────╮
    │ Value    │
    ├──────────┤
    │ Row 0    │
    │ Row 1    │
    ╰──────────╯
    """

  private static let squareTable = """
    ┌──────────┐
    │ Value    │
    ├──────────┤
    │ Row 0    │
    ├──────────┤
    │ Row 1    │
    └──────────┘
    """

  @Test("the automatic list renders the rounded grouped container")
  func automaticListRendersRoundedContainer() {
    #expect(normalizedSurface(listRows, identity: "CharListAutomatic") == Self.roundedList)
  }

  @Test("the plain list renders row separators without container chrome")
  func plainListRendersSeparators() {
    #expect(
      normalizedSurface(listRows.listStyle(.plain), identity: "CharListPlain")
        == Self.separatorList
    )
  }

  @Test("the inset-grouped list matches the automatic treatment")
  func insetGroupedListMatchesAutomatic() {
    #expect(
      normalizedSurface(listRows.listStyle(.insetGrouped), identity: "CharListInset")
        == Self.roundedList
    )
  }

  @Test("Table presets derive their mixed weights and ASCII fallbacks from strokes")
  func tableStrokePresets() {
    let table = Table(0..<2, id: \.self, columns: [.init("A", width: 1), .init("B", width: 1)]) {
      row in
      Text(row == 0 ? "1" : "3")
      Text(row == 0 ? "2" : "4")
    }
    let presets: [(AnyTableStyle, [String])] = [
      (
        .grid,
        ["╭───┬───╮", "│ A │ B │", "├───┼───┤", "│ 1 │ 2 │", "├───┼───┤", "│ 3 │ 4 │", "╰───┴───╯"]
      ),
      (
        .heavyHeader,
        ["┏━━━┳━━━┓", "┃ A ┃ B ┃", "┡━━━╇━━━┩", "│ 1 │ 2 │", "│ 3 │ 4 │", "└───┴───┘"]
      ),
      (
        .doubleHeader,
        ["┌───┬───┐", "│ A │ B │", "╞═══╪═══╡", "│ 1 │ 2 │", "│ 3 │ 4 │", "└───┴───┘"]
      ),
      (
        .heavyOutline,
        ["┏━━━┯━━━┓", "┃ A │ B ┃", "┠───┼───┨", "┃ 1 │ 2 ┃", "┃ 3 │ 4 ┃", "┗━━━┷━━━┛"]
      ),
      (.headerRule, [" A   B", "───────", " 1   2", " 3   4"]),
      (.minimal, [" A   B", " 1   2", " 3   4"]),
    ]
    for (style, lines) in presets {
      let view = table.tableStyle(style)
      #expect(normalizedSurface(view, identity: style.description) == lines.joined(separator: "\n"))
      let ascii = normalizedSurface(
        view.environment(\.glyphTier, .ascii), identity: style.description + "ASCII")
      #expect(ascii.allSatisfy { $0.isASCII })
      #expect(ascii.split(separator: "\n").count == lines.count)
    }
  }

  @Test("the automatic table renders the rounded inset treatment")
  func automaticTableRendersRoundedTreatment() {
    #expect(normalizedSurface(table, identity: "CharTableAutomatic") == Self.roundedTable)
  }

  @Test("the square-bordered table treatment renders plain glyphs")
  func borderedTableRendersSquareGlyphs() {
    #expect(
      normalizedSurface(table.tableStyle(.bordered), identity: "CharTablePlain")
        == Self.squareTable
    )
  }

  @Test("the inset table treatment matches the automatic treatment")
  func insetTableMatchesAutomatic() {
    #expect(
      normalizedSurface(table.tableStyle(.inset), identity: "CharTableInset")
        == Self.roundedTable
    )
  }

  @Test("an ancestor listStyle no longer styles a table")
  func ancestorListStyleDoesNotStyleTable() {
    // The A1 split's deliberate behavior change: `.listStyle` styles lists
    // only, so a table under an ancestor list style renders the automatic
    // table treatment. This is the silent-revert case the migration audit
    // exists for — the compiler cannot flag these sites.
    #expect(
      normalizedSurface(table.listStyle(.plain), identity: "CharTableRevert")
        == Self.roundedTable
    )
  }

  @Test("a nearer tableStyle overrides an ancestor and does not leak to siblings")
  func nearestTableStyleWinsAndStaysScoped() {
    let pair = VStack(spacing: 0) {
      table.tableStyle(.bordered).frame(height: 7)
      table.frame(height: 7)
    }
    .tableStyle(.inset)
    let rendered = normalizedSurface(
      pair,
      identity: "CharTableScoping",
      width: 30,
      height: 20
    )
    #expect(rendered == Self.squareTable + "\n" + Self.roundedTable)
  }
}

extension CollectionStyleCharacterizationTests {
  private enum Paints: ListStyle, TableStyle {
    case native, surfaceOnly, custom, plain

    var snapshotLabel: String { "CollectionPaints" }

    func resolveStyle(for configuration: ListStyleConfiguration) -> ResolvedListStyle {
      var style = self == .plain ? ResolvedListStyle.plain : .insetGrouped
      if self != .native { style.containerBackgroundStyle = .color(.white) }
      if self == .custom || self == .plain {
        style.selectedRowForegroundStyle = .color(.blue)
        style.selectedRowBackgroundStyle = .color(.cyan)
        style.selectedRowMarkerStyle = .color(.red)
      }
      return style
    }

    func resolveStyle(for configuration: TableStyleConfiguration) -> ResolvedTableStyle {
      var style = ResolvedTableStyle.inset
      style.headerForegroundStyle = .color(.black)
      style.headerBackgroundStyle = .color(.yellow)
      if self != .native { style.bodyBackgroundStyle = .color(.white) }
      if self == .custom {
        style.selectedRowForegroundStyle = .color(.blue)
        style.selectedRowBackgroundStyle = .color(.cyan)
      }
      return style
    }
  }

  private struct PaintFixture: View {
    var table: Bool
    var paints: Paints
    @State var selection: Int? = 0

    var body: some View {
      VStack(spacing: 0) {
        if table {
          Table(
            0..<2, id: \.self, selection: $selection, columns: [.init("Header", width: 8)]
          ) { row in
            Text(row == 0 ? "Alpha" : "Beta").foregroundStyle(Color.black)
          }
          .tableStyle(paints)
        } else {
          List(0..<2, id: \.self, selection: $selection) { row in
            Text(row == 0 ? "Alpha" : "Beta").foregroundStyle(Color.black)
          }
          .listStyle(paints)
        }
        Button("Leave") {}
        Text("selection \(selection ?? -1)")
      }
      .background(Color.white)
    }
  }

  private func paint(_ glyph: Character, in frame: RasterSurface) throws -> ResolvedTextStyle {
    try #require(frame.cells.joined().first { $0.character == glyph }?.style)
  }

  @Test("A plain list can highlight a focused row without a selection")
  func plainListFocus() throws {
    let id = testIdentity("PlainListFocus")
    var environment = EnvironmentValues()
    environment.focusedIdentity = listRowIdentity(for: id, rowIndex: 1)
    let frame = DefaultRenderer().render(
      List(selection: .constant(nil as Int?)) {
        Text("Alpha").foregroundStyle(.black).tag(0)
        Text("B\(Text("eta").bold())").tag(1)
      }
      .id(id)
      .listStyle(Paints.plain),
      context: .init(identity: testIdentity("Root"), environmentValues: environment),
      proposal: .init(width: 12, height: 5)
    ).rasterSurface
    #expect(try paint("A", in: frame).backgroundColor == .white)
    #expect(try paint("B", in: frame).backgroundColor == .cyan)
    let rich = try paint("e", in: frame)
    #expect(rich.foregroundColor == .blue)
    #expect(rich.emphasis.contains(.bold))
    #expect(try paint("▌", in: frame).foregroundColor == .red)
  }

  @Test("A table paints each selected row and leaves ordinary row paints intact")
  func selectedTableRows() throws {
    let id = testIdentity("TableSelection")
    var environment = EnvironmentValues()
    environment.focusedIdentity = id
    let frame = DefaultRenderer().render(
      Table(selection: .constant(Set([0, 2])), columns: [.init("Header", width: 8)]) {
        TableRow { Text("Alpha") }.tag(0)
        TableRow { Text("Beta") }.tag(1)
          .listRowBackground(Color.green)
          .listRowForegroundStyle(Color.black)
        TableRow { Text("Charlie") }.tag(2)
      }
      .id(id)
      .tableStyle(Paints.custom),
      context: .init(identity: testIdentity("Root"), environmentValues: environment),
      proposal: .init(width: 18, height: 11)
    ).rasterSurface
    for glyph: Character in ["A", "C"] {
      let selected = try paint(glyph, in: frame)
      #expect(selected.foregroundColor == .blue)
      #expect(selected.backgroundColor == .cyan)
    }
    let other = try paint("B", in: frame)
    #expect(other.foregroundColor == .black)
    #expect(other.backgroundColor == .green)
    #expect(try paint("─", in: frame).backgroundColor == .white)
  }

  @Test(
    "Collection paints follow selection and focus on a light app surface", arguments: [true, false])
  func selectionPaint(table: Bool) throws {
    func frames(_ paints: Paints) throws -> [RasterSurface] {
      let harness = try RunLoopTestHarness(size: .init(width: 18, height: 12)) {
        PaintFixture(table: table, paints: paints)
      }
      defer { harness.shutdown() }
      let initial = harness.frame
      try harness.press(KeyPress(.arrowDown))
      let moved = harness.frame
      #expect(moved.lines.joined().contains("selection 1"))
      try harness.press(KeyPress(.tab))
      return [initial, moved, harness.frame]
    }
    let native = try frames(.native)
    let surfaceOnly = try frames(.surfaceOnly)
    let custom = try frames(.custom)
    try #require(native.count == custom.count && surfaceOnly.count == custom.count)
    for (index, frame) in custom.enumerated() {
      let focused = index != 2
      let selected: Character = index == 0 ? "A" : "B"
      let other: Character = index == 0 ? "B" : "A"
      #expect(frame.lines == native[index].lines)
      let highlight = try paint(selected, in: frame)
      #expect(highlight.foregroundColor == (focused ? .blue : .black))
      #expect(highlight.backgroundColor == (focused ? .cyan : .white))
      let unselected = try paint(other, in: frame)
      #expect(unselected.foregroundColor == .black)
      #expect(unselected.backgroundColor == .white)
      let partial = try paint(selected, in: surfaceOnly[index])
      #expect(partial.foregroundColor == .black)
      if focused {
        let original = try paint(selected, in: native[index])
        #expect(partial.backgroundColor == original.backgroundColor)
      } else {
        #expect(partial.backgroundColor == .white)
      }
      if table {
        let header = try paint("H", in: frame)
        #expect(header.foregroundColor == .black)
        #expect(header.backgroundColor == .yellow)
        // Native borders resolve against the surface behind them.
        let border = try paint("╭", in: surfaceOnly[index])
        #expect(try paint("╭", in: frame) == border)
      } else {
        #expect(try paint("▌", in: frame).foregroundColor == .red)
        let original = try paint("▌", in: native[index])
        #expect(try paint("▌", in: surfaceOnly[index]).foregroundColor == original.foregroundColor)
      }
    }
  }
}

extension CollectionStyleCharacterizationTests {
  @MainActor
  private final class RowBuilds {
    var count = 0
    var indices: Set<Int> = []
  }

  @MainActor
  private struct HighlightScene: @MainActor View {
    let table: Bool
    let animatedArrows: Bool
    let hideFocus: Bool
    let builds: RowBuilds
    var native = false
    @State private var selection: Int? = 0
    @FocusState private var elsewhere: Bool

    private var timing: Animation { .linear(duration: .milliseconds(330)) }

    private func row(_ index: Int) -> some View {
      builds.count += 1
      builds.indices.insert(index)
      return Text(index == 0 ? "A" : index == 1 ? "B" : index == 2 ? "C" : "r\(index)")
        .foregroundStyle(Color.black)
    }

    var body: some View {
      if animatedArrows {
        scene.animation(timing, value: selection)
      } else {
        scene
      }
    }

    private var scene: some View {
      VStack(spacing: 0) {
        Group {
          if table {
            Table(
              0..<1_000, id: \.self, selection: $selection, columns: [.init("Header", width: 8)]
            ) {
              row($0)
            }
            .tableStyle(native ? Paints.native : .custom)
          } else {
            List(0..<1_000, id: \.self, selection: $selection) { row($0) }
              .listStyle(native ? Paints.native : .plain)
          }
        }
        .focusEffectDisabled(hideFocus)
        .onKeyPress(.character("p")) { _ in
          withAnimation(timing) { selection = 1 }
          return .handled
        }
        .onKeyPress(.character("l")) { _ in
          withAnimation(timing) { elsewhere = true }
          return .handled
        }
        Button("Leave") {}.focused($elsewhere)
        Text("selected \(selection ?? -1)")
      }
      .background(Color.white)
    }
  }

  @Test("Scaling or subtracting away the last highlight leaves no row entries")
  func zeroHighlight() {
    var highlight = CollectionHighlight(indices: [1, 3]) { testIdentity("row-\($0)") }
    #expect(highlight.amounts { testIdentity("row-\($0)") } == [1: 1, 3: 1])
    #expect(highlight.amounts { testIdentity("row-\(4 - $0)") } == nil)
    #expect(highlight - highlight == .zero)
    highlight.scale(by: 0)
    #expect(highlight == .zero)
  }

  @Test("The native row fill fades over the underlying surface", arguments: [false, true])
  func nativeHighlight(table: Bool) throws {
    let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
      HighlightScene(
        table: table, animatedArrows: true, hideFocus: false, builds: RowBuilds(), native: true)
    }
    defer { h.shutdown() }
    let selected = try paint("A", in: h.frame).backgroundColor
    let idle = try paint("B", in: h.frame).backgroundColor
    #expect(selected != idle)
    try h.press(.init(.arrowDown))
    try h.advance(by: .milliseconds(165))
    for glyph: Character in ["A", "B"] {
      let fill = try paint(glyph, in: h.frame).backgroundColor
      #expect(fill != selected && fill != idle)
    }
    try h.advance(by: .milliseconds(198))
    #expect(try paint("A", in: h.frame).backgroundColor == idle)
    #expect(try paint("B", in: h.frame).backgroundColor == selected)
    #expect(h.nextWake == nil)
  }

  @Test(
    "An animated selection moves both row paints while the binding and marker move immediately",
    arguments: [false, true], [false, true])
  func animatedHighlight(table: Bool, reduced: Bool) throws {
    let builds = RowBuilds()
    let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
      HighlightScene(table: table, animatedArrows: true, hideFocus: false, builds: builds)
        .environment(\.accessibilityPreferences.reduceMotion, reduced)
    }
    defer { h.shutdown() }
    func paints() throws -> [ResolvedTextStyle] {
      try [paint("A", in: h.frame), paint("B", in: h.frame)]
    }
    let initial = try paints()
    #expect(initial[0].backgroundColor == .cyan && initial[0].foregroundColor == .blue)
    #expect(initial[1].backgroundColor == .white && initial[1].foregroundColor == .black)
    try h.press(.init(.arrowDown))
    #expect(h.lines.joined().contains("selected 1"))
    if !table { #expect(h.lines.contains { $0.contains("▌ B") }) }
    let first = try paints()
    try h.advance(by: .milliseconds(165))
    let middle = try paints()
    try h.advance(by: .milliseconds(198))
    let settled = try paints()
    for index in initial.indices {
      #expect(settled[index].foregroundColor == initial[1 - index].foregroundColor)
      #expect(settled[index].backgroundColor == initial[1 - index].backgroundColor)
      #expect(first[index] == initial[index])
      if reduced {
        // Reduced selection feedback finishes within 100 ms.
        #expect(middle[index] == settled[index])
      } else {
        let foreground = try #require(middle[index].foregroundColor)
        let background = try #require(middle[index].backgroundColor)
        #expect(foreground != .black && foreground != .blue)
        #expect(background != .white && background != .cyan)
      }
    }
    #expect(h.nextWake == nil)
    #expect(builds.indices.count < 60)
    #expect(builds.count <= h.frameCount * 12)
  }

  @Test(
    "A second arrow retargets the displayed highlight and scrolling leaves no old fill",
    arguments: [false, true])
  func retargetHighlight(table: Bool) throws {
    let builds = RowBuilds()
    let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
      HighlightScene(table: table, animatedArrows: true, hideFocus: false, builds: builds)
    }
    defer { h.shutdown() }
    try h.press(.init(.arrowDown))
    try h.advance(by: .milliseconds(132))
    let first = try paint("A", in: h.frame)
    #expect(first.backgroundColor != .white && first.backgroundColor != .cyan)
    try h.press(.init(.arrowDown))
    #expect(h.lines.joined().contains("selected 2"))
    #expect(try paint("A", in: h.frame) == first)
    try h.advance(by: .milliseconds(363))
    for glyph: Character in ["A", "B"] {
      #expect(try paint(glyph, in: h.frame).backgroundColor == .white)
    }
    #expect(try paint("C", in: h.frame).backgroundColor == .cyan)
    for _ in 0..<14 {
      try h.press(.init(.arrowDown))
      try h.advance(by: .milliseconds(33))
    }
    try h.advance(by: .milliseconds(363))
    #expect(h.lines.joined().contains("selected 16"))
    let visible = h.frame.cells.filter { $0.contains { $0.character == "r" } }
    let highlighted = visible.filter { $0.contains { $0.style?.backgroundColor == .cyan } }
    #expect(highlighted.count == 1)
    #expect(highlighted.first.map { String($0.map(\.character)).contains("r16") } == true)
    #expect(h.nextWake == nil)
    #expect(builds.indices.count < 100)
    #expect(builds.count <= h.frameCount * 12)
  }

  @Test(
    "A programmatic selection keeps the List cursor and changes Table membership",
    arguments: [false, true], [false, true])
  func selectionAndFocus(table: Bool, hidden: Bool) throws {
    let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
      HighlightScene(table: table, animatedArrows: false, hideFocus: hidden, builds: RowBuilds())
    }
    defer { h.shutdown() }
    try h.press(.init(.character("p")))
    #expect(h.lines.joined().contains("selected 1"))
    try h.advance(by: .milliseconds(165))
    let middle = try paint("B", in: h.frame)
    if table && !hidden {
      #expect(middle.backgroundColor != .white && middle.backgroundColor != .cyan)
    } else {
      #expect(middle.backgroundColor == .white)
    }
    try h.advance(by: .milliseconds(198))
    let highlighted: Character = table ? "B" : "A"
    #expect(try paint(highlighted, in: h.frame).backgroundColor == (hidden ? .white : .cyan))
    try h.press(.init(.character("l")))
    try h.advance(by: .milliseconds(165))
    let departing = try paint(highlighted, in: h.frame)
    if !hidden {
      #expect(departing.backgroundColor != .white && departing.backgroundColor != .cyan)
    }
    try h.advance(by: .milliseconds(198))
    #expect(try paint(highlighted, in: h.frame).backgroundColor == .white)
    #expect(h.nextWake == nil)
  }

  @Test(
    "Entering by Tab paints the current row immediately unless focus effects are hidden",
    arguments: [false, true], [false, true])
  func enteringHighlight(table: Bool, hidden: Bool) throws {
    let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
      VStack(spacing: 0) {
        Text("Start").focusable()
        if table {
          Table(0..<2, id: \.self, selection: .constant(0), columns: [.init("Header", width: 8)]) {
            Text($0 == 0 ? "A" : "B")
          }
          .tableStyle(Paints.custom)
          .focusEffectDisabled(hidden)
        } else {
          List(0..<2, id: \.self, selection: .constant(0)) { Text($0 == 0 ? "A" : "B") }
            .listStyle(Paints.plain)
            .focusEffectDisabled(hidden)
        }
      }
      .background(Color.white)
    }
    defer { h.shutdown() }
    #expect(try paint("A", in: h.frame).backgroundColor == .white)
    try h.press(.init(.tab))
    #expect(try paint("A", in: h.frame).backgroundColor == (hidden ? .white : .cyan))
    #expect(h.nextWake == nil)
  }
}

extension CollectionStyleCharacterizationTests {
  enum GroupTreatment: CaseIterable {
    case enabled, suppressed, foreground, keyHandler
  }

  @MainActor
  private struct GroupFocusScene: @MainActor View {
    let table: Bool
    let count: Int
    let treatment: GroupTreatment
    let builds: RowBuilds
    @State private var selection: Int? = 0

    private func row(_ index: Int) -> some View {
      builds.count += 1
      builds.indices.insert(index)
      return Text(index == 0 ? "A" : index == 1 ? "B" : "r\(index)")
        .foregroundStyle(Color.black)
    }

    private var collection: some View {
      Group {
        if table {
          Table(0..<count, id: \.self, selection: $selection, columns: [.init("Header", width: 8)])
          {
            row($0)
          }
          .tableStyle(Paints.custom)
        } else {
          List(0..<count, id: \.self, selection: $selection) { row($0) }
            .listStyle(Paints.plain)
        }
      }
    }

    var body: some View {
      VStack(spacing: 0) {
        Text("Start").focusable()
        switch treatment {
        case .enabled, .suppressed: collection.focusEffectDisabled(treatment == .suppressed)
        case .foreground: collection.foregroundStyle(Color.black)
        case .keyHandler: collection.onKeyPress(.character("p")) { _ in .ignored }
        }
        Text("Leave").focusable()
        Text("selected \(selection ?? -1)")
      }
      .background(Color.white)
    }
  }

  @Test(
    "A modified Group paints the focused collection row on the Tab frame",
    arguments: [false, true], GroupTreatment.allCases)
  func modifiedGroupFocus(table: Bool, treatment: GroupTreatment) throws {
    for count in [2, 1_000] {
      let builds = RowBuilds()
      let h = try RunLoopTestHarness(size: .init(width: 20, height: 15)) {
        GroupFocusScene(table: table, count: count, treatment: treatment, builds: builds)
      }
      defer { h.shutdown() }

      func check(_ index: Int?) throws {
        let frame = h.semanticFrame
        let focus = try #require(
          frame.semantics.focusRegions.first { $0.identity == frame.focusedIdentity })
        #expect(focus.collectionFocusTarget?.rowIndex == index)
        for (position, glyph) in "AB".enumerated() {
          let style = try paint(glyph, in: frame.raster)
          let active = index == position && treatment != .suppressed
          #expect(style.backgroundColor == (active ? .cyan : .white))
          #expect(style.foregroundColor == (active ? .blue : .black))
        }
      }

      try check(nil)
      let beforeTab = h.frameCount
      try h.press(.init(.tab))
      #expect(h.frameCount == beforeTab + 1)
      try check(0)
      try h.advance(by: .milliseconds(100))
      try check(0)
      try h.press(.init(.arrowDown))
      try check(1)
      #expect(h.lines.joined().contains("selected 1"))
      try h.press(.init(.tab))
      try check(nil)
      #expect(h.nextWake == nil)
      // No key moves the viewport beyond the first two rows.
      #expect(builds.indices.allSatisfy { $0 < h.frame.size.height })
      #expect(builds.count <= h.frameCount * 12)
    }
  }
}

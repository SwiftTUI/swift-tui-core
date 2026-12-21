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
    ├──────────┤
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

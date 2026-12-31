import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

@MainActor
@Suite struct RealizedRowAnimationTests {
  enum Mode: CaseIterable, Sendable {
    case withAnimation, transaction, valueGate, outerOpacity
  }

  private final class Realizations {
    var indices: Set<Int> = []
  }

  @MainActor
  private struct Scene: @MainActor View {
    let list: Bool
    let mode: Mode
    let realized: Realizations
    @State private var changed = false
    nonisolated var curve: Animation { .linear(duration: .seconds(1)) }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("animate").focusable().onKeyPress(.character("a")) { _ in
          switch mode {
          case .withAnimation, .outerOpacity: withAnimation(curve) { changed.toggle() }
          case .transaction, .valueGate: changed.toggle()
          }
          return .handled
        }
        if list {
          List(0..<1_000, id: \.self) { row($0) }.frame(height: 6)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(0..<1_000, id: \.self) { row($0) }
            }
          }
        }
      }
    }

    @ViewBuilder private func row(_ index: Int) -> some View {
      let _ = realized.indices.insert(index)
      let text = Text("X\(index)").foregroundStyle(Color.white)
      switch mode {
      case .withAnimation: text.offset(x: changed ? 8 : 0)
      case .transaction:
        text.offset(x: changed ? 8 : 0).transaction { $0.animation = curve }
      case .valueGate:
        text.offset(x: changed ? 8 : 0).animation(curve, value: changed)
      case .outerOpacity:
        text.transaction { $0.disablesAnimations = true }.opacity(changed ? 0.9 : 0.1)
      }
    }
  }

  @Test(
    "visible lazy rows paint the midpoint and endpoint without visiting the dataset",
    arguments: [false, true], Mode.allCases)
  func rowPresentation(list: Bool, mode: Mode) throws {
    let realized = Realizations()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 8)) {
      Scene(list: list, mode: mode, realized: realized)
    }
    defer { harness.shutdown() }

    func sample() throws -> (x: Int, brightness: Double) {
      for line in harness.frame.cells {
        if let x = line.firstIndex(where: { $0.character == "X" }) {
          return (x, line[x].style?.foregroundColor?.red ?? 1)
        }
      }
      throw IssueError.noVisibleRow
    }

    let start = try sample()
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(500))
    let middle = try sample()
    try harness.advance(by: .milliseconds(600))
    let end = try sample()
    if mode == .outerOpacity {
      #expect(start.brightness < middle.brightness && middle.brightness < end.brightness)
    } else {
      #expect(middle.x > start.x && middle.x < end.x)
      #expect(end.x == start.x + 8)
    }
    #expect(realized.indices.count < 100)
  }

  private enum IssueError: Error { case noVisibleRow }
}

extension RealizedRowAnimationTests {
  enum Control: CaseIterable, Sendable { case list, table }

  @MainActor
  private final class RowLog {
    var built: Set<Int> = []
    var builds = 0
    var taps: [Int] = []
    var completions = 0
    var progress: [Double] = []

    func recordBuild(_ index: Int) {
      built.insert(index)
      builds += 1
    }
  }

  @MainActor
  private struct MembershipScene: @MainActor View {
    let control: Control
    let count: Int
    let log: RowLog
    var attachedCurve = false
    @State private var filtered = false

    var body: some View {
      let rows = (filtered ? 1 : 0)..<count
      VStack(alignment: .leading, spacing: 0) {
        Text("filter").focusable().onKeyPress(.character("f")) { _ in
          withAnimation(.linear(duration: .milliseconds(330))) {
            filtered.toggle()
          } completion: {
            log.completions += 1
          }
          return .handled
        }
        switch control {
        case .list:
          List(rows, id: \.self) { row($0) }.frame(height: 6)
        case .table:
          Table(rows, id: \.self, columns: [.init("Rows", width: 12)]) { row($0) }.frame(height: 6)
        }
      }
    }

    private func row(_ index: Int) -> some View {
      log.recordBuild(index)
      return Text(index == 0 ? "Xzero" : "row-\(index)")
        .foregroundStyle(Color.white)
        .onTapGesture { log.taps.append(index) }
        .transition(
          attachedCurve
            ? AnyTransition.opacity.animation(.linear(duration: .milliseconds(330))) : .opacity)
    }
  }

  @Test(
    "data edits fade the requested row without making its image interactive",
    arguments: Control.allCases, [20, 1_000])
  func rowMembership(control: Control, count: Int) throws {
    try checkMembership(control: control, count: count, inReader: false)
  }

  @Test(
    "a reader uses current indexed membership when rows enter or leave", arguments: Control.allCases
  )
  func rowMembershipInReader(control: Control) throws {
    try checkMembership(control: control, count: 20, inReader: true)
  }

  private func checkMembership(control: Control, count: Int, inReader: Bool) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 8)) {
      if inReader {
        GeometryReader { _ in MembershipScene(control: control, count: count, log: log) }
      } else {
        MembershipScene(control: control, count: count, log: log)
      }
    }
    defer { harness.shutdown() }

    func sample() throws -> (point: Point, brightness: Double) {
      let cells = harness.frame.cells
      let y = try #require(
        cells.firstIndex { $0.contains { $0.character == "X" } },
        "\(harness.lines)")
      let x = try #require(cells[y].firstIndex { $0.character == "X" })
      return (
        Point(x: Double(x) + 0.5, y: Double(y) + 0.5),
        try #require(cells[y][x].style?.foregroundColor?.red)
      )
    }
    let start = try sample()
    let half = Color.white.mixed(with: Theme.default.background, amount: 0.5).red
    try harness.press(KeyPress(.character("f")))
    #expect(try sample().brightness == start.brightness)
    try harness.advance(by: .milliseconds(165))
    let exit = try sample()
    #expect(abs(exit.brightness - half) < 1e-9)
    #expect(log.completions == 0)
    try harness.advance(by: .milliseconds(165))
    #expect(!harness.lines.contains { $0.contains("X") })
    #expect(harness.lines.contains { $0.contains("row-1") })
    #expect(log.completions == 1)
    #expect(harness.nextWake == nil)
    try harness.press(KeyPress(.character("f")))
    #expect(!harness.lines.contains { $0.contains("X") })
    try harness.advance(by: .milliseconds(165))
    #expect(abs(try sample().brightness - half) < 1e-9)
    try harness.advance(by: .milliseconds(165))
    #expect(try sample().brightness == start.brightness)
    #expect(log.completions == 2)
    #expect(harness.nextWake == nil)
    // Clicking changes focus, so exercise input after the key-driven cycle.
    // The old glyph still draws, but only its live replacement gets the tap.
    try harness.press(KeyPress(.character("f")))
    try harness.advance(by: .milliseconds(165))
    #expect(try sample().point == start.point)
    try harness.send(.init(kind: .down(.primary), location: start.point))
    try harness.send(.init(kind: .up(.primary), location: start.point))
    #expect(log.taps == [1])
    try harness.advance(by: .milliseconds(165))
    #expect(log.completions == 3)
    #expect(harness.nextWake == nil)
    #expect(log.built.count < 30)
    // Even rebuilding the entire six-line window on every tick stays
    // below this budget, independently of the size of the data source.
    #expect(log.builds < 300)
  }

  @Test(
    "a quick return replaces the departure and scrolling does not animate membership",
    arguments: Control.allCases)
  func rowReturnAndScroll(control: Control) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 8)) {
      MembershipScene(control: control, count: 1_000, log: log, attachedCurve: true)
    }
    defer { harness.shutdown() }
    func brightness() throws -> Double {
      let matches = harness.frame.cells.flatMap { $0 }.filter { $0.character == "X" }
      #expect(matches.count == 1)
      return try #require(matches.first?.style?.foregroundColor?.red)
    }
    try harness.press(KeyPress(.character("f")))
    try harness.advance(by: .milliseconds(99))
    let before = try brightness()
    try harness.press(KeyPress(.character("f")))
    #expect(abs(try brightness() - before) < 0.01)
    try harness.advance(by: .milliseconds(330))
    #expect(try brightness() == 1)
    #expect(log.completions == 2)
    #expect(harness.nextWake == nil)
    let point = Point(x: 4.5, y: 4.5)
    try harness.send(.init(kind: .scrolled(deltaX: 0, deltaY: 90), location: point))
    #expect(!harness.lines.contains { $0.contains("X") })
    #expect(harness.nextWake == nil)
    try harness.send(.init(kind: .scrolled(deltaX: 0, deltaY: -90), location: point))
    #expect(try brightness() == 1)
    #expect(harness.nextWake == nil)
    #expect(log.built.count < 100)
  }

  private struct Indent: ViewModifier, Animatable {
    var progress: Double
    let log: RowLog

    nonisolated var animatableData: Double {
      get { progress }
      set { progress = newValue }
    }

    func body(content: Content) -> some View {
      // This harness's frames run on the main actor.
      let _ = MainActor.assumeIsolated { log.progress.append(progress) }
      content.padding(.leading, Int((10 * (1 - progress)).rounded()))
    }
  }

  @MainActor
  private struct ChildScene: @MainActor View {
    let lazy: Bool
    let log: RowLog
    @State private var shown = false

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("toggle").focusable().onKeyPress(.character("t")) { _ in
          withAnimation(.linear(duration: .milliseconds(800))) {
            shown.toggle()
          } completion: {
            log.completions += 1
          }
          return .handled
        }
        if lazy {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(0..<1_000, id: \.self) { row($0) }
            }
          }.frame(height: 6)
        } else {
          VStack(alignment: .leading, spacing: 0) { row(0) }
        }
      }
    }

    private func row(_ index: Int) -> some View {
      log.recordBuild(index)
      return HStack(spacing: 0) {
        Text(index == 0 ? "A" : "-")
        if index == 0 && shown {
          Text("X").transition(
            .modifier(
              active: Indent(progress: 0, log: log), identity: Indent(progress: 1, log: log)))
        }
      }.frame(width: 24, height: 1, alignment: .leading)
    }
  }

  @Test(
    "a child in a surviving row plays both phases of its padding transition",
    arguments: [false, true])
  func rowChildTransition(lazy: Bool) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 8)) {
      ChildScene(lazy: lazy, log: log)
    }
    defer { harness.shutdown() }
    func indent() throws -> Int {
      let row = try #require(harness.frame.cells.first { $0.contains { $0.character == "A" } })
      let anchor = try #require(row.firstIndex { $0.character == "A" })
      let child = try #require(row.firstIndex { $0.character == "X" }, "\(harness.lines)")
      return child - anchor - 1
    }
    for inserting in [true, false] {
      log.progress.removeAll()
      try harness.press(KeyPress(.character("t")))
      #expect(try indent() == (inserting ? 10 : 0))
      #expect(try harness.advance(by: .milliseconds(396)) == 12)
      let sample = try #require(log.progress.last)
      #expect(abs(sample - (inserting ? 0.495 : 0.505)) < 1e-9)
      #expect(try indent() == 5)
      #expect(log.completions == (inserting ? 0 : 1))
      #expect(try harness.advance(by: .milliseconds(429)) == 13)
      if inserting {
        #expect(try indent() == 0)
        #expect(log.progress.last == 1)
      } else {
        #expect(!harness.lines.contains { $0.contains("X") })
        #expect(harness.lines.contains { $0.contains("A") })
      }
      #expect(log.completions == (inserting ? 1 : 2))
      #expect(harness.nextWake == nil)
    }
    #expect(log.built.count < 100)
  }
}

extension RealizedRowAnimationTests {
  enum Change: CaseIterable, Sendable {
    case reorder, height, padding
  }

  private struct RowLabel: View {
    let index: Int
    @State private var original: Int

    init(index: Int) {
      self.index = index
      _original = State(initialValue: index)
    }

    var body: some View {
      Text(original == index ? (index == 0 ? "Xzero" : "row-\(index)") : "wrong owner")
    }
  }

  @MainActor
  private struct RowLayoutScene: @MainActor View {
    let control: Control
    let change: Change
    let log: RowLog
    let count: Int
    @State private var changed = false
    @State private var exchangedEdge = false
    @State private var intrinsic = false
    @State private var selection: Int? = 0

    var body: some View {
      let rows = order
      VStack(alignment: .leading, spacing: 0) {
        Text("Selected \(selection ?? -1)").focusable()
          .onKeyPress(.character("a")) { _ in
            withAnimation(.linear(duration: .milliseconds(330))) {
              changed.toggle()
            } completion: {
              log.completions += 1
            }
            return .handled
          }
          .onKeyPress(.character("s")) { _ in
            changed.toggle()
            return .handled
          }
          .onKeyPress(.character("i")) { _ in
            withAnimation(.linear(duration: .milliseconds(330))) { intrinsic.toggle() }
            return .handled
          }
          .onKeyPress(.character("e")) { _ in
            withAnimation(.linear(duration: .milliseconds(330))) { exchangedEdge.toggle() }
            return .handled
          }
        switch control {
        case .list:
          List(rows, id: \.self, selection: $selection) { row($0) }.frame(height: 12)
        case .table:
          Table(rows, id: \.self, selection: $selection, columns: [.init("Rows", width: 14)]) {
            row($0)
          }.frame(height: 12)
        }
      }
    }

    private var order: [Int] {
      var rows = Array(0..<count)
      if changed && change == .reorder { rows.swapAt(0, 3) }
      if exchangedEdge { rows.swapAt(1, count - 1) }
      return rows
    }

    @ViewBuilder private func row(_ index: Int) -> some View {
      let _ = log.recordBuild(index)
      let label = RowLabel(index: index)
      switch change {
      case .reorder: label
      case .height:
        let height = changed && index == 0 ? 5 : 1
        label.frame(height: intrinsic ? nil : height, alignment: .topLeading)
      case .padding: label.padding(.vertical, changed && index == 0 ? 1 : 0)
      }
    }
  }

  @Test(
    "visible data-backed rows move through measured positions in both directions",
    arguments: Control.allCases, Change.allCases)
  func rowLayoutMotion(control: Control, change: Change) throws {
    try checkRowLayoutMotion(control: control, change: change, grid: false)
  }

  @Test(
    "the grid rule follows the moving table row in both directions",
    arguments: [Change.height, .padding])
  func gridRuleFollowsRowLayoutMotion(change: Change) throws {
    try checkRowLayoutMotion(control: .table, change: change, grid: true)
  }

  private func checkRowLayoutMotion(control: Control, change: Change, grid: Bool) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      RowLayoutScene(control: control, change: change, log: log, count: 20)
        .tableStyle(grid ? .grid : .automatic)
    }
    defer { harness.shutdown() }
    func row() throws -> Int {
      let label = change == .reorder ? "Xzero" : "row-1"
      return try #require(
        harness.lines.firstIndex(where: { $0.contains(label) }), "\(harness.lines)")
    }
    let first = try row()
    try harness.press(KeyPress(.character("s")))
    let last = try row()
    #expect(last >= first + (change == .padding ? 2 : 3))
    try harness.press(KeyPress(.character("s")))
    #expect(try row() == first)
    for expanding in [true, false] {
      try harness.press(KeyPress(.character("a")))
      #expect(try row() == (expanding ? first : last))
      try harness.advance(by: .milliseconds(165))
      let middle = try row()
      #expect(middle > first && middle < last, "\(harness.lines)")
      #expect(harness.lines.contains { $0.contains("Selected 0") })
      #expect(!harness.lines.contains { $0.contains("wrong owner") })
      if control == .table && change != .reorder {
        let precedingLine = try #require(harness.lines.dropFirst(middle - 1).first)
        #expect(precedingLine.hasPrefix(grid ? "├" : "│"), "\(harness.lines)")
      }
      if change == .reorder, control == .list {
        #expect(harness.lines.firstIndex { $0.contains("▌") } == middle)
        #expect(harness.lines.contains { $0.contains("row-3") })
      }
      try harness.advance(by: .milliseconds(165))
      #expect(try row() == (expanding ? last : first))
      #expect(harness.lines.filter { $0.contains("Xzero") }.count == 1)
      #expect(harness.nextWake == nil)
    }
    #expect(log.completions == 2)
  }

  @Test(
    "scrolling away releases visible row motion and never realizes the entire source",
    arguments: Control.allCases, Change.allCases)
  func rowLayoutEviction(control: Control, change: Change) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      RowLayoutScene(control: control, change: change, log: log, count: 1_000)
    }
    defer { harness.shutdown() }
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(99))
    #expect(log.completions == 0)
    let point = Point(x: 4.5, y: 6.5)
    try harness.send(.init(kind: .scrolled(deltaX: 0, deltaY: 90), location: point))
    #expect(!harness.lines.contains { $0.contains("Xzero") }, "\(harness.lines)")
    #expect(log.completions == 1)
    #expect(harness.nextWake == nil)
    try harness.send(.init(kind: .scrolled(deltaX: 0, deltaY: -90), location: point))
    #expect(harness.lines.contains { $0.contains("Xzero") }, "\(harness.lines)")
    #expect(!harness.lines.contains { $0.contains("wrong owner") })
    #expect(harness.nextWake == nil)
    #expect(log.built.count < 100)
    #expect(log.builds < 300)
  }

  @Test(
    "an exchange across the viewport edge has no offscreen movement", arguments: Control.allCases)
  func rowOrderAcrossEdge(control: Control) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      RowLayoutScene(control: control, change: .reorder, log: log, count: 1_000)
    }
    defer { harness.shutdown() }
    let first = harness.lines
    let index = try #require(first.firstIndex { $0.contains("row-1") })
    try harness.press(KeyPress(.character("e")))
    #expect(harness.lines[index].contains("row-999"))
    #expect(!harness.lines.contains { $0.contains("row-1") })
    #expect(harness.nextWake == nil)
    try harness.press(KeyPress(.character("e")))
    #expect(harness.lines == first)
    #expect(harness.nextWake == nil)
    #expect(log.built.count < 40)
  }

  @Test("a return from intrinsic height forgets the last fixed size", arguments: Control.allCases)
  func intrinsicHeightResetsAnimation(control: Control) throws {
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      RowLayoutScene(control: control, change: .height, log: RowLog(), count: 20)
    }
    defer { harness.shutdown() }
    let initial = harness.lines
    try harness.press(KeyPress(.character("s")))
    #expect(harness.lines != initial)
    try harness.press(KeyPress(.character("i")))
    #expect(harness.lines == initial)
    #expect(harness.nextWake == nil)
    try harness.press(KeyPress(.character("s")))
    try harness.press(KeyPress(.character("i")))
    #expect(harness.lines == initial)
    #expect(harness.nextWake == nil)
  }

  @Test("a reader keeps the indexed host of reordered rows", arguments: Control.allCases)
  func reorderInsideReader(control: Control) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      GeometryReader { _ in
        RowLayoutScene(control: control, change: .reorder, log: log, count: 20)
      }
    }
    defer { harness.shutdown() }
    func row() throws -> Int {
      try #require(harness.lines.firstIndex { $0.contains("Xzero") }, "\(harness.lines)")
    }
    let first = try row()
    try harness.press(KeyPress(.character("a")))
    #expect(try row() == first)
    try harness.advance(by: .milliseconds(165))
    let middle = try row()
    try harness.advance(by: .milliseconds(165))
    let last = try row()
    #expect(first < middle && middle < last, "\(harness.lines)")
    #expect(harness.lines.first?.hasPrefix("Selected 0") == true)
    #expect(log.completions == 1)
    #expect(harness.nextWake == nil)
  }

  @Test("a click during a reorder selects the displayed row", arguments: Control.allCases)
  func rowOrderHitTesting(control: Control) throws {
    try checkRowHitTesting(control: control, change: .reorder, grid: false, row: 2)
  }

  @Test(
    "a click during a table row resize selects the displayed row in either style",
    arguments: [Change.height, .padding], [false, true])
  func tableRowResizeHitTesting(change: Change, grid: Bool) throws {
    try checkRowHitTesting(control: .table, change: change, grid: grid, row: 1)
  }

  private func checkRowHitTesting(control: Control, change: Change, grid: Bool, row: Int) throws {
    let log = RowLog()
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14)) {
      RowLayoutScene(control: control, change: change, log: log, count: 20)
        .tableStyle(grid ? .grid : .automatic)
    }
    defer { harness.shutdown() }
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(165))
    let y = try #require(harness.lines.firstIndex { $0.contains("row-\(row)") })
    let point = Point(x: 4.5, y: Double(y) + 0.5)
    try harness.send(.init(kind: .down(.primary), location: point))
    try harness.send(.init(kind: .up(.primary), location: point))
    #expect(harness.lines.first?.hasPrefix("Selected \(row)") == true, "\(harness.lines)")
  }

  @Test("Reduce Motion applies the final row order on the write", arguments: Control.allCases)
  func rowOrderReduced(control: Control) throws {
    let harness = try RunLoopTestHarness(size: .init(width: 32, height: 14), motion: .reduced) {
      RowLayoutScene(control: control, change: .reorder, log: RowLog(), count: 20)
    }
    defer { harness.shutdown() }
    try harness.press(KeyPress(.character("s")))
    let sorted = harness.lines
    try harness.press(KeyPress(.character("s")))
    #expect(harness.lines != sorted)
    try harness.press(KeyPress(.character("a")))
    #expect(harness.lines == sorted)
  }

  private struct BackgroundScene: View {
    @State private var changed = false

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("paint").focusable().onKeyPress(.character("a")) { _ in
          withAnimation(.linear(duration: .milliseconds(330))) { changed.toggle() }
          return .handled
        }
        List {
          Text("X").listRowBackground(changed ? Color.blue : Color.red)
        }
      }
    }
  }

  @Test("a row background follows the row chrome on the write")
  func rowBackground() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 6)) { BackgroundScene() }
    defer { harness.shutdown() }
    func background() throws -> Color {
      let row = try #require(harness.frame.cells.first { $0.contains { $0.character == "X" } })
      let backgrounds = row.compactMap { $0.style?.backgroundColor }
      return try #require(backgrounds.first)
    }
    #expect(try background() == .red)
    try harness.press(KeyPress(.character("a")))
    #expect(try background() == .blue)
    try harness.advance(by: .milliseconds(165))
    #expect(try background() == .blue)
    #expect(harness.nextWake == nil)
  }

  private struct ScrollScene: View {
    @State private var position = ScrollCellOffset.zero

    var body: some View {
      ScrollViewReader { proxy in
        VStack(alignment: .leading, spacing: 0) {
          Text("Target \(position.y)").focusable()
            .onKeyPress(.character("a")) { _ in move(to: 8) }
            .onKeyPress(.character("b")) { _ in move(to: 16) }
            .onKeyPress(.character("c")) { _ in move(to: 120) }
            .onKeyPress(.character("r")) { _ in
              proxy.scrollBy(y: 2)
              return .handled
            }
            .onKeyPress(.character("s")) { _ in
              position = .zero
              return .handled
            }
          ScrollView(position: $position) {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(0..<100, id: \.self) { index in Text("Row \(index).") }
            }
          }.frame(height: 10)
        }
      }
    }

    private func move(to target: Int) -> KeyPressResult {
      withAnimation(.linear(duration: .milliseconds(330))) {
        position = ScrollCellOffset(x: 0, y: target)
      }
      return .handled
    }
  }

  @Test("programmatic motion leaves the bound scroll target exact", arguments: [false, true])
  func scrollPositionMotion(reduced: Bool) throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 11)) {
      ScrollScene().environment(\.accessibilityPreferences.reduceMotion, reduced)
    }
    defer { harness.shutdown() }
    func check(_ target: Int, _ top: Int) {
      #expect(harness.lines.first?.hasPrefix("Target \(target)") == true, "\(harness.lines)")
      #expect(harness.lines.dropFirst().first?.hasPrefix("Row \(top).") == true, "\(harness.lines)")
    }
    check(0, 0)
    try harness.press(KeyPress(.character("a")))
    check(8, reduced ? 8 : 0)
    try harness.advance(by: .milliseconds(165))
    check(8, reduced ? 8 : 4)
    try harness.advance(by: .milliseconds(165))
    check(8, 8)
    try harness.press(KeyPress(.character("s")))
    check(0, 0)
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(165))
    try harness.press(KeyPress(.character("b")))
    check(16, reduced ? 16 : 4)
    try harness.advance(by: .milliseconds(165))
    check(16, reduced ? 16 : 10)
    try harness.press(KeyPress(.character("r")))
    check(18, 18)
    try harness.press(KeyPress(.character("c")))
    try harness.advance(by: .milliseconds(165))
    check(90, reduced ? 90 : 54)
    try harness.advance(by: .milliseconds(165))
    check(90, 90)
    #expect(harness.lines.last?.contains("█") == true)
    try harness.send(.init(kind: .scrolled(deltaX: 0, deltaY: -1), location: .init(x: 3.5, y: 4.5)))
    check(89, 89)
    #expect(harness.nextWake == nil)
  }

  private struct DisclosureScene: View {
    @State private var expanded = false

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("toggle").focusable()
          .onKeyPress(.character("a")) { _ in
            withAnimation(.linear(duration: .milliseconds(330))) { expanded.toggle() }
            return .handled
          }
          .onKeyPress(.character("s")) { _ in
            expanded.toggle()
            return .handled
          }
        DisclosureGroup("Details", isExpanded: $expanded) {
          Text("One")
          Text("Two")
          Text("Three")
          Text("Four")
        }
        Text("Footer")
      }
    }
  }

  @Test("disclosure relayouts its neighbours and can reverse", arguments: [false, true])
  func disclosureMotion(reduced: Bool) throws {
    let harness = try RunLoopTestHarness(size: .init(width: 24, height: 10)) {
      DisclosureScene().environment(\.accessibilityPreferences.reduceMotion, reduced)
    }
    defer { harness.shutdown() }
    func footer(_ row: Int) {
      #expect(harness.lines.firstIndex { $0.contains("Footer") } == row, "\(harness.lines)")
    }
    footer(2)
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(165))
    footer(reduced ? 6 : 4)
    #expect(harness.lines.contains { $0.contains("Four") } == reduced)
    try harness.advance(by: .milliseconds(165))
    footer(6)
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(165))
    footer(reduced ? 2 : 4)
    try harness.press(KeyPress(.character("a")))
    footer(reduced ? 6 : 4)
    try harness.advance(by: .milliseconds(330))
    footer(6)
    try harness.press(KeyPress(.character("a")))
    try harness.advance(by: .milliseconds(330))
    footer(2)
    #expect(harness.nextWake == nil)
    try harness.press(KeyPress(.character("s")))
    footer(6)
    try harness.press(KeyPress(.character("s")))
    footer(2)
    #expect(!harness.lines.contains { $0.contains("One") })
    #expect(harness.nextWake == nil)
  }
}

extension RealizedRowAnimationTests {
  private struct InputScene: View {
    var curve: Animation?
    var bound = true
    @State private var position = ScrollCellOffset.zero

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        Text("Target \(position.y).").foregroundStyle(position.y == 0 ? Color.red : .blue)
        if bound {
          ScrollView(position: $position) { rows }
            .scrollInputAnimation(curve).frame(height: 10)
        } else {
          ScrollView { rows }.scrollInputAnimation(curve).frame(height: 10)
        }
      }
    }

    private var rows: some View {
      Text(verbatim: (0..<100).map { "Row \($0)." }.joined(separator: "\n"))
    }
  }

  @Test(
    "page and wheel input keep exact targets and sample only the viewport",
    arguments: [false, true], [false, true])
  func scrollInputMotion(enabled: Bool, reduced: Bool) throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 11)) {
      InputScene(curve: enabled ? .linear(duration: .milliseconds(330)) : nil)
        .environment(\.accessibilityPreferences.reduceMotion, reduced)
    }
    defer { harness.shutdown() }
    let animated = enabled && !reduced
    func check(_ target: Int, _ top: Int) {
      #expect(harness.lines.first?.hasPrefix("Target \(target).") == true, "\(harness.lines)")
      // The input animation belongs to this viewport alone.
      let color = harness.frame.cells.first?.first?.style?.foregroundColor
      #expect(color == (target == 0 ? Color.red : .blue))
      let visible = animated ? top : target
      #expect(
        harness.lines.dropFirst().first?.hasPrefix("Row \(visible).") == true, "\(harness.lines)")
      if !animated { #expect(harness.nextWake == nil) }
    }
    func wheel(_ delta: Int) throws {
      try harness.send(
        .init(kind: .scrolled(deltaX: 0, deltaY: delta), location: .init(x: 3.5, y: 4.5)))
    }

    check(0, 0)
    try harness.press(KeyPress(.pageDown))
    check(9, 0)
    try harness.advance(by: .milliseconds(132))
    check(9, 4)
    try harness.advance(by: .milliseconds(198))
    check(9, 9)
    try harness.press(KeyPress(.pageUp))
    check(0, 9)
    try harness.advance(by: .milliseconds(132))
    check(0, 5)
    try harness.advance(by: .milliseconds(198))
    check(0, 0)
    try wheel(4)
    check(4, 0)
    try harness.advance(by: .milliseconds(165))
    check(4, 2)
    try wheel(8)
    check(12, 2)
    try harness.advance(by: .milliseconds(165))
    check(12, 7)
    try wheel(-10)
    check(2, 7)
    try harness.advance(by: .milliseconds(330))
    check(2, 2)
    try wheel(100)
    check(90, 2)
    try harness.advance(by: .milliseconds(330))
    check(90, 90)
    #expect(harness.nextWake == nil)
  }

  @Test("input motion works when the binding writes to unobserved storage")
  func scrollExternalPositionMotion() throws {
    @MainActor final class Offset { var value = ScrollCellOffset.zero }
    let offset = Offset()
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 10)) {
      ScrollView(position: Binding(get: { offset.value }, set: { offset.value = $0 })) {
        Text(verbatim: (0..<24).map { "Row \($0)." }.joined(separator: "\n"))
      }.scrollInputAnimation(.linear(duration: .milliseconds(330))).frame(height: 10)
    }
    defer { harness.shutdown() }
    try harness.press(KeyPress(.pageDown))
    #expect(offset.value.y == 9)
    try harness.advance(by: .milliseconds(132))
    #expect(harness.lines.first?.hasPrefix("Row 4.") == true, "\(harness.lines)")
    try harness.send(
      .init(kind: .scrolled(deltaX: 0, deltaY: 4), location: .init(x: 3.5, y: 4.5)))
    #expect(offset.value.y == 13)
    try harness.advance(by: .milliseconds(132))
    #expect(harness.lines.first?.hasPrefix("Row 7.") == true, "\(harness.lines)")
    try harness.advance(by: .milliseconds(198))
    #expect(harness.lines.first?.hasPrefix("Row 13.") == true, "\(harness.lines)")
    #expect(harness.nextWake == nil)
  }

  @Test("repeated pages accumulate and an arrow interrupts motion without a binding")
  func scrollInternalPositionMotion() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 11)) {
      InputScene(curve: .linear(duration: .milliseconds(330)), bound: false)
    }
    defer { harness.shutdown() }
    func check(_ top: Int) {
      #expect(harness.lines.dropFirst().first?.hasPrefix("Row \(top).") == true, "\(harness.lines)")
    }
    try harness.press(KeyPress(.pageDown))
    try harness.press(KeyPress(.pageDown))
    check(0)
    try harness.advance(by: .milliseconds(165))
    check(9)
    try harness.press(KeyPress(.arrowUp))
    check(17)
    #expect(harness.nextWake == nil)
  }

  @Test("a pan takes over at the visible row and releases into independent momentum")
  func scrollInputPan() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 11)) {
      InputScene(curve: .linear(duration: .milliseconds(330)))
        .environment(\.pointerInputCapabilities, .init(supportsScrollPanning: true))
    }
    defer { harness.shutdown() }
    func check(_ row: Int) {
      #expect(harness.lines.first?.hasPrefix("Target \(row).") == true, "\(harness.lines)")
      #expect(harness.lines.dropFirst().first?.hasPrefix("Row \(row).") == true, "\(harness.lines)")
    }

    try harness.press(KeyPress(.pageDown))
    try harness.advance(by: .milliseconds(132))
    try harness.send(.init(kind: .down(.primary), location: .init(x: 3.5, y: 8.5)))
    check(4)
    try harness.advance(by: .milliseconds(40))
    try harness.send(.init(kind: .dragged(.primary), location: .init(x: 3.5, y: 4.5)))
    check(8)
    try harness.advance(by: .milliseconds(10))
    try harness.send(.init(kind: .up(.primary), location: .init(x: 3.5, y: 4.5)))
    try harness.advance(by: .milliseconds(66))
    let offset = try #require(harness.semanticFrame.semantics.scrollRoutes.first?.contentOffset.y)
    #expect(offset > 8)
    check(offset)
    try harness.advance(by: .seconds(3))
    #expect(harness.nextWake == nil)
  }

  @Test("wheel input at the inner target edge reaches the enclosing viewport during motion")
  func scrollEasedWheelBubbles() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 20, height: 10)) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(0..<15, id: \.self) { index in Text("Inner \(index).") }
            }
          }.scrollInputAnimation(.linear(duration: .milliseconds(330))).frame(height: 5)
          ForEach(0..<15, id: \.self) { index in Text("Outer \(index).") }
        }
      }
    }
    defer { harness.shutdown() }
    func wheel(_ delta: Int) throws {
      try harness.send(
        .init(kind: .scrolled(deltaX: 0, deltaY: delta), location: .init(x: 3.5, y: 1.5)))
    }
    try wheel(12)
    try harness.advance(by: .milliseconds(165))
    #expect(harness.lines.first?.hasPrefix("Inner 5.") == true, "\(harness.lines)")
    try wheel(2)
    #expect(harness.lines.firstIndex { $0.contains("Outer 0.") } == 3, "\(harness.lines)")
    try harness.advance(by: .milliseconds(165))
    #expect(harness.lines.first?.hasPrefix("Inner 12.") == true, "\(harness.lines)")
    #expect(harness.nextWake == nil)
  }
}

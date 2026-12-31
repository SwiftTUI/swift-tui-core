@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

private let timing = Animation.linear(duration: .milliseconds(200))
private let fade = AnyTransition.opacity.animation(timing)

private enum Surface: Sendable {
  case inline, sheet, cover, popover, toast, nestedSheet, directSheet, directCover
  case localState, presenterState
  case panel(backdrop: Bool, keepHost: Bool)
  case content, identity, asymmetric
  case sheetPanel, coverPanel, popoverPanel, toastPanel, alert, confirmation
}

private enum Request: Sendable {
  case plain, transactionOnly, timed, inheritTiming, disabled, onPresenter
}

private struct MotionScene: View {
  var surface: Surface
  var request: Request
  @State private var visible = false

  private var trigger: some View {
    Button("Toggle") {
      switch request {
      case .transactionOnly, .inheritTiming:
        withAnimation(timing) { visible.toggle() }
      case .disabled:
        withAnimation(nil) { visible.toggle() }
      default:
        visible.toggle()
      }
    }
  }

  @ViewBuilder private var payload: some View {
    switch request {
    case .timed, .disabled:
      Text("X").foregroundStyle(Color.white).transition(fade)
    case .inheritTiming:
      Text("X").foregroundStyle(Color.white).transition(AnyTransition.opacity)
    default:
      Text("X").foregroundStyle(Color.white)
    }
  }

  @ViewBuilder private var presentation: some View {
    switch surface {
    case .inline:
      VStack {
        trigger
        if visible { payload }
      }
    case .sheet:
      trigger.sheet("Panel", isPresented: $visible) { payload }
    case .cover:
      trigger.fullScreenCover(isPresented: $visible) { payload }
    case .directSheet:
      trigger.sheet("Panel", isPresented: $visible) {
        Text("X").foregroundStyle(Color.white).transition(fade)
      }
    case .directCover:
      trigger.fullScreenCover(isPresented: $visible) {
        Text("X").foregroundStyle(Color.white).transition(fade)
      }
    case .sheetPanel:
      trigger.sheet(isPresented: $visible, transition: fade) {
        Text("X").foregroundStyle(Color.white)
      }
    case .coverPanel:
      trigger.fullScreenCover(isPresented: $visible, transition: fade) {
        Text("X").foregroundStyle(Color.white)
      }
    case .popoverPanel:
      trigger.popover(isPresented: $visible, transition: fade) {
        Text("X").foregroundStyle(Color.white)
      }
    case .toastPanel:
      trigger.toast(isPresented: $visible, duration: nil, transition: fade) {
        Text("X").foregroundStyle(Color.white)
      }
    case .alert:
      trigger.alert("Alert", isPresented: $visible, transition: fade) {
        Button("OK") {}
      } message: {
        Text("X").foregroundStyle(Color.white)
      }
    case .confirmation:
      trigger.confirmationDialog("Dialog", isPresented: $visible, transition: fade) {
        Button("OK") {}
      } message: {
        Text("X").foregroundStyle(Color.white)
      }
    case .popover:
      trigger.popover(isPresented: $visible) { payload }
    case .toast:
      trigger.toast(isPresented: $visible, duration: nil) { payload }
    case .nestedSheet:
      Text("Base").sheet("Editor", isPresented: .constant(true)) {
        MotionScene(surface: .sheet, request: request)
      }
    case .localState:
      Text("Base").sheet("Panel", isPresented: .constant(true)) {
        MotionScene(surface: .inline, request: request)
      }
    case .presenterState:
      Text("Base").sheet("Panel", isPresented: .constant(true)) {
        VStack {
          trigger
          if visible { payload }
        }
      }
    case .content:
      trigger.presentation(isPresented: $visible, backdrop: .dim(0.35)) {
        Text("X").foregroundStyle(Color.white).transition(fade)
      }
    case .identity:
      trigger.presentation(isPresented: $visible, transition: .identity) {
        Text("X").foregroundStyle(Color.white).transition(fade)
      }
    case .asymmetric:
      trigger.presentation(
        isPresented: $visible, transition: .asymmetric(insertion: fade, removal: .identity)
      ) { Text("X").foregroundStyle(Color.white) }
    case .panel(let backdrop, let keepHost):
      let effect: AnyTransition? =
        switch request {
        case .plain, .transactionOnly, .onPresenter: nil
        case .timed, .disabled: fade
        case .inheritTiming: .opacity
        }
      trigger
        .presentation(
          isPresented: $visible,
          layout: .container(pinned: .bottom, width: .cells(14), height: .cells(4)),
          backdrop: backdrop ? .dim(0.35) : .unchanged,
          transition: effect
        ) { Text("X").foregroundStyle(Color.white) }
        .toast("Always", isPresented: .constant(keepHost), duration: nil)
    }
  }

  var body: some View {
    if request == .onPresenter {
      presentation.transition(fade)
    } else {
      presentation
    }
  }
}

private enum Sample: Equatable {
  case absent, partial, white, unexpected
}

private let immediate: [Sample] = [.absent, .white, .white, .white, .absent, .absent, .absent]
private let animated: [Sample] = [.absent, .absent, .partial, .white, .white, .partial, .absent]

@MainActor
private func trace(
  _ surface: Surface, _ request: Request, motion: RuntimeConfiguration.MotionMode = .normal
) throws -> [Sample] {
  let harness = try RunLoopTestHarness(size: .init(width: 60, height: 16), motion: motion) {
    MotionScene(surface: surface, request: request)
  }
  defer { harness.shutdown() }

  func sample() -> Sample {
    let marker = harness.frame.cells.lazy.flatMap { $0 }.first { $0.character == "X" }
    guard let marker else { return .absent }
    guard let red = marker.style?.foregroundColor?.red else { return .unexpected }
    if red >= 0.99 { return .white }
    return red > 0.01 ? .partial : .unexpected
  }

  try harness.advance(by: .milliseconds(300))
  switch surface {
  case .localState, .presenterState, .nestedSheet:
    try harness.press(KeyPress(.tab))  // Move from the enclosing sheet's close button to Toggle.
  default: break
  }
  let close: KeyPress
  switch surface {
  case .inline, .localState, .presenterState, .toast, .toastPanel: close = KeyPress(.return)
  default: close = KeyPress(.escape)
  }
  var samples = [sample()]
  for key in [KeyPress(.return), close] {
    try harness.press(key)
    samples.append(sample())
    try harness.advance(by: .milliseconds(99))
    samples.append(sample())
    try harness.advance(by: .milliseconds(165))
    samples.append(sample())
  }
  #expect(harness.nextWake == nil)
  return samples
}

private struct QueuedMotionScene: View {
  @State private var first = false
  @State private var second = false

  var body: some View {
    Button("Open both") {
      first = true
      second = true
    }
    .alert("First", isPresented: $first)
    .alert("Second", isPresented: $second, transition: fade)
  }
}

private struct ScopedMotionScene: View {
  @State private var detail = false

  var body: some View {
    Text("Source").sheet("Panel", isPresented: .constant(true)) {
      VStack {
        Button("Toggle") {
          if detail {
            detail = false
          } else {
            withAnimation(timing) { detail = true }
          }
        }
        if detail { Text("Detail").transition(AnyTransition.opacity) }
        IndependentDetail()
      }
    }
  }
}

private struct IndependentDetail: View {
  @State private var enabled = false

  var body: some View {
    VStack {
      Button("Other") { enabled.toggle() }
      if enabled { Text("Sibling").transition(AnyTransition.opacity) }
    }
  }
}

@MainActor
private final class Dismissals {
  var count = 0
}

@MainActor
private struct SlidingEditor: @MainActor View {
  let dismissals: Dismissals
  @State private var visible = false
  @State private var expanded = false

  var body: some View {
    Button("Open") { visible = true }
      .presentation(
        isPresented: $visible,
        layout: expanded
          ? .fill : .container(pinned: .bottom, width: .cells(14), height: .cells(4)),
        transition: .move(edge: .bottom).animation(timing),
        onDismiss: { dismissals.count += 1 },
        content: {
          VStack(alignment: .leading, spacing: 0) {
            Text("X")
            Button("Expand") { expanded.toggle() }
          }
        }
      )
  }
}

@MainActor
@Suite(.serialized)
struct PresentationMotionTests {
  @Test("A portal refresh cannot lend the next write or a sibling its timing")
  func timingIsolation() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 60, height: 18)) {
      ScopedMotionScene()
    }
    defer { harness.shutdown() }
    func click(_ initial: Character) throws {
      let rows = harness.frame.cells
      let y = try #require(rows.firstIndex { $0.contains { $0.character == initial } })
      let x = try #require(rows[y].firstIndex { $0.character == initial })
      let location = Point(x: Double(x), y: Double(y))
      try harness.send(.init(kind: .down(.primary), location: location))
      try harness.send(.init(kind: .up(.primary), location: location))
    }
    try click("T")
    #expect(!harness.lines.joined().contains("Detail"))
    try harness.advance(by: .milliseconds(99))
    #expect(harness.lines.joined().contains("Detail"))
    try click("O")
    #expect(harness.lines.joined().contains("Sibling"))
    try harness.advance(by: .milliseconds(165))
    try click("T")
    #expect(!harness.lines.joined().contains("Detail"))
    #expect(harness.lines.joined().contains("Sibling"))
    #expect(harness.nextWake == nil)
  }

  @Test("The retained helpers can animate their complete styled surfaces")
  func retainedPanels() throws {
    for surface in [
      Surface.sheetPanel, .coverPanel, .popoverPanel, .toastPanel, .alert, .confirmation,
    ] {
      let samples = try trace(surface, .timed)
      #expect(samples == animated, "Surface \(surface)")
    }
  }

  @Test("An alert enters when promoted, never while waiting")
  func queuedPrompt() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 60, height: 16)) {
      QueuedMotionScene()
    }
    defer { harness.shutdown() }
    try harness.press(.init(.return))
    #expect(harness.lines.joined().contains("First"))
    #expect(!harness.lines.joined().contains("Second"))
    #expect(harness.nextWake == nil)
    try harness.press(.init(.escape))
    #expect(!harness.lines.joined().contains("First"))
    #expect(!harness.lines.joined().contains("Second"))
    try harness.advance(by: .milliseconds(99))
    #expect(harness.lines.joined().contains("Second"))
    try harness.advance(by: .milliseconds(165))
    try harness.press(.init(.escape))
    #expect(harness.lines.joined().contains("Second"))
    try harness.advance(by: .milliseconds(264))
    #expect(!harness.lines.joined().contains("Second"))
    #expect(harness.nextWake == nil)
  }

  @Test("Move uses panel bounds, resizing preserves the editor and exit releases the source")
  func boundsAndInterruption() throws {
    let dismissals = Dismissals()
    let harness = try RunLoopTestHarness(size: .init(width: 60, height: 16)) {
      SlidingEditor(dismissals: dismissals)
    }
    defer { harness.shutdown() }
    func markerRows() -> [Int] {
      harness.lines.indices.filter { harness.lines[$0].contains("X") }
    }
    try harness.press(.init(.return))
    #expect(markerRows().isEmpty)
    try harness.advance(by: .milliseconds(99))
    let intermediate = try #require(markerRows().first)
    #expect((13...15).contains(intermediate))
    try harness.advance(by: .milliseconds(165))
    #expect(markerRows() == [12])
    try harness.press(.init(.return))
    #expect(markerRows() == [0])
    try harness.resize(to: .init(width: 44, height: 12))
    #expect(markerRows() == [0])
    #expect(harness.nextWake == nil)
    try harness.press(.init(.escape))
    #expect(dismissals.count == 1)
    try harness.advance(by: .milliseconds(99))
    #expect(markerRows().count == 1)
    try harness.press(.init(.return))
    try harness.advance(by: .milliseconds(40))
    #expect(markerRows().count == 1)
    try harness.advance(by: .milliseconds(200))
    #expect(markerRows() == [0])
    try harness.press(.init(.escape))
    try harness.press(.init(.escape))
    #expect(dismissals.count == 2)
    try harness.advance(by: .milliseconds(264))
    #expect(markerRows().isEmpty)
    #expect(harness.nextWake == nil)
  }

  @Test("Local and presenter-owned writes preserve timing in an open sheet")
  func transactionAcrossPortal() throws {
    for surface in [Surface.inline, .localState, .presenterState] {
      #expect(try trace(surface, .plain) == immediate)
      #expect(try trace(surface, .timed) == animated)
      #expect(try trace(surface, .transactionOnly) == animated)
      #expect(try trace(surface, .inheritTiming) == animated)
      #expect(try trace(surface, .disabled) == immediate)
      #expect(try trace(surface, .timed, motion: .reduced) == immediate)
    }
  }

  @Test("Each toast reads the timing of its own binding through the aggregate host")
  func toastTiming() throws {
    #expect(try trace(.toast, .inheritTiming) == animated)
    #expect(try trace(.toastPanel, .disabled) == immediate)
  }

  @Test("The builder root can opt in without moving the enclosing frame")
  func contentRoot() throws {
    for surface in [
      Surface.directSheet, .directCover, .content, .sheet, .cover, .popover, .toast, .nestedSheet,
    ] {
      #expect(try trace(surface, .timed) == animated, "Surface \(surface)")
    }
  }

  @Test("A presentation stays immediate without an effect or with explicit identity")
  func optIn() throws {
    for surface in [
      Surface.sheet, .cover, .popover, .toast, .nestedSheet, .panel(backdrop: true, keepHost: true),
    ] {
      for request in [Request.plain, .transactionOnly, .onPresenter] {
        #expect(try trace(surface, request) == immediate, "Surface \(surface), request \(request)")
      }
    }
    #expect(try trace(.identity, .timed) == immediate)
  }

  @Test("A panel can be first, last or one of several, with or without dimming")
  func panelBoundary() throws {
    for backdrop in [false, true] {
      for keepHost in [false, true] {
        let target = Surface.panel(backdrop: backdrop, keepHost: keepHost)
        #expect(try trace(target, .timed) == animated, "Surface \(target)")
      }
    }
  }

  @Test("An opening transaction does not give a later Escape its timing")
  func timing() throws {
    let panel = Surface.panel(backdrop: true, keepHost: false)
    let entryOnly: [Sample] = [.absent, .absent, .partial, .white, .absent, .absent, .absent]
    #expect(try trace(panel, .inheritTiming) == entryOnly)
    #expect(try trace(.asymmetric, .timed) == entryOnly)
    #expect(try trace(panel, .timed, motion: .reduced) == immediate)
    // Suppression belongs to the opening write alone. Escape uses the attached curve.
    #expect(
      try trace(panel, .disabled) == [.absent, .white, .white, .white, .white, .partial, .absent])
  }
}

private enum RetainedSurface: CaseIterable, Sendable {
  case alert, dialog, palette, sheet, cover
}

private struct DimSurfaces: SheetStyle, PromptStyle, Equatable {
  var snapshotLabel: String { "DimSurfaces" }

  func resolveStyle(for configuration: PromptStyleConfiguration) -> ResolvedPromptSurfaceStyle {
    var style = configuration.defaultResolvedStyle
    style.backdropOpacity = 0.6
    return style
  }

  func resolveStyle(for configuration: SheetStyleConfiguration) -> ResolvedSheetSurfaceStyle {
    var style = configuration.defaultResolvedStyle
    style.backdropOpacity = 0.6
    return style
  }
}

@MainActor
private final class SurfaceLog {
  var events: [String] = []
}

@MainActor
private struct RetainedSurfaceScene: @MainActor View {
  let surface: RetainedSurface
  let effect: AnyTransition?
  let log: SurfaceLog
  @State private var visible = false

  @ViewBuilder var body: some View {
    let source = Button("Open") {
      log.events.append("opened")
      withAnimation(timing) { visible = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.white)
    let mark = Text("X").foregroundStyle(Color.white)
    let close = { @MainActor in log.events.append("closed") }
    let choice = Button("Choose") { log.events.append("chosen") }
    switch surface {
    case .alert:
      source.alert("Alert", isPresented: $visible, transition: effect, onDismiss: close) {
        choice
      } message: {
        mark
      }
    case .dialog:
      source.confirmationDialog(
        "Dialog", isPresented: $visible, transition: effect, onDismiss: close
      ) {
        choice
      } message: {
        mark
      }
    case .palette:
      source.paletteCommand(name: "X") { log.events.append("command") }
        .paletteSheet("Commands", isPresented: $visible, transition: effect, onDismiss: close)
    case .sheet:
      source.sheet("Editor", isPresented: $visible, transition: effect, onDismiss: close) { mark }
    case .cover:
      source.fullScreenCover(isPresented: $visible, transition: effect, onDismiss: close) { mark }
    }
  }
}

extension PresentationMotionTests {
  @Test("Styled presentations settle to the same cells with or without motion")
  func styledSurfaces() throws {
    for surface in RetainedSurface.allCases {
      let baseline = try exercise(surface, effect: nil, motion: .normal)
      #expect(try exercise(surface, effect: fade, motion: .reduced) == baseline)
      #expect(try exercise(surface, effect: fade, motion: .normal) == baseline)
    }
  }

  private func exercise(
    _ surface: RetainedSurface, effect: AnyTransition?, motion: RuntimeConfiguration.MotionMode
  ) throws -> [String] {
    let log = SurfaceLog()
    let h = try RunLoopTestHarness(size: .init(width: 60, height: 16), motion: motion) {
      RetainedSurfaceScene(surface: surface, effect: effect, log: log)
        .promptStyle(DimSurfaces())
        .sheetStyle(DimSurfaces())
    }
    defer { h.shutdown() }
    func marker() -> Double? {
      h.frame.cells.joined().first { $0.character == "X" }?.style?.foregroundColor?.red
    }
    func corner() throws -> Double {
      try #require(h.frame.cells.first?.first?.style?.backgroundColor?.red)
    }
    let dimmed = surface == .sheet || surface == .dialog || surface == .alert
    let prompt = surface == .alert || surface == .dialog
    let animate = effect != nil && motion == .normal
    let original = h.lines
    let unpainted = try corner()
    try h.press(.init(.return))
    #expect((marker() == nil) == animate, "Opening \(surface)")
    try h.advance(by: .milliseconds(99))
    let entering = try #require(marker())
    let openingBackdrop = try corner()
    try h.advance(by: .milliseconds(165))
    let settled = try #require(marker())
    let painted = try corner()
    let resting = h.lines
    if dimmed { #expect(painted < unpainted) }
    if animate {
      #expect(entering > 0 && entering < settled, "Entering \(surface)")
      if dimmed { #expect(openingBackdrop > painted && openingBackdrop < unpainted) }
    } else {
      #expect(entering == settled)
      #expect(openingBackdrop == painted)
    }
    if prompt {
      let y = try #require(h.lines.firstIndex { $0.contains("Choose") })
      let x = try #require(h.frame.cells[y].firstIndex { $0.character == "C" })
      let point = Point(x: Double(x), y: Double(y))
      try h.send(.init(kind: .down(.primary), location: point))
      try h.send(.init(kind: .up(.primary), location: point))
    } else {
      try h.press(.init(.escape))
    }
    let events = prompt ? ["opened", "chosen", "closed"] : ["opened", "closed"]
    #expect(log.events == events, "Dismissal of \(surface)")
    #expect((marker() != nil) == animate)
    try h.advance(by: .milliseconds(99))
    if animate {
      let leaving = try #require(marker())
      #expect(leaving > 0 && leaving < settled)
      if dimmed {
        let closingBackdrop = try corner()
        #expect(closingBackdrop > painted && closingBackdrop < unpainted)
      }
      // Focus returns before the exit has finished. Return activates the source.
      try h.press(.init(.return))
      #expect(log.events == events + ["opened"])
      try h.advance(by: .milliseconds(66))
      try h.press(.init(.escape))
      #expect(log.events == events + ["opened", "closed"])
    }
    try h.advance(by: .milliseconds(264))
    #expect(h.lines == original)
    #expect(try corner() == unpainted)
    #expect(h.nextWake == nil)
    return resting
  }
}

@MainActor
private final class ToastLog {
  let changes = MainActorConditionSignal()
  var dismissed: [String] = []
  var expired = false
  var presses = 0

  func waitForExpiry() async {
    await changes.wait { self.expired }
  }
}

@MainActor
private struct ToastStackScene: @MainActor View {
  let log: ToastLog
  let expires: Bool
  let effect: AnyTransition?
  @State private var first = false
  @State private var second = false

  var body: some View {
    let live = $second
    let newer = Binding(
      get: { live.wrappedValue },
      set: { value in
        live.wrappedValue = value
        if !value {
          log.expired = true
          log.changes.notify()
        }
      })
    Text("Toggle").focusable()
      .onKeyPress(.character("a")) { _ in
        log.presses += 1
        first.toggle()
        return .handled
      }
      .onKeyPress(.character("b")) { _ in
        log.presses += 1
        second.toggle()
        return .handled
      }
      .toast(
        isPresented: $first, duration: nil, transition: effect,
        onDismiss: { log.dismissed.append("first") }
      ) { Text("Y").foregroundStyle(Color.white) }
      .toast(
        isPresented: newer, duration: expires ? 0.01 : nil, transition: effect,
        onDismiss: { log.dismissed.append("second") }
      ) { Text("X").foregroundStyle(Color.white) }
  }
}

extension PresentationMotionTests {
  @Test("A toast moves the surviving row on entry, dismissal and expiry", arguments: [false, true])
  func toastStack(expires: Bool) async throws {
    let log = ToastLog()
    let h = try RunLoopTestHarness(size: .init(width: 60, height: 16)) {
      ToastStackScene(log: log, expires: expires, effect: fade)
    }
    defer { h.shutdown() }
    func firstRow() throws -> Int {
      try #require(h.lines.firstIndex { $0.contains("Y") })
    }
    func brightness(_ glyph: Character) throws -> Double {
      try #require(
        h.frame.cells.joined().first { $0.character == glyph }?.style?.foregroundColor?.red)
    }
    try h.press(.init(.character("a")))
    #expect(!h.lines.joined().contains("Y"))
    try h.advance(by: .milliseconds(99))
    let firstEntering = try brightness("Y")
    #expect(firstEntering > 0 && firstEntering < 1)
    try h.advance(by: .milliseconds(165))
    let original = try firstRow()
    try h.press(.init(.character("b")))
    #expect(try firstRow() == original)
    func sampleStack() throws -> [Int] {
      var rows: [Int] = []
      for step in 1...8 {
        try h.advance(by: .milliseconds(33))
        // The newly drawn panel must never cover the surviving label.
        rows.append(try firstRow())
        if step == 3 {
          let paint = try brightness("X")
          #expect(paint > 0 && paint < 1)
        }
      }
      return rows
    }
    let entering = try sampleStack()
    let raised = try firstRow()
    #expect(entering == entering.sorted(by: >))
    #expect(entering.contains { raised < $0 && $0 < original })
    #expect(log.dismissed.isEmpty)
    if expires {
      // The task owns the deadline in real time. The frame clock stays at
      // the settled stack until the binding has received its dismissal.
      try await withStageBudget("toast expiry", within: .init(stages: 1), on: ManualStageClock()) {
        await log.waitForExpiry()
      }
      try h.render()
    } else {
      try h.press(.init(.character("b")))
    }
    #expect(log.dismissed == ["second"])
    #expect(try firstRow() == raised)
    let leaving = try sampleStack()
    #expect(leaving == leaving.sorted())
    #expect(leaving.contains { raised < $0 && $0 < original })
    #expect(try firstRow() == original)
    #expect(!h.lines.joined().contains("X"))
    try h.press(.init(.character("a")))
    #expect(log.dismissed == ["second", "first"])
    #expect(log.presses == (expires ? 3 : 4))
    try h.advance(by: .milliseconds(99))
    let firstLeaving = try brightness("Y")
    #expect(firstLeaving > 0 && firstLeaving < 1)
    try h.advance(by: .milliseconds(165))
    #expect(!h.lines.joined().contains("Y"))
    #expect(log.dismissed == ["second", "first"])
    #expect(h.nextWake == nil)
  }

  @Test("Interrupting stack movement continues from the displayed row")
  func interruptToastStack() throws {
    let log = ToastLog()
    let h = try RunLoopTestHarness(size: .init(width: 60, height: 16)) {
      ToastStackScene(log: log, expires: false, effect: fade)
    }
    defer { h.shutdown() }
    func row() throws -> Int { try #require(h.lines.firstIndex { $0.contains("Y") }) }
    try h.press(.init(.character("a")))
    try h.advance(by: .milliseconds(264))
    let original = try row()
    try h.press(.init(.character("b")))
    try h.advance(by: .milliseconds(132))
    let entering = try row()
    #expect(entering < original)
    try h.press(.init(.character("b")))
    let interrupted = try row()
    #expect(interrupted == entering)
    try h.advance(by: .milliseconds(99))
    let leaving = try row()
    try h.press(.init(.character("b")))
    let restarted = try row()
    #expect(restarted == leaving)
    try h.advance(by: .milliseconds(264))
    #expect(try row() < original)
    #expect(log.dismissed == ["second"])
    #expect(h.nextWake == nil)
  }

  @Test("Unmarked and reduced-motion toast stacks settle on the write")
  func immediateToastStack() throws {
    for reduced in [false, true] {
      let log = ToastLog()
      let h = try RunLoopTestHarness(
        size: .init(width: 60, height: 16), motion: reduced ? .reduced : .normal
      ) { ToastStackScene(log: log, expires: false, effect: reduced ? fade : nil) }
      defer { h.shutdown() }
      try h.press(.init(.character("a")))
      let original = try #require(h.lines.firstIndex { $0.contains("Y") })
      try h.press(.init(.character("b")))
      let raised = try #require(h.lines.firstIndex { $0.contains("Y") })
      #expect(raised < original)
      #expect(h.nextWake == nil)
      try h.press(.init(.character("b")))
      #expect(h.lines.firstIndex { $0.contains("Y") } == original)
      #expect(!h.lines.joined().contains("X"))
      #expect(h.nextWake == nil)
    }
  }
}

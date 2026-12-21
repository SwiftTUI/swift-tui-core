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

private struct SlidingEditor: View {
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

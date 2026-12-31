import Testing

@testable import SwiftTUICore
@_spi(Testing) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// The Gallery shell combines scene shortcuts, tab focus, a toolbar and a palette.
@MainActor
@Suite
struct GalleryStyleDispatchTests {
  @Test("A scene shortcut dispatches while focus is inside a TabView descendant")
  func galleryKeyCommandDispatchesIntoTabbedContent() throws {
    let fired = Counter()

    let runLoop = makeRunLoopLocal {
      ToolbarView {
        TabView(selection: .constant(0)) {
          Text("inside").focusable(true).tag(0)
          Text("other").focusable(true).tag(1)
        }
        .tabViewStyle(.literalTabs)
        .toolbarItem(
          .init(
            title: "Palette",
            action: {}
          )
        )
      }.toolbarStyle(DefaultBottomToolbarStyle())
    }
    runLoop.installKeyCommands {
      KeyCommand(
        "Switch to Counter",
        key: .character("1"),
        modifiers: .ctrl,
        action: { fired.increment() }
      )
    }
    try renderInitial(runLoop)

    #expect(runLoop.focusTracker.currentFocusIdentity != nil)

    _ = runLoop.handleKeyPress(KeyPress(.character("1"), modifiers: .ctrl))
    #expect(fired.count == 1)
  }

  @Test("Gallery shortcuts dispatch alongside the matching palette commands")
  func galleryStyleMultipleCommandsDispatch() throws {
    let fired1 = Counter()
    let fired2 = Counter()
    let fired3 = Counter()

    let runLoop = makeRunLoopLocal {
      ToolbarView {
        TabView(selection: .constant(0)) {
          Text("a").focusable(true).tag(0)
          Text("b").focusable(true).tag(1)
          Text("c").focusable(true).tag(2)
        }
        .tabViewStyle(.literalTabs)
        .toolbarItem(.init(title: "P", action: {}))
        .paletteCommand(name: "one", action: {})
        .paletteCommand(name: "two", action: {})
        .paletteCommand(name: "three", action: {})
      }.toolbarStyle(DefaultBottomToolbarStyle())
    }
    runLoop.installKeyCommands {
      KeyCommand("one", key: .character("1"), modifiers: .ctrl) { fired1.increment() }
      KeyCommand("two", key: .character("2"), modifiers: .ctrl) { fired2.increment() }
      KeyCommand("three", key: .character("3"), modifiers: .ctrl) { fired3.increment() }
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("1"), modifiers: .ctrl))
    _ = runLoop.handleKeyPress(KeyPress(.character("2"), modifiers: .ctrl))
    _ = runLoop.handleKeyPress(KeyPress(.character("3"), modifiers: .ctrl))

    #expect(fired1.count == 1)
    #expect(fired2.count == 1)
    #expect(fired3.count == 1)
  }

  @Test("Palette command action mutates @State owned by an outer View")
  func paletteCommandActionMutatesState() throws {
    let runLoop = makeRunLoopLocal {
      GalleryStyleOuter()
    }
    try renderInitial(runLoop)

    runLoop.scheduler.requestInvalidation(of: [runLoop.rootIdentity])
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    // Return activates the selected row from the focused filter.
    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(surfaceText.contains("Switch"), "absorbed command did not render:\n\(surfaceText)")

    _ = runLoop.handleKeyPress(KeyPress(.return))
    var activationFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &activationFrames)

    #expect(GalleryStyleOuter.selectionSink.value == 1)
  }

  @Test("Palette commands do not duplicate across partial-invalidation re-resolves")
  func paletteCommandsDoNotAccumulate() throws {
    let runLoop = makeRunLoopLocal(terminalSize: CellSize(width: 40, height: 12)) {
      PaletteDupProbeRoot()
    }
    try renderInitial(runLoop)

    // Repeated invalidations must replace the previous contribution snapshot.
    for _ in 0..<10 {
      PaletteDupProbeRoot.tickSource.update { $0 += 1 }
      runLoop.scheduler.requestInvalidation(of: [runLoop.rootIdentity])
      var acquiredFrames = 0
      try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    }

    let surfaceText = latestSurfaceText(for: runLoop)
    for name in ["Alpha probe", "Bravo probe", "Charlie probe"] {
      let occurrences = surfaceText.ranges(of: name).count
      #expect(
        occurrences == 1,
        "expected '\(name)' exactly once after re-resolves, got \(occurrences):\n\(surfaceText)"
      )
    }
  }

  @Test("Alt+digit shortcut fires via the input path")
  func altDigitDispatches() throws {
    let fired = Counter()

    let runLoop = makeRunLoopLocal {
      TabView(selection: .constant(0)) {
        Text("x").focusable(true).tag(0)
      }
      .tabViewStyle(.literalTabs)
    }
    runLoop.installKeyCommands {
      KeyCommand(
        "Switch to tab 1",
        key: .character("1"),
        modifiers: .alt,
        action: { fired.increment() }
      )
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("1"), modifiers: .alt))
    #expect(fired.count == 1)
  }

  @Test("Gallery-exact flow: ⌃K presents the palette on the next runtime input frame")
  func galleryExactFlowPresentsPaletteImmediatelyAfterRuntimeInput() throws {
    GallerySimulator.reset()

    let runLoop = makeRunLoopLocal(
      terminalSize: .init(width: 60, height: 16)
    ) {
      GallerySimulator()
    }
    runLoop.installKeyCommands { values in
      if let show = values.galleryPalette {
        KeyCommand("Command palette", key: .character("k"), modifiers: .ctrl) {
          show.wrappedValue = true
        }
      }
    }
    try renderInitial(runLoop)
    try settleGalleryPaletteEnvironment(runLoop)

    let reason = runLoop.handle(
      .input(.key(.character("k"), modifiers: .ctrl))
    )
    #expect(reason == nil)

    var rendered = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &rendered)

    let surfaceText = latestSurfaceText(for: runLoop)
    // The dropdown renders the commands without a title bar.
    #expect(!surfaceText.contains("Command palette"))
    #expect(surfaceText.contains("Alpha probe"), "palette body did not render:\n\(surfaceText)")
  }

  @Test("Wrapper-hosted gallery palette still presents immediately after ⌃K")
  func wrapperHostedGalleryPresentsPaletteImmediatelyAfterRuntimeInput() throws {
    GallerySimulator.reset()

    let runLoop = makeRunLoopLocal(
      terminalSize: .init(width: 60, height: 16)
    ) {
      WrappedGallerySimulator()
    }
    runLoop.installKeyCommands { values in
      if let show = values.galleryPalette {
        KeyCommand("Command palette", key: .character("k"), modifiers: .ctrl) {
          show.wrappedValue = true
        }
      }
    }
    try renderInitial(runLoop)
    try settleGalleryPaletteEnvironment(runLoop)

    let reason = runLoop.handle(
      .input(.key(.character("k"), modifiers: .ctrl))
    )
    #expect(reason == nil)

    var rendered = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &rendered)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(!surfaceText.contains("Command palette"))
    #expect(surfaceText.contains("Alpha probe"), "palette body did not render:\n\(surfaceText)")
  }

}

@MainActor
private final class LockedBoxLocal<T> {
  private var _value: T
  init(initial: T) { _value = initial }
  var value: T { _value }
  func update(_ mutate: (inout T) -> Void) { mutate(&_value) }
}

@MainActor
private struct GallerySimulator: @MainActor View {
  static func reset() {}

  @State private var isPaletteOpen: Bool = false

  var body: some View {
    galleryBody()
  }

  @ViewBuilder
  private func galleryBody() -> some View {
    ToolbarView {
      TabView(selection: .constant(0)) {
        Text("body").focusable(true).tag(0)
      }
      .tabViewStyle(.literalTabs)
      .toolbarItem(.init(title: "⌃K Palette", action: {}))
      .paletteCommand(name: "Alpha probe", action: {})
      .paletteCommand(name: "Bravo probe", action: {})
      .paletteCommand(name: "Charlie probe", action: {})
    }.toolbarStyle(DefaultBottomToolbarStyle())
      .paletteSheet("Command palette", isPresented: $isPaletteOpen)
      .focusedSceneValue(\.galleryPalette, $isPaletteOpen)
  }
}

@MainActor
private struct WrappedGallerySimulator: @MainActor View {
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      GallerySimulator()
    }
  }
}

@MainActor
private struct PaletteDupProbeRoot: @MainActor View {
  static let tickSource = LockedBoxLocal<Int>(initial: 0)

  @State private var tick: Int = 0

  var body: some View {
    TabView(selection: .constant(0)) {
      Text("tick=\(tick)").focusable(true).tag(0)
    }
    .tabViewStyle(.literalTabs)
    .paletteCommand(name: "Alpha probe", action: {})
    .paletteCommand(name: "Bravo probe", action: {})
    .paletteCommand(name: "Charlie probe", action: {})
    .paletteSheet("__capture", isPresented: .constant(true))
    .onAppear {
      tick = Self.tickSource.value
    }
  }
}

@MainActor
private struct GalleryStyleOuter: @MainActor View {
  @State private var selection: Int = 0

  static let selectionSink = LockedBoxLocal<Int>(initial: 0)

  var body: some View {
    TabView(selection: $selection) {
      Text("zero").focusable(true).tag(0)
      Text("one").focusable(true).tag(1)
    }
    .tabViewStyle(.literalTabs)
    .paletteCommand(
      name: "Switch",
      action: {
        selection = 1
        Self.selectionSink.update { $0 = selection }
      }
    )
    .paletteSheet("__capture", isPresented: .constant(true))
  }
}

@MainActor
private func makeRunLoopLocal<V: View>(
  terminalSize: CellSize = .init(width: 40, height: 10),
  @ViewBuilder content: @escaping () -> V
) -> RunLoop<Int, V> {
  let terminal = GalleryStyleTerminalHost(surfaceSizeProvider: { terminalSize })
  let rootIdentity = testIdentity("GalleryStyleRoot")
  var environmentValues = EnvironmentValues()
  environmentValues.terminalAppearance = terminal.appearance
  environmentValues.terminalSize = terminalSize
  let focusTracker = FocusTracker(invalidationIdentities: [rootIdentity])
  let runLoop = RunLoop(
    rootIdentity: rootIdentity,
    host: terminal,
    terminalInputReader: GalleryStyleInputReader(),
    signalReader: GalleryStyleSignalReader(),
    scheduler: FrameScheduler(),
    sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [rootIdentity]),
    focusTracker: focusTracker,
    environmentValues: environmentValues,
    proposal: .init(width: terminalSize.width, height: terminalSize.height),
    viewBuilder: { _, _ in content() }
  )
  focusTracker.invalidator = runLoop.scheduler
  return runLoop
}

@MainActor
private func renderInitial<State, V: View>(_ runLoop: RunLoop<State, V>) throws {
  runLoop.scheduler.requestInvalidation(of: [runLoop.rootIdentity])
  var acquiredFrames = 0
  try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
  runLoop.renderer.enableSelectiveEvaluation()
}

@MainActor
private func settleGalleryPaletteEnvironment<State, V: View>(
  _ runLoop: RunLoop<State, V>
) throws {
  for _ in 0..<3 {
    runLoop.scheduler.requestInvalidation(of: [runLoop.rootIdentity])
    var rendered = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &rendered)
  }
}

@MainActor
private func latestSurfaceText<State, V: View>(
  for runLoop: RunLoop<State, V>
) -> String {
  guard let terminal = runLoop.host as? GalleryStyleTerminalHost,
    let surface = terminal.latestSurface
  else {
    return ""
  }
  return surface.lines.joined(separator: "\n")
}

private final class GalleryStyleTerminalHost: TerminalHost {
  var surfaceSize: CellSize { surfaceSizeProvider() }
  let capabilityProfile: TerminalCapabilityProfile
  let appearance: TerminalAppearance
  var graphicsCapabilities: TerminalGraphicsCapabilities { .init() }
  var theme: Theme? { nil }
  private(set) var latestSurface: RasterSurface?
  private let surfaceSizeProvider: () -> CellSize

  init(
    surfaceSizeProvider: @escaping () -> CellSize,
    capabilityProfile: TerminalCapabilityProfile = .previewUnicode,
    appearance: TerminalAppearance = .fallback
  ) {
    self.surfaceSizeProvider = surfaceSizeProvider
    self.capabilityProfile = capabilityProfile
    self.appearance = appearance
  }

  func enterSession() throws {}
  func exitSession() throws {}
  func writeInvalidatingBaseline(_: String) throws {}
  func clearScreen() throws {}
  func moveCursor(to _: CellPoint) throws {}

  @discardableResult
  func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
    latestSurface = surface
    return HostOutputMetrics(
      bytesWritten: 0, linesTouched: surface.lines.count, cellsChanged: 0)
  }
}

extension GalleryStyleTerminalHost: DamageAwareHost {
  func present(_ surface: RasterSurface, damage: HostDamage?) throws
    -> HostOutputMetrics
  {
    try present(surface)
  }
}

private final class GalleryStyleInputReader: TerminalInputReading {
  func inputEvents() -> AsyncStream<InputEvent> {
    AsyncStream { $0.finish() }
  }
}

private final class GalleryStyleSignalReader: SignalReading {
  func events() -> AsyncStream<String> {
    AsyncStream { $0.finish() }
  }
}

private enum PaletteOpenBindingKey: FocusedValueKey { typealias Value = Binding<Bool> }

extension FocusedValues {
  fileprivate var galleryPalette: Binding<Bool>? {
    get { self[PaletteOpenBindingKey.self] }
    set { self[PaletteOpenBindingKey.self] = newValue }
  }
}

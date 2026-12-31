import Testing

@testable import SwiftTUICore
@_spi(Testing) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

// Fixtures publish actions from the state owner under test. Install this builder
// on their scene or test run loop so the same input paths run in both hosts.
private enum FixtureCommandKey: FocusedValueKey { typealias Value = [KeyCommand] }
private enum SecondaryFixtureCommandKey: FocusedValueKey { typealias Value = [KeyCommand] }
private enum ThirdFixtureCommandKey: FocusedValueKey { typealias Value = [KeyCommand] }

extension FocusedValues {
  var fixtureCommands: [KeyCommand]? {
    get { self[FixtureCommandKey.self] }
    set { self[FixtureCommandKey.self] = newValue }
  }

  var secondaryFixtureCommands: [KeyCommand]? {
    get { self[SecondaryFixtureCommandKey.self] }
    set { self[SecondaryFixtureCommandKey.self] = newValue }
  }

  var thirdFixtureCommands: [KeyCommand]? {
    get { self[ThirdFixtureCommandKey.self] }
    set { self[ThirdFixtureCommandKey.self] = newValue }
  }
}

@KeyCommandsBuilder
func fixtureCommands(_ values: FocusedValues) -> KeyCommandSet {
  for item in values.fixtureCommands ?? [] { item }
  for item in values.secondaryFixtureCommands ?? [] { item }
  for item in values.thirdFixtureCommands ?? [] { item }
}

@MainActor
@Suite
struct KeyCommandDispatchTests {
  @Test("A focused editor can use its scene shortcut")
  func endToEndDispatch() throws {
    let fired = Counter()

    let runLoop = makeRunLoop {
      Text("inside").focusable(true)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
              fired.increment()
            }
          ])
    }
    try renderInitial(runLoop)

    #expect(runLoop.focusTracker.currentFocusIdentity != nil)

    _ = runLoop.handleKeyPress(KeyPress(.character("s"), modifiers: .ctrl))
    #expect(fired.count == 1)
  }

  @Test("F5 fires a bare function-key command")
  func bareFunctionKeyDispatches() throws {
    let fired = Counter()

    let runLoop = makeRunLoop {
      Text("inside").focusable(true)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Refresh", key: .functionKey(5), modifiers: []) {
              fired.increment()
            }
          ])
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.functionKey(5)))
    #expect(fired.count == 1)
  }

  @Test("Bare character keys never dispatch commands (typing stays reserved)")
  func bareCharacterKeyDoesNotDispatch() throws {
    let fired = Counter()

    let runLoop = makeRunLoop {
      Text("inside").focusable(true)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Bad", key: .character("s"), modifiers: []) {
              fired.increment()
            }
          ])
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("s")))
    #expect(fired.count == 0)
  }

  @Test("keyCommand does not fire when modifiers don't match")
  func modifierMismatchDoesNotFire() throws {
    let fired = Counter()

    let runLoop = makeRunLoop {
      Text("inside").focusable(true)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Save", key: .character("s"), modifiers: .ctrl) {
              fired.increment()
            }
          ])
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("s"), modifiers: .alt))
    #expect(fired.count == 0)
  }

  @Test("keyCommand-registered Ctrl+C takes precedence over the default exit")
  func consumerCtrlCOverridesDefaultExit() throws {
    let fired = Counter()

    let runLoop = makeRunLoop {
      Text("inside").focusable(true)
        .focusedSceneValue(
          \.fixtureCommands,
          [
            KeyCommand("Intercept", key: .character("c"), modifiers: .ctrl) {
              fired.increment()
            }
          ])
    }
    try renderInitial(runLoop)

    let reason = runLoop.handleKeyPress(KeyPress(.character("c"), modifiers: .ctrl))
    #expect(reason == nil)
    #expect(fired.count == 1)
  }

  @Test("The first declaration of Ctrl+S wins")
  func firstDeclarationWins() throws {
    let ancestorFired = Counter()
    let descendantFired = Counter()

    let runLoop = makeRunLoop {
      Group {
        Text("leaf").focusable(true)
          .focusedSceneValue(
            \.secondaryFixtureCommands,
            [
              KeyCommand("Inner save", key: .character("s"), modifiers: .ctrl) {
                descendantFired.increment()
              }
            ])
      }
      .focusedSceneValue(
        \.fixtureCommands,
        [
          KeyCommand("Outer save", key: .character("s"), modifiers: .ctrl) {
            ancestorFired.increment()
          }
        ])
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("s"), modifiers: .ctrl))
    #expect(ancestorFired.count == 1)
    #expect(descendantFired.count == 0)
  }

  @Test("A disabled winner consumes the binding")
  func disabledFirstDeclarationBlocksLaterOnes() throws {
    let descendantFired = Counter()

    let runLoop = makeRunLoop {
      Group {
        Text("leaf").focusable(true)
          .focusedSceneValue(
            \.secondaryFixtureCommands,
            [
              KeyCommand("Inner save", key: .character("s"), modifiers: .ctrl) {
                descendantFired.increment()
              }
            ])
      }
      .focusedSceneValue(
        \.fixtureCommands,
        [
          KeyCommand(
            "Outer save",
            key: .character("s"),
            modifiers: .ctrl,
            isEnabled: false
          ) {}
        ])
    }
    try renderInitial(runLoop)

    _ = runLoop.handleKeyPress(KeyPress(.character("s"), modifiers: .ctrl))
    #expect(descendantFired.count == 0)
  }

  @Test("keyCommand root invalidation redraws imperative route changes")
  func keyCommandRootInvalidationRedrawsImperativeRouteChanges() throws {
    let model = KeyCommandRouterModel()
    let runLoop = makeRunLoop {
      KeyCommandRouterFixture(model: model)
    }
    try renderInitial(runLoop)

    #expect(latestSurfaceText(for: runLoop).contains("detail"))

    _ = runLoop.handle(.input(.key(.character("b"), modifiers: .ctrl)))
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(acquiredFrames > 0)
    #expect(surfaceText.contains("picker"))
    #expect(!surfaceText.contains("detail"))
  }

  @Test("keyCommand fires after list activation routes into a new detail")
  func keyCommandDispatchesAfterListActivationRouteChange() throws {
    let runLoop = makeRunLoop {
      KeyCommandListRouteFixture()
    }
    try renderInitial(runLoop)

    let rowIdentity = try #require(
      runLoop.routingSemanticSnapshot.focusRegions.map(\.identity).first {
        $0.description.contains("ListRow[0]")
      })
    // Focus the row before activating. Hosting-region Panels are no longer focus
    // targets, so focus already rests on the row (the first focusable leaf) and
    // setFocus is a no-op; assert the row is focused rather than that focus moved.
    runLoop.focusTracker.setFocus(to: rowIdentity)
    #expect(runLoop.focusTracker.currentFocusIdentity == rowIdentity)

    _ = runLoop.handle(.input(.key(.return)))
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    #expect(latestSurfaceText(for: runLoop).contains("detail"))

    _ = runLoop.handle(.input(.key(.character("b"), modifiers: .ctrl)))
    acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(surfaceText.contains("Open"))
    #expect(!surfaceText.contains("detail"))
  }

  @Test("keyCommand fires after route change to a detail with no focusable child")
  func keyCommandDispatchesAfterRouteChangeToUnfocusedDetail() throws {
    let runLoop = makeRunLoop {
      KeyCommandListRouteFixture(detailHasFocusableChild: false)
    }
    try renderInitial(runLoop)

    let rowIdentity = try #require(
      runLoop.routingSemanticSnapshot.focusRegions.map(\.identity).first {
        $0.description.contains("ListRow[0]")
      })
    // Focus the row before activating. Hosting-region Panels are no longer focus
    // targets, so focus already rests on the row (the first focusable leaf) and
    // setFocus is a no-op; assert the row is focused rather than that focus moved.
    runLoop.focusTracker.setFocus(to: rowIdentity)
    #expect(runLoop.focusTracker.currentFocusIdentity == rowIdentity)

    _ = runLoop.handle(.input(.key(.return)))
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    #expect(latestSurfaceText(for: runLoop).contains("detail"))
    #expect(runLoop.focusTracker.currentFocusIdentity == nil)

    _ = runLoop.handle(.input(.key(.character("b"), modifiers: .ctrl)))
    acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(surfaceText.contains("Open"))
    #expect(!surfaceText.contains("detail"))
  }

  @Test("keyCommand fires after mouse list activation routes into a new detail")
  func keyCommandDispatchesAfterMouseListActivationRouteChange() throws {
    let runLoop = makeRunLoop {
      KeyCommandListRouteFixture()
    }
    try renderInitial(runLoop)

    let rowIdentity = try #require(
      runLoop.routingSemanticSnapshot.focusRegions.map(\.identity).first {
        $0.description.contains("ListRow[0]")
      })
    let rowRegion = try #require(
      runLoop.routingSemanticSnapshot.interactionRegions.first { $0.identity == rowIdentity })
    let rowCenter = CellPoint(
      x: rowRegion.rect.origin.x + rowRegion.rect.size.width / 2,
      y: rowRegion.rect.origin.y + rowRegion.rect.size.height / 2
    )

    _ = runLoop.handle(.input(.mouse(.init(kind: .down(.primary), location: Point(rowCenter)))))
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    _ = runLoop.handle(.input(.mouse(.init(kind: .up(.primary), location: Point(rowCenter)))))
    acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    #expect(latestSurfaceText(for: runLoop).contains("detail"))

    _ = runLoop.handle(.input(.key(.character("b"), modifiers: .ctrl)))
    acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(surfaceText.contains("Open"))
    #expect(!surfaceText.contains("detail"))
  }

  @Test("keyCommand fires after batched mouse click routes into a new detail")
  func keyCommandDispatchesAfterBatchedMouseListActivationRouteChange() throws {
    let runLoop = makeRunLoop {
      KeyCommandListRouteFixture()
    }
    try renderInitial(runLoop)

    let rowIdentity = try #require(
      runLoop.routingSemanticSnapshot.focusRegions.map(\.identity).first {
        $0.description.contains("ListRow[0]")
      })
    let rowRegion = try #require(
      runLoop.routingSemanticSnapshot.interactionRegions.first { $0.identity == rowIdentity })
    let rowCenter = CellPoint(
      x: rowRegion.rect.origin.x + rowRegion.rect.size.width / 2,
      y: rowRegion.rect.origin.y + rowRegion.rect.size.height / 2
    )

    _ = runLoop.handle(.input(.mouse(.init(kind: .down(.primary), location: Point(rowCenter)))))
    _ = runLoop.handle(.input(.mouse(.init(kind: .up(.primary), location: Point(rowCenter)))))
    var acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    #expect(latestSurfaceText(for: runLoop).contains("detail"))
    #expect(
      runLoop.sceneKeyCommands.bindings[KeyBinding(key: .character("b"), modifiers: .ctrl)] != nil)

    _ = runLoop.handle(.input(.key(.character("b"), modifiers: .ctrl)))
    acquiredFrames = 0
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    let surfaceText = latestSurfaceText(for: runLoop)
    #expect(surfaceText.contains("Open"))
    #expect(!surfaceText.contains("detail"))
  }
}

@MainActor
private func makeRunLoop<V: View>(
  @ViewBuilder content: @escaping () -> V
) -> RunLoop<Int, V> {
  let terminalSize = CellSize(width: 30, height: 8)
  let terminal = KeyCommandTerminalHost(surfaceSizeProvider: { terminalSize })
  let rootIdentity = testIdentity("KeyCommandRoot")
  var environmentValues = EnvironmentValues()
  environmentValues.terminalAppearance = terminal.appearance
  environmentValues.terminalSize = terminalSize
  let focusTracker = FocusTracker(invalidationIdentities: [rootIdentity])
  let runLoop = RunLoop(
    rootIdentity: rootIdentity,
    host: terminal,
    terminalInputReader: KeyCommandInputReader(),
    signalReader: KeyCommandSignalReader(),
    scheduler: FrameScheduler(),
    sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [rootIdentity]),
    focusTracker: focusTracker,
    environmentValues: environmentValues,
    proposal: .init(width: terminalSize.width, height: terminalSize.height),
    viewBuilder: { _, _ in content() }
  )
  runLoop.installKeyCommands(fixtureCommands)
  focusTracker.invalidator = runLoop.scheduler
  return runLoop
}

@MainActor
private func latestSurfaceText<State, V: View>(
  for runLoop: RunLoop<State, V>
) -> String {
  guard let terminal = runLoop.host as? KeyCommandTerminalHost,
    let surface = terminal.latestSurface
  else {
    return ""
  }
  return surface.lines.joined(separator: "\n")
}

@MainActor
private func renderInitial<State, V: View>(_ runLoop: RunLoop<State, V>) throws {
  runLoop.scheduler.requestInvalidation(of: [runLoop.rootIdentity])
  var acquiredFrames = 0
  try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
  runLoop.renderer.enableSelectiveEvaluation()
}

@MainActor
final class Counter {
  private(set) var count = 0
  func increment() { count += 1 }
}

@MainActor
private final class KeyCommandRouterModel {
  var showingDetail = true
}

@MainActor
private struct KeyCommandRouterFixture: @MainActor View {
  let model: KeyCommandRouterModel

  var body: some View {
    if model.showingDetail {
      Group {
        VStack(alignment: .leading, spacing: 0) {
          Text("detail").focusable(true)
          Text("detail stale row")
          Text("detail stale footer")
        }
      }
      .focusedSceneValue(
        \.fixtureCommands,
        [
          KeyCommand("Back", key: .character("b"), modifiers: .ctrl) {
            model.showingDetail = false
          }
        ])
    } else {
      Text("picker").focusable(true)
    }
  }
}

@MainActor
private struct KeyCommandListRouteFixture: @MainActor View {
  @State private var showingDetail = false
  @State private var selection: Int?

  var detailHasFocusableChild = true

  var body: some View {
    if showingDetail {
      Group {
        if detailHasFocusableChild {
          Text("detail").focusable(true)
        } else {
          Text("detail")
        }
      }
      .focusedSceneValue(
        \.fixtureCommands,
        [
          KeyCommand("Back", key: .character("b"), modifiers: .ctrl) {
            showingDetail = false
          }
        ])
    } else {
      Group {
        List(selection: $selection, onActivate: { _ in showingDetail = true }) {
          Text("Open").tag(0)
        }
      }
    }
  }
}

private final class KeyCommandTerminalHost: TerminalHost {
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

extension KeyCommandTerminalHost: DamageAwareHost {
  func present(_ surface: RasterSurface, damage: HostDamage?) throws
    -> HostOutputMetrics
  {
    try present(surface)
  }
}

private final class KeyCommandInputReader: TerminalInputReading {
  func inputEvents() -> AsyncStream<InputEvent> {
    AsyncStream { $0.finish() }
  }
}

private final class KeyCommandSignalReader: SignalReading {
  func events() -> AsyncStream<String> {
    AsyncStream { $0.finish() }
  }
}

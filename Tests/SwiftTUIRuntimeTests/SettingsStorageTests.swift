@_spi(Testing) import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import SwiftTUIViews
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsStorageTests {
  @Test("Projected writes update a sibling and survive removing both views")
  func projectedWritesAndRemount() throws {
    let store = SettingsStore()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("settings"), size: .init(width: 32, height: 8)
    ) {
      SettingsPanel().defaultAppStorage(store)
    }
    defer { harness.shutdown() }

    #expect(harness.frame.contains("App 0 Scene 0"))
    try harness.clickText("Increment")
    #expect(harness.frame.contains("App 1 Scene 0"))
    try harness.clickText("Advance")
    #expect(harness.frame.contains("App 1 Scene 10"))
    try harness.clickText("Toggle")
    try #require(!harness.frame.contains("Scene"))
    try harness.clickText("Toggle")
    #expect(harness.frame.contains("App 1 Scene 10"))
    try harness.clickText("Advance")
    #expect(harness.frame.contains("App 1 Scene 20"))
  }

  @Test("A reused declaration and its bindings stay with the nearest override and renderer")
  func capturedStores() throws {
    let outer = SettingsStore()
    let inner = SettingsStore()
    let explicit = SettingsStore()
    let first = DefaultRenderer()
    let second = DefaultRenderer()
    let log = SettingsCaptures()
    let view = SettingsProbe(explicit: explicit, log: log)
    _ = first.render(view.defaultAppStorage(inner).defaultAppStorage(outer))
    let original = try #require(log.last)
    _ = second.render(view.defaultAppStorage(outer))
    let peer = try #require(log.last)

    original.edit()
    original.scene.wrappedValue = "first"
    #expect(original.app.wrappedValue == "edited")
    #expect(peer.app.wrappedValue == nil)
    #expect(peer.scene.wrappedValue == nil)
    #expect(AppStorage<String?>("note", store: inner).wrappedValue == "edited")
    #expect(AppStorage<String?>("note", store: outer).wrappedValue == nil)
    #expect(AppStorage<String?>("note", store: explicit).wrappedValue == "explicit")
    _ = first.render(Text("removed"))
    _ = first.render(view.defaultAppStorage(outer))
    let remounted = try #require(log.last)
    #expect(remounted.scene.wrappedValue == "first")
    #expect(remounted.app.wrappedValue == nil)
    original.app.wrappedValue = nil
    #expect(AppStorage<String?>("note", store: inner).wrappedValue == nil)
  }

  @Test("Same-ID sessions share the window's app store and retain their own scene values")
  func hostedSessionLifetimes() async throws {
    let app = SettingsApp()
    let count = AppStorage(wrappedValue: 0, "count", store: app.store)
    count.wrappedValue = 3
    let first = SettingsFrames()
    let second = SettingsFrames()
    let owner = try first.session(for: app)
    let peer = try second.session(for: app)
    defer {
      owner.stop()
      peer.stop()
    }

    let originalRun = Task { try await owner.start() }
    try await first.wait(for: "App 3 Scene 0")
    let increment = InputEvent.key(.functionKey(5))
    owner.send(increment)
    try await first.wait(for: "App 4 Scene 10")

    let peerRun = Task { try await peer.start() }
    try await second.wait(for: "App 4 Scene 0")
    owner.send(increment)
    try await first.wait(for: "App 5 Scene 20")
    // No input or explicit refresh should be needed in the other window.
    try await second.wait(for: "App 5 Scene 0")

    owner.stop()
    #expect(try await originalRun.value == .inputEnded)
    peer.send(increment)
    try await second.wait(for: "App 6 Scene 10")
    let restartedRun = Task { try await owner.start() }
    try await first.wait(for: "App 6 Scene 20")
    #expect(count.wrappedValue == 6)

    owner.stop()
    peer.stop()
    #expect(try await restartedRun.value == .inputEnded)
    #expect(try await peerRun.value == .inputEnded)
  }
}

private struct SettingsApp: App {
  let store: SettingsStore

  nonisolated init() {
    store = SettingsStore()
  }

  var body: some Scene {
    WindowGroup(id: "settings") { SettingsPanel() }
      .defaultAppStorage(store)
      .keyCommands(fixtureCommands)
  }
}

private struct SettingsPanel: View {
  @State private var isVisible = true

  var body: some View {
    VStack {
      Button("Toggle") { isVisible.toggle() }
      if isVisible {
        SettingsWriter()
        SettingsReadout()
      }
    }
  }
}

private struct SettingsWriter: View {
  @AppStorage("count") private var app = 0
  @SceneStorage("count") private var scene = 0

  var body: some View {
    let shared = $app
    let local = $scene
    HStack {
      Button("Increment") { shared.wrappedValue += 1 }
      Button("Advance") { local.wrappedValue += 10 }
    }
    .focusedSceneValue(
      \.fixtureCommands,
      [
        KeyCommand("Increment", key: .functionKey(5), modifiers: []) {
          app += 1
          scene += 10
        }
      ])
  }
}

private struct SettingsReadout: View {
  @AppStorage("count") private var app = 0
  @SceneStorage("count") private var scene = 0

  var body: some View {
    Text("App \(app) Scene \(scene)")
  }
}

@MainActor
private final class SettingsFrames {
  private let updates = MainActorConditionSignal()
  private let frames = ManualStageClock()
  private var text = ""

  func session(for app: SettingsApp) throws -> HostedSceneSession {
    let host = NativeRasterHost(
      surfaceSize: .init(width: 32, height: 8), appearance: .fallback,
      onFrame: { frame in
        self.text = frame.raster.lines.joined(separator: "\n")
        self.updates.notify()
        self.frames.advance()
      })
    return try HostedSceneSession(for: app, sceneID: "settings", host: host)
  }

  func wait(for label: String) async throws {
    try await updates.wait(
      until: { self.text.contains(label) }, for: label,
      within: .init(stages: 32), on: frames)
  }
}

@MainActor
private final class SettingsCaptures {
  var last: (app: Binding<String?>, scene: Binding<String?>, edit: @MainActor () -> Void)?

  func capture(
    app: Binding<String?>, scene: Binding<String?>, edit: @escaping @MainActor () -> Void
  ) {
    last = (app, scene, edit)
  }
}

@MainActor
private struct SettingsProbe: @MainActor View {
  let log: SettingsCaptures
  @AppStorage("note") private var note: String?
  @SceneStorage("note") private var draft: String?
  @AppStorage private var pinned: String?

  init(explicit: SettingsStore, log: SettingsCaptures) {
    self.log = log
    _pinned = AppStorage("note", store: explicit)
  }

  var body: some View {
    let _ = log.capture(app: $note, scene: $draft) {
      note = "edited"
      pinned = "explicit"
    }
    Text(note ?? "empty")
  }
}

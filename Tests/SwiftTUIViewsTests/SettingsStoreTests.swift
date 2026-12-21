import Foundation
import Observation
import SwiftTUIViews
import Synchronization
import Testing

@MainActor
struct SettingsStoreTests {
  @Test("Defaults belong to each declaration, and only changes to the observed key notify")
  func defaultsAndObservation() {
    let store = SettingsStore()
    let first = AppStorage(wrappedValue: 1, "count", store: store)
    let second = AppStorage(wrappedValue: 2, "count", store: store)
    let other = AppStorage(wrappedValue: 0, "other", store: store)
    #expect(first.wrappedValue == 1)
    #expect(second.wrappedValue == 2)
    first.wrappedValue = 1
    #expect(second.wrappedValue == 1)
    let changed = Atomic(false)
    withObservationTracking {
      _ = first.wrappedValue
    } onChange: {
      changed.store(true, ordering: .relaxed)
    }
    other.wrappedValue = 7
    second.wrappedValue = 1
    let notifiedBeforeChange = changed.load(ordering: .relaxed)
    #expect(!notifiedBeforeChange)
    second.projectedValue.wrappedValue = 3
    let notifiedAfterChange = changed.load(ordering: .relaxed)
    #expect(notifiedAfterChange)
    #expect(first.wrappedValue == 3)
    #expect(AppStorage(wrappedValue: "missing", "count", store: store).wrappedValue == "missing")
    #expect(AppStorage(wrappedValue: 0, "count", store: SettingsStore()).wrappedValue == 0)
  }

  @Test("The executable selects a durable namespace independently of the run log")
  func executableNamespace() throws {
    let environment = [
      "HOME": "/home/me", "LOCALAPPDATA": "C:\\Users\\me\\AppData\\Local",
      "XDG_CONFIG_HOME": "/config", "SWIFTTUI_DEBUG_DIR": "/tmp/debug",
    ]
    func directory(_ name: String) -> String? {
      AppStorageFiles.standardDirectory(executable: name, environment: { environment[$0] })
    }
    #if os(Windows)
      let base = "C:/Users/me/AppData/Local"
    #elseif canImport(Darwin)
      let base = "/home/me/Library/Application Support"
    #else
      let base = "/config"
      let fallback = AppStorageFiles.standardDirectory(executable: "demo") {
        $0 == "HOME" ? "/home/me" : "relative"
      }
      #expect(fallback == "/home/me/.config/swifttui/app-demo")
    #endif
    #expect(directory("/bin/demo") == base + "/swifttui/app-demo")
    #expect(directory("/another/path/demo") == directory("demo"))
    #expect(directory("Demo") != directory("demo"))
    #expect(directory("a+b") != directory("a_b"))
    #expect(directory("..") == nil)
    #expect(directory("") == nil)
    #expect(AppStorageFiles.standardDirectory(executable: "demo", environment: { _ in nil }) == nil)
  }

  @Test("Reopening the directory restores typed values and optional removal")
  func reopen() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("demo/settings").path
    let original = SettingsStore(directory: path)
    let name = AppStorage<String?>("../name", store: original)
    #expect(name.wrappedValue == nil)
    #expect(!FileManager.default.fileExists(atPath: path))
    let message = "🪶\n\u{0}title:one"
    name.wrappedValue = "old"
    name.wrappedValue = message
    AppStorage(wrappedValue: false, "flag", store: original).wrappedValue = true
    AppStorage(wrappedValue: 0.0, "Flag", store: original).wrappedValue = 0.25
    let reopened = SettingsStore(directory: path)
    let restored = AppStorage(wrappedValue: "default", "../name", store: reopened)
    #expect(restored.wrappedValue == message)
    #expect(AppStorage(wrappedValue: false, "flag", store: reopened).wrappedValue)
    #expect(AppStorage(wrappedValue: 0.0, "Flag", store: reopened).wrappedValue == 0.25)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("demo/name").path))
    let independent = SettingsStore(directory: root.appendingPathComponent("other").path)
    #expect(AppStorage<String?>("../name", store: independent).wrappedValue == nil)
    AppStorage<String?>("../name", store: reopened).wrappedValue = nil
    #expect(restored.wrappedValue == "default")
    let final = SettingsStore(directory: path)
    #expect(AppStorage<String?>("../name", store: final).wrappedValue == nil)
    #expect(AppStorage(wrappedValue: false, "flag", store: final).wrappedValue)
  }

  @Test("Invalid files fall back and a failed save reports an issue without losing the live edit")
  func failedSave() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = AppStorageFiles(directory: root.path)
    try #require(files.write("Swift.Int:bad", key: "count"))
    let count = AppStorage(wrappedValue: 5, "count", store: SettingsStore(directory: root.path))
    #expect(count.wrappedValue == 5)
    count.wrappedValue = 42
    let blocked = root.appendingPathComponent("key-count").path
    RuntimeIssueMailbox.$substitute.withValue(.init()) {
      let value = AppStorage(wrappedValue: false, "flag", store: SettingsStore(directory: blocked))
      value.wrappedValue = true
      #expect(value.wrappedValue)
      #expect(RuntimeIssueMailbox.drain().map(\.typedCode) == [.State.settingNotSaved])
    }
    #expect(
      AppStorage(wrappedValue: 0, "count", store: SettingsStore(directory: root.path)).wrappedValue
        == 42)
  }
}

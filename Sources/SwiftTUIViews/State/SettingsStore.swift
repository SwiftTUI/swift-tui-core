import Observation
import SwiftTUICore

/// A collection of small, keyed settings shared by the views that use it.
///
/// Use the same instance for readers that need to see one another's writes.
/// A file-backed store reads each key once, on demand, and replaces its file
/// synchronously on writes. Separate instances do not watch for file changes.
/// Values are plain text. Keep secrets in a dedicated credential store.
public final class SettingsStore: Equatable {
  private static let threadStandard = PerThreadInstance {
    SettingsStore(files: AppStorageFiles.standard)
  }

  /// The default store for this executable in the current isolation domain.
  /// Native hosts use a directory under Application Support, XDG
  /// configuration, or local application data. The browser client uses local
  /// storage scoped to the app's module URL. Hosts without a settings location
  /// or browser support use memory.
  public static var standard: SettingsStore {
    if let registry = LiveViewGraphRegistry.current {
      return registry.attachment(SettingsStore.self) {
        SettingsStore(files: AppStorageFiles.standard)
      }
    }
    return threadStandard.instance
  }

  /// The backing directory, or `nil` for browser storage or memory.
  public var directory: String? { files?.isBrowserStorage == true ? nil : files?.directory }

  private let files: AppStorageFiles?
  private var cells: [[UInt8]: SettingCell] = [:]

  /// Creates an independent in-memory store. Keep it for the lifetime of your
  /// test or preview and pass it to ``View/defaultAppStorage(_:)``.
  public init() {
    files = nil
  }

  /// Opens a settings directory. The first write creates it if necessary.
  /// Use a different directory for each independent set of preferences.
  public init(directory: String) {
    files = AppStorageFiles(directory: directory)
  }

  private init(files: AppStorageFiles?) {
    self.files = files
  }

  /// Two references are equal when they share the same live settings.
  public static func == (lhs: SettingsStore, rhs: SettingsStore) -> Bool {
    lhs === rhs
  }

  #if canImport(WASILibc)
    /// Each browser scene runs an independent module. The host signals
    /// remote edits without putting values in the input or diagnostics.
    package func refreshBrowserSettings() {
      guard !cells.isEmpty, files?.takeBrowserChanges() == true else { return }
      for cell in cells.values { cell.reload() }
    }
  #endif

  func cell(for key: String) -> SettingCell {
    // Match the file names' exact UTF-8 keys, including normalization form.
    let bytes = Array(key.utf8)
    if let cell = cells[bytes] { return cell }
    let cell = SettingCell(key: key, files: files)
    cells[bytes] = cell
    return cell
  }
}

@available(*, unavailable)
extension SettingsStore: Sendable {}

/// Give each key a separate observation registration. A write can wake
/// readers in several windows without invalidating unrelated settings.
@Observable
final class SettingCell {
  private let key: String
  private let files: AppStorageFiles?
  private(set) var value: String?
  @ObservationIgnored private var hasUnsavedChange = false

  init(key: String, files: AppStorageFiles?) {
    self.key = key
    self.files = files
    value = files?.read(key: key)
  }

  #if canImport(WASILibc)
    func reload() {
      guard !hasUnsavedChange, let files else { return }
      let fresh = files.read(key: key, preserving: value)
      if fresh != value { value = fresh }
    }
  #endif

  func set(_ newValue: String?) {
    guard newValue != value || hasUnsavedChange else { return }
    hasUnsavedChange = files?.write(newValue, key: key) == false
    if hasUnsavedChange {
      RuntimeIssueMailbox.record(
        RuntimeIssue(
          severity: .warning, code: .State.settingNotSaved, origin: .system,
          message: "Could not save an app setting. The change is available only in this store."))
    }
    if value != newValue { value = newValue }
  }
}

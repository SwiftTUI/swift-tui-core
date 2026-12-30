public import SwiftTUICore

private enum AppStorageStoreKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: ConfinedValue<SettingsStore>? = nil
}

extension EnvironmentValues {
  package var appStorageStore: SettingsStore? {
    get { self[AppStorageStoreKey.self]?.value() }
    set { self[AppStorageStoreKey.self] = newValue.map { ConfinedValue($0) } }
  }
}

extension View {
  /// Supplies the default store for `@AppStorage` in this view's subtree.
  ///
  /// The nearest override wins. A property with an explicit store keeps it.
  /// Scene storage is independent of this setting.
  public func defaultAppStorage(_ store: SettingsStore) -> some View {
    environment(\.appStorageStore, store)
  }
}

/// A small setting shared by all readers of the same key and store.
///
/// By default, a native app's settings survive launches of the same executable.
/// Supply a store here or with ``View/defaultAppStorage(_:)`` to isolate a test,
/// preview or app. A missing or incompatible value reads as the declared
/// default. Reading a default does not save it.
///
/// ```swift
/// @AppStorage("showLineNumbers") private var showLineNumbers = true
/// @AppStorage("recentFile") private var recentFile: String?
/// ```
@propertyWrapper
public struct AppStorage<Value: Sendable>: DynamicProperty {
  private let setting: StoredSetting<Value>
  private let store: SettingsStore?
  private var capturedStore: SettingsStore?

  /// Reads a value such as a Boolean, integer, double or string.
  public init(wrappedValue: Value, _ key: String, store: SettingsStore? = nil)
  where Value: LosslessStringConvertible {
    setting = StoredSetting(key: key, defaultValue: wrappedValue)
    self.store = store
  }

  /// Reads an optional setting. Assigning `nil` removes the key.
  public init<Wrapped: LosslessStringConvertible & Sendable>(
    wrappedValue: Value = nil, _ key: String, store: SettingsStore? = nil
  ) where Value == Wrapped? {
    setting = StoredSetting(key: key, defaultValue: wrappedValue)
    self.store = store
  }

  /// The current setting or its declared default.
  public var wrappedValue: Value {
    get { setting.read(from: currentStore) }
    nonmutating set { setting.write(newValue, to: currentStore) }
  }

  /// A binding to this key in the store selected at the declaration.
  public var projectedValue: Binding<Value> { setting.binding(in: currentStore) }

  private var currentStore: SettingsStore {
    store ?? capturedStore ?? EnvironmentValuesStorage.current?.appStorageStore ?? .standard
  }
}

extension AppStorage: CaptureBindableDynamicProperty {
  package mutating func bindCapture(_ context: DynamicPropertyCaptureContext) {
    // A callback may run inside a child with its own override.
    capturedStore = store ?? context.environment.appStorageStore ?? .standard
  }
}

/// A value shared by key within one running scene.
///
/// A view can disappear and return without losing the value. A new session,
/// even one with the same window identifier, starts with the declared default.
/// The value stays in memory and is independent of ``View/defaultAppStorage(_:)``.
/// A standalone renderer acts as one scene.
@propertyWrapper
public struct SceneStorage<Value: Sendable>: DynamicProperty {
  private let setting: StoredSetting<Value>
  private var capturedStore: SettingsStore?

  /// Creates a scene setting with a fallback for a missing or incompatible value.
  public init(wrappedValue: Value, _ key: String) where Value: LosslessStringConvertible {
    setting = StoredSetting(key: key, defaultValue: wrappedValue)
  }

  /// Reads an optional scene setting. Assigning `nil` removes the key.
  public init<Wrapped: LosslessStringConvertible & Sendable>(
    wrappedValue: Value = nil, _ key: String
  ) where Value == Wrapped? {
    setting = StoredSetting(key: key, defaultValue: wrappedValue)
  }

  /// The current value. Before mounting, reads give the default and writes have no effect.
  public var wrappedValue: Value {
    get { setting.read(from: currentStore) }
    nonmutating set { setting.write(newValue, to: currentStore) }
  }

  /// A binding that stays with the scene that supplied it.
  public var projectedValue: Binding<Value> { setting.binding(in: currentStore) }

  private var currentStore: SettingsStore? {
    capturedStore ?? EnvironmentValuesStorage.current?.sceneStorageStore
  }
}

extension SceneStorage: CaptureBindableDynamicProperty {
  package mutating func bindCapture(_ context: DynamicPropertyCaptureContext) {
    capturedStore = context.environment.sceneStorageStore
  }
}

/// The default belongs to the declaration, never to the shared cell. An
/// optional and a nonoptional reader of the same scalar share its type tag.
private struct StoredSetting<Value: Sendable> {
  let key: String
  let defaultValue: Value
  let decode: (String) -> Value?
  let encode: (Value) -> String?

  init(key: String, defaultValue: Value) where Value: LosslessStringConvertible {
    self.key = key
    self.defaultValue = defaultValue
    let prefix = String(reflecting: Value.self) + ":"
    decode = { Self.parse($0, prefix: prefix, as: Value.self) }
    encode = { prefix + $0.description }
  }

  init<Wrapped: LosslessStringConvertible>(key: String, defaultValue: Value)
  where Value == Wrapped? {
    self.key = key
    self.defaultValue = defaultValue
    let prefix = String(reflecting: Wrapped.self) + ":"
    decode = { Self.parse($0, prefix: prefix, as: Wrapped.self).map { .some($0) } }
    encode = { $0.map { prefix + $0.description } }
  }

  private static func parse<T: LosslessStringConvertible>(
    _ raw: String, prefix: String, as type: T.Type
  ) -> T? {
    guard raw.utf8.starts(with: prefix.utf8) else { return nil }
    return T(String(decoding: raw.utf8.dropFirst(prefix.utf8.count), as: UTF8.self))
  }

  func read(from store: SettingsStore?) -> Value {
    store?.cell(for: key).value.flatMap(decode) ?? defaultValue
  }

  func write(_ newValue: Value, to store: SettingsStore?) {
    store?.cell(for: key).set(encode(newValue))
  }

  func binding(in store: SettingsStore?) -> Binding<Value> {
    guard let cell = store?.cell(for: key) else { return .constant(defaultValue) }
    return Binding(
      get: { cell.value.flatMap(decode) ?? defaultValue },
      set: { cell.set(encode($0)) }
    ).withBindingSource(ObjectIdentifier(cell))
  }
}

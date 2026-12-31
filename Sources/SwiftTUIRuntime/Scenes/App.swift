public import SwiftTUICore
public import SwiftTUIPrimitives
public import SwiftTUIViews

/// Errors thrown while turning an ``App`` or ``Scene`` declaration into a
/// runtime configuration.
public enum AppLaunchError: Error, Equatable, Sendable, CustomStringConvertible {
  case noScenes
  /// More than one declared scene resolves to the same identifier.
  case duplicateSceneIdentifier(WindowIdentifier)

  public var description: String {
    switch self {
    case .noScenes:
      return "App.body did not produce any scenes."
    case .duplicateSceneIdentifier(let identifier):
      return
        "Multiple scenes use identifier \(identifier.rawValue). Supply distinct explicit WindowGroup IDs."
    }
  }
}

/// A scene declaration for terminal applications.
///
/// A scene is a value type — a struct or an enum — matching the authoring
/// invariant [View](https://swifttui.sh/docs/documentation/swifttuiviews/view) states.
public protocol Scene {
  associatedtype Body: Scene

  var body: Body { get }

  /// Value-type conformance guard; never implement it. The unconstrained
  /// extension below witnesses it for every struct and enum, and the
  /// `Self: AnyObject` overload is unavailable, so a class conformance fails
  /// to compile (plan 2026-08-29-001).
  @_documentation(visibility: internal)
  static var _sceneValueTypeWitness: Void { get }
}

extension Scene {
  @_documentation(visibility: internal)
  public static var _sceneValueTypeWitness: Void { () }
}

extension Scene where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message:
      "SwiftTUI scenes must be value types (a struct or an enum); a class cannot conform to Scene"
  )
  public static var _sceneValueTypeWitness: Void { () }
}

/// A typed identifier for a terminal window scene.
public typealias WindowIdentifier = SwiftTUIPrimitives.WindowIdentifier

extension Never: Scene {
  /// Primitive scenes use `Never` as their body type.
  public typealias Body = Never

  public var body: Never {
    fatalError("Never.body is unreachable.")
  }
}

/// Where the primary interactive terminal presents a window.
public struct TerminalPlacement: Hashable, Sendable {
  package let rows: Int?
  package let isInline: Bool

  private init(rows: Int?, isInline: Bool = false) {
    self.rows = rows
    self.isInline = isInline
  }

  /// Use the entire alternate screen. This is the default.
  public static let fullScreen = Self(rows: nil)

  /// Reserve up to `rows` at the physical bottom of the normal screen.
  ///
  /// The primary window on an interactive macOS or Linux terminal can request
  /// a positive row count. The host clamps it to the available space on each
  /// resize. A resize reserves fresh rows to protect shell output, so older
  /// frames may remain visible or in scrollback. Give the app exclusive use
  /// of the terminal while it runs.
  public static func bottom(rows: Int) -> Self { Self(rows: rows) }

  /// Reserve up to `rows` starting at the shell's insertion point.
  ///
  /// Use a positive count on the primary interactive macOS or Linux window.
  /// Start at the end of output with free rows below. The host uses a fresh
  /// line as is, advances past a partial line, and scrolls to make room.
  /// An uncertain position or physical reflow can require fresh rows at
  /// the bottom. Old frames can remain in the terminal's history. Keep
  /// other writers off the terminal and avoid displaying secrets.
  public static func inline(rows: Int) -> Self { Self(rows: rows, isInline: true) }
}

/// Declares a top-level terminal window scene.
public struct WindowGroup<Content: View>: Scene {
  /// `WindowGroup` is a primitive scene.
  public typealias Body = Never

  package let title: String?
  /// Public because it satisfies `Identifiable`, which the scene
  /// machinery requires of every window scene.
  public let id: WindowIdentifier

  private let contentBuilder: ScopedBuilder<Content>
  private var exitKeyBindings: ExitKeyBindings
  private var placement = TerminalPlacement.fullScreen
  package var keyCommandBuilders: [SceneKeyCommandBuilder] = []
  package var appStorageStore: SettingsStore?

  /// Creates a window scene with an explicit identifier.
  public init(
    id: WindowIdentifier = "window",
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.title = nil
    self.id = id
    self.exitKeyBindings = .default
    contentBuilder = ScopedBuilder {
      content()
    }
  }

  /// Creates a window scene with a display title and optional explicit
  /// identifier. Titles normalize spaces and slashes to identifier separators;
  /// provide distinct explicit IDs when titles normalize to the same identifier.
  /// Launching an app with duplicate scene IDs throws an `AppLaunchError`.
  public init<S: StringProtocol>(
    _ title: S,
    id: WindowIdentifier? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    let normalizedTitle = String(title)
    self.title = normalizedTitle
    self.id = id ?? WindowIdentifier(normalizedTitle)
    self.exitKeyBindings = .default
    contentBuilder = ScopedBuilder {
      content()
    }
  }

  /// Sets the placement for this launch. The last request wins.
  ///
  /// Apply this before scene-wide modifiers such as `keyCommands`. A bounded
  /// placement on a secondary window fails at terminal launch. Other hosts
  /// keep their own sizing policies.
  public func terminalPlacement(_ value: TerminalPlacement) -> Self {
    var copy = self
    copy.placement = value
    return copy
  }

  /// Returns a copy of this `WindowGroup` whose exit bindings are set
  /// to `bindings`. The call replaces any previously configured set in
  /// full (there is no accumulation), so chained calls behave as
  /// last-write-wins.
  /// Browser hosts consume unclaimed exit keys and report
  /// a runtime error instead of ending the session.
  ///
  /// Pass ``ExitKeyBindings/none`` (or `[]`) to disable framework-level
  /// exits entirely. The window will then only exit in response to OS
  /// signals, `stdin` EOF, or an explicit exit returned by a consumer
  /// `keyHandler`. Scene commands and non-edit focused `onKeyPress` handlers run
  /// before these bindings and can consume a key conditionally. Native
  /// text-edit focus retains exit-key precedence.
  public func exitOnKeys(_ keys: [KeyPress]) -> WindowGroup<Content> {
    var copy = self
    copy.exitKeyBindings = ExitKeyBindings(keys)
    return copy
  }

  /// Convenience for a single-binding exit configuration. Equivalent
  /// to `exitOnKeys([KeyPress(key, modifiers: modifiers)])` and shares
  /// its replacement semantics.
  public func exitOnKey(
    _ key: Key,
    modifiers: EventModifiers = []
  ) -> WindowGroup<Content> {
    exitOnKeys([KeyPress(key, modifiers: modifiers)])
  }

  public var body: Never {
    fatalError("WindowGroup is a primitive scene.")
  }

  package func windowSceneConfiguration() -> WindowSceneConfiguration<Content> {
    WindowSceneConfiguration(
      identifier: id,
      title: title,
      rootIdentity: rootIdentity,
      placement: placement,
      exitKeyBindings: exitKeyBindings,
      keyCommandBuilders: keyCommandBuilders,
      appStorageStore: appStorageStore,
      makeRootView: { contentBuilder }
    )
  }

  package func sceneDescriptor(
    isDefault: Bool
  ) -> SceneDescriptor {
    SceneDescriptor(
      id: id,
      title: title,
      isDefault: isDefault
    )
  }

  private var rootIdentity: Identity {
    Identity(components: ["App", id.rawValue])
  }
}

/// The window identifier is stable across successive scene declarations.
extension WindowGroup: Identifiable {
  public typealias ID = WindowIdentifier
}

/// A terminal application declaration composed of scenes.
///
/// An app is a value type — a struct or an enum — matching the authoring
/// invariant [View](https://swifttui.sh/docs/documentation/swifttuiviews/view) states.
public protocol App {
  associatedtype Body: Scene

  init()

  @SceneBuilder
  var body: Body { get }

  /// Value-type conformance guard; never implement it. The unconstrained
  /// extension below witnesses it for every struct and enum, and the
  /// `Self: AnyObject` overload is unavailable, so a class conformance fails
  /// to compile (plan 2026-08-29-001).
  @_documentation(visibility: internal)
  static var _appValueTypeWitness: Void { get }
}

extension App {
  @_documentation(visibility: internal)
  public static var _appValueTypeWitness: Void { () }
}

extension App where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message:
      "SwiftTUI apps must be value types (a struct or an enum); a class cannot conform to App"
  )
  public static var _appValueTypeWitness: Void { () }
}

extension App where Self: SendableMetatype {
  /// Runs this app's session on `executor` over `transport`.
  ///
  /// Requiring `SendableMetatype` ensures the app conformance is never
  /// isolated to a global actor (even in a module with `MainActor` default
  /// isolation), so the compiler rejects any `@MainActor` view anywhere in
  /// `body` (directly or nested in generic containers).
  package static func run(
    on executor: some SerialExecutor,
    transport: some TerminalTransport,
    configuration: SessionConfiguration = .default
  ) async throws(TerminalSessionError) -> SessionExit {
    let host = AppExecutorHost(executor: executor)
    let makeScene: @Sendable () -> any Scene = { Self().body }
    if let taskExecutor = executor as? any TaskExecutor {
      let result: Result<SessionExit, TerminalSessionError> =
        await withTaskExecutorPreference(taskExecutor) {
          do throws(TerminalSessionError) {
            return .success(
              try await host.run(
                configuration: configuration,
                on: transport,
                makeScene: makeScene
              )
            )
          } catch {
            // recovery-ok: `result.get()` below throws the error to the caller.
            return .failure(error)
          }
        }
      return try result.get()
    }
    return try await host.run(configuration: configuration, on: transport, makeScene: makeScene)
  }

  #if !canImport(WASILibc)
    /// Runs this app's session on `executor` over ``StandardIOTransport``.
    ///
    /// Use this from a custom `static func main() async` on an `App` type
    /// conforming to `SendableMetatype` to execute the entire scene tree off
    /// the main actor (for example on a ``DedicatedThreadExecutor``).
    @discardableResult
    public static func run(
      on executor: some SerialExecutor,
      configuration: SessionConfiguration = .default
    ) async throws(TerminalSessionError) -> SessionExit {
      try await run(on: executor, transport: StandardIOTransport(), configuration: configuration)
    }
  #endif
}

private actor AppExecutorHost {
  private let executor: any SerialExecutor

  init(executor: some SerialExecutor) {
    self.executor = executor
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  func run(
    configuration: SessionConfiguration,
    on transport: some TerminalTransport,
    makeScene: @Sendable () -> any Scene
  ) async throws(TerminalSessionError) -> SessionExit {
    let session = TerminalSession(appConfiguration: configuration, anyScene: makeScene)
    return try await session.run(on: transport)
  }
}

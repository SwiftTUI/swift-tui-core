public import SwiftTUICore

// Semantic environment actions and their environment keys.
//
// These public action values are the runtime-injected verbs a view can pull
// out of the environment: open a link, reset focus, write/read the clipboard,
// or temporarily hand terminal ownership to an external operation.
// Each ships as an inert `.placeholder` until a run loop installs the live
// implementation (see `RunLoop+EnvironmentActions.swift` in SwiftTUIRuntime).
//
// Split out of `Environment.swift` so that file stays focused on the
// environment storage and `ResolveContext`. Each action's private
// `EnvironmentKey` and its `EnvironmentValues` accessor travel with it.

/// A semantic action that asks the active interactive session to terminate.
///
/// The request follows the same ``View/onTerminationRequest(perform:)``
/// policy as an exit key or signal. It returns `false` when no live run loop
/// owns the environment value.
public struct RequestTerminationAction: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  private let handler: @Sendable () -> Bool

  public init(_ handler: @escaping @Sendable () -> Bool) {
    isCustom = true
    snapshotLabel = "RequestTerminationAction.custom"
    isPlaceholder = false
    self.handler = handler
  }

  @discardableResult
  public func callAsFunction() -> Bool { handler() }

  public var description: String { snapshotLabel }
  public var debugDescription: String { snapshotLabel }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    handler: @escaping @Sendable () -> Bool
  ) {
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.handler = handler
  }

  package static let placeholder = Self(
    snapshotLabel: "RequestTerminationAction.default",
    isPlaceholder: true,
    handler: { false }
  )
}

private enum RequestTerminationActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = RequestTerminationAction.placeholder
}

public struct OpenLinkAction: CustomStringConvertible, CustomDebugStringConvertible, Sendable {
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  package let usesHostDefault: Bool
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  /// The handler, in the session's table; `nil` for the placeholder. A link
  /// calls it synchronously from its action, on the session.
  private let handler: ConfinedValue<(LinkDestination) -> Bool>?

  public init(
    _ handler: @escaping (LinkDestination) -> Bool
  ) {
    let stateOwnerScope = currentImperativeStateOwnerScopeSnapshot()
    isCustom = true
    snapshotLabel = "OpenLinkAction.custom"
    isPlaceholder = false
    usesHostDefault = false
    self.stateOwnerScope = stateOwnerScope
    self.handler = ConfinedValue({ destination in
      withImperativeStateOwnerScope(stateOwnerScope) {
        handler(destination)
      }
    })
  }

  /// Opens `destination`. Call it on the actor that runs the session; off
  /// that actor the action reports `false`.
  @discardableResult
  public func callAsFunction(
    _ destination: LinkDestination,
    isolation: isolated (any Actor)? = #isolation
  ) -> Bool {
    handler?.withValue(on: isolation) { $0(destination) } ?? false
  }

  public var description: String {
    snapshotLabel
  }

  public var debugDescription: String {
    snapshotLabel
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    usesHostDefault: Bool = false,
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot? = nil,
    handler: @escaping (LinkDestination) -> Bool
  ) {
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.usesHostDefault = usesHostDefault
    self.stateOwnerScope = stateOwnerScope
    self.handler = ConfinedValue(handler)
  }

  private init(placeholderLabel: String) {
    isCustom = false
    snapshotLabel = placeholderLabel
    isPlaceholder = true
    usesHostDefault = true
    stateOwnerScope = nil
    handler = nil
  }

  package static let placeholder = Self(placeholderLabel: "OpenLinkAction.default")
}

private enum OpenLinkActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = OpenLinkAction.placeholder
}

/// The composed submit action for the innermost enclosing `onSubmit` scope.
///
/// Text inputs invoke this action for the submit command, including
/// Return in a default single-line field. Each level runs the inherited
/// chain first, then enters its own author's scope. The chain belongs to
/// this submission, even if an earlier handler replaces the field.
package struct SubmitAction: Sendable {
  /// A plain closure in the session's table: text input calls it from its
  /// key handler, on the session that resolved it.
  private let handler: ConfinedAction<Void>
  let handlerCount: Int

  package init(
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping () -> Void,
    inherited: SubmitAction?
  ) {
    handlerCount = (inherited?.handlerCount ?? 0) + 1
    handler = ConfinedAction(perform: {
      inherited?()
      withImperativeStateOwnerScope(stateOwnerScope) {
        action()
      }
    })
  }

  package func callAsFunction() {
    handler()
  }
}

// Submit actions are user closures: a changed capture must deny reuse, the
// same stance custom `OpenLinkAction` values record.
extension SubmitAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    false
  }
}

/// A semantic action that asks the runtime to reevaluate default focus in a
/// namespace-scoped focus region.
public struct ResetFocusAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  private let handler: @Sendable (Namespace.ID) -> Bool

  public init(
    _ handler: @escaping @Sendable (Namespace.ID) -> Bool
  ) {
    isCustom = true
    snapshotLabel = "ResetFocusAction.custom"
    isPlaceholder = false
    self.handler = handler
  }

  @discardableResult
  public func callAsFunction(
    in namespace: Namespace.ID
  ) -> Bool {
    handler(namespace)
  }

  @discardableResult
  public func callAsFunction(
    _ namespace: Namespace.ID
  ) -> Bool {
    handler(namespace)
  }

  public var description: String {
    snapshotLabel
  }

  public var debugDescription: String {
    snapshotLabel
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    handler: @escaping @Sendable (Namespace.ID) -> Bool
  ) {
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.handler = handler
  }

  package static let placeholder = Self(
    snapshotLabel: "ResetFocusAction.default",
    isPlaceholder: true,
    handler: { _ in false }
  )
}

private enum ResetFocusActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = ResetFocusAction.placeholder
}

/// A semantic action that asks the active host to place text on the clipboard.
public struct ClipboardWriteAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible
{
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  /// The handler, in the session's table; `nil` for the placeholder. Text
  /// input calls it synchronously from its key handlers, on the session.
  private let handler: ConfinedValue<(String) -> EditorClipboardOutcome>?

  package var editorOutcome: (String) -> EditorClipboardOutcome {
    { text in handler?.value()?(text) ?? .failed }
  }

  public init(
    _ handler: @escaping (String) -> Bool
  ) {
    isCustom = true
    snapshotLabel = "ClipboardWriteAction.custom"
    isPlaceholder = false
    self.handler = ConfinedValue({ handler($0) ? .confirmed : .failed })
  }

  /// Writes `text`. Call it on the actor that runs the session; off that
  /// actor the action reports `false`.
  @discardableResult
  public func callAsFunction(
    _ text: String,
    isolation: isolated (any Actor)? = #isolation
  ) -> Bool {
    switch handler?.withValue(on: isolation, { $0(text) }) {
    case .confirmed, .sent: true
    default: false
    }
  }

  public var description: String {
    snapshotLabel
  }

  public var debugDescription: String {
    snapshotLabel
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    handler: @escaping (String) -> Bool
  ) {
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.handler = ConfinedValue({ handler($0) ? .confirmed : .failed })
  }

  package init(
    editorWrite: @escaping (String) -> EditorClipboardOutcome
  ) {
    isCustom = false
    snapshotLabel = "ClipboardWriteAction.runtime"
    isPlaceholder = false
    self.handler = ConfinedValue(editorWrite)
  }

  private init(placeholderLabel: String) {
    isCustom = false
    snapshotLabel = placeholderLabel
    isPlaceholder = true
    handler = nil
  }

  package static let placeholder = Self(placeholderLabel: "ClipboardWriteAction.default")
}

private enum ClipboardWriteActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = ClipboardWriteAction.placeholder
}

package struct ClipboardReadAction: Sendable, CustomStringConvertible, CustomDebugStringConvertible
{
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  /// The handlers, in the session's table; `nil` for the placeholder.
  private let editorOutcomeHandler: ConfinedValue<() -> EditorClipboardOutcome>?
  private let primaryHandler: ConfinedValue<() -> String?>?

  package var editorOutcome: () -> EditorClipboardOutcome {
    { editorOutcomeHandler?.value()?() ?? .failed }
  }

  package var primary: () -> String? {
    { primaryHandler?.value()?() }
  }

  package func callAsFunction() -> String? {
    guard case .text(let text) = editorOutcome() else { return nil }
    return text
  }

  package var description: String {
    snapshotLabel
  }

  package var debugDescription: String {
    snapshotLabel
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    primary: @escaping () -> String? = { nil },
    handler: @escaping () -> String?
  ) {
    self.init(
      snapshotLabel: snapshotLabel, isPlaceholder: isPlaceholder, primary: primary,
      editorOutcome: { handler().map(EditorClipboardOutcome.text) ?? .failed })
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    primary: @escaping () -> String?,
    editorOutcome: @escaping () -> EditorClipboardOutcome
  ) {
    self.primaryHandler = ConfinedValue(primary)
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.editorOutcomeHandler = ConfinedValue(editorOutcome)
  }

  private init(placeholderLabel: String) {
    isCustom = false
    snapshotLabel = placeholderLabel
    isPlaceholder = true
    primaryHandler = nil
    editorOutcomeHandler = nil
  }

  package static let placeholder = Self(placeholderLabel: "ClipboardReadAction.default")
}

private enum ClipboardReadActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = ClipboardReadAction.placeholder
}

/// An error reported before or while handing the active terminal to an external operation.
public enum TerminalHandoffError: Error, Equatable, Sendable, CustomStringConvertible {
  /// No live terminal run loop is installed in the calling task.
  case unavailable
  /// The active terminal session is already running another handoff operation.
  case alreadyInProgress
  /// SwiftTUI did not reclaim terminal ownership after the operation completed.
  case failedToRestoreTerminal

  public var description: String {
    switch self {
    case .unavailable:
      "terminal handoff is unavailable outside an active terminal session"
    case .alreadyInProgress:
      "the active terminal session is already handed off"
    case .failedToRestoreTerminal:
      "SwiftTUI could not restore terminal ownership after the handoff"
    }
  }
}

/// Temporarily hands the active terminal to an asynchronous external operation.
///
/// The live terminal runtime suspends its input reader.
/// It restores cooked mode and the primary screen, and then waits for `operation`.
/// Then it starts its presentation mode again and schedules a full redraw.
/// Restoration also runs when `operation`
/// throws or cooperatively observes cancellation.
///
/// Read this value through ``EnvironmentValues/terminalHandoff`` when a view
/// performs the operation directly. Model-owned dependencies that cannot read
/// the environment during initialization can call
/// ``perform(_:)`` instead. The static entry point is task-local to the active
/// run loop, so concurrent terminal scenes cannot hand off each other's host.
public struct TerminalHandoffAction: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  private let isCustom: Bool
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  private let handler:
    ConfinedValue<(@escaping @Sendable () async throws -> Void) async throws -> Void>

  @TaskLocal package static var current: TerminalHandoffAction?

  /// Creates a custom terminal handoff action.
  ///
  /// A custom action owns the complete handoff contract. Prefer the
  /// runtime-injected environment value for terminal applications.
  public init(
    _ handler:
      @escaping (@escaping @Sendable () async throws -> Void) async throws -> Void
  ) {
    isCustom = true
    snapshotLabel = "TerminalHandoffAction.custom"
    isPlaceholder = false
    self.handler = ConfinedValue(handler)
  }

  /// Performs `operation` using this action's terminal session.
  public func callAsFunction(
    _ operation: @escaping @Sendable () async throws -> Void
  ) async throws {
    try await run(operation, on: handler.owner ?? #isolation)
  }

  /// The session owns the terminal, so the handoff runs on its actor, whichever
  /// executor asks for it.
  private func run(
    _ operation: @escaping @Sendable () async throws -> Void,
    on session: isolated (any Actor)?
  ) async throws {
    guard let handler = handler.withValue(on: session, { $0 }) else {
      throw TerminalHandoffError.unavailable
    }
    try await handler(operation)
  }

  /// Performs `operation` using the terminal session scoped to the current task.
  ///
  /// Child tasks inherit the active session. Detached tasks do not inherit it. They throw
  /// ``TerminalHandoffError/unavailable`` rather than consulting process-global
  /// state that can belong to another scene.
  public static func perform(
    _ operation: @escaping @Sendable () async throws -> Void
  ) async throws {
    guard let current else {
      throw TerminalHandoffError.unavailable
    }
    try await current(operation)
  }

  public var description: String {
    snapshotLabel
  }

  public var debugDescription: String {
    snapshotLabel
  }

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    handler:
      @escaping (@escaping @Sendable () async throws -> Void) async throws -> Void
  ) {
    isCustom = false
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.handler = ConfinedValue(handler)
  }

  package static let placeholder = Self(
    snapshotLabel: "TerminalHandoffAction.default",
    isPlaceholder: true,
    handler: { _ in throw TerminalHandoffError.unavailable }
  )
}

private enum TerminalHandoffActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = TerminalHandoffAction.placeholder
}

// Framework-supplied action carriers are rebuilt around stable runtime verbs
// every frame. Their package labels are an explicit semantic proof; public
// custom actions deliberately compare unequal so a changed closure capture can
// never hide behind the shared `*.custom` debug label.
extension OpenLinkAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else {
      return false
    }
    return snapshotLabel == other.snapshotLabel
      && isPlaceholder == other.isPlaceholder
  }
}

extension RequestTerminationAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else { return false }
    return snapshotLabel == other.snapshotLabel && isPlaceholder == other.isPlaceholder
  }
}

extension ResetFocusAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else {
      return false
    }
    return snapshotLabel == other.snapshotLabel
      && isPlaceholder == other.isPlaceholder
  }
}

extension ClipboardWriteAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else {
      return false
    }
    return snapshotLabel == other.snapshotLabel
      && isPlaceholder == other.isPlaceholder
  }
}

extension ClipboardReadAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else {
      return false
    }
    return snapshotLabel == other.snapshotLabel
      && isPlaceholder == other.isPlaceholder
  }
}

extension TerminalHandoffAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self,
      !isCustom, !other.isCustom
    else {
      return false
    }
    return snapshotLabel == other.snapshotLabel
      && isPlaceholder == other.isPlaceholder
  }
}

extension EnvironmentValues {
  /// Requests that the active interactive session terminate.
  public var requestTermination: RequestTerminationAction {
    get { self[RequestTerminationActionKey.self] }
    set { self[RequestTerminationActionKey.self] = newValue }
  }

  public var openLinkAction: OpenLinkAction {
    get { self[OpenLinkActionKey.self] }
    set { self[OpenLinkActionKey.self] = newValue }
  }

  public var resetFocus: ResetFocusAction {
    get { self[ResetFocusActionKey.self] }
    set { self[ResetFocusActionKey.self] = newValue }
  }

  public var clipboardWriteAction: ClipboardWriteAction {
    get { self[ClipboardWriteActionKey.self] }
    set { self[ClipboardWriteActionKey.self] = newValue }
  }

  package var clipboardReadAction: ClipboardReadAction {
    get { self[ClipboardReadActionKey.self] }
    set { self[ClipboardReadActionKey.self] = newValue }
  }

  /// The active runtime's asynchronous terminal-ownership handoff action.
  public var terminalHandoff: TerminalHandoffAction {
    get { self[TerminalHandoffActionKey.self] }
    set { self[TerminalHandoffActionKey.self] = newValue }
  }
}

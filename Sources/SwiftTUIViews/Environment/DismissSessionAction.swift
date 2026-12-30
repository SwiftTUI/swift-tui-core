import SwiftTUICore

/// An action that ends the current terminal session's run without destroying
/// it.
///
/// Read it from the environment and call it:
///
/// ```swift
/// @Environment(\.dismissSession) private var dismissSession
///
/// Button("Back") { dismissSession() }
/// ```
///
/// The session's `run(on:)` returns `.dismissed`, and the session keeps its
/// view graph and state so a later run reattaches them. Outside a running
/// session the action does nothing.
///
/// The handler only posts a request to the session, so the action is
/// nonisolated and can be called from any isolation.
public struct DismissSessionAction: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  package let snapshotLabel: String
  package let isPlaceholder: Bool
  private let handler: @Sendable () -> Void

  package init(
    snapshotLabel: String,
    isPlaceholder: Bool,
    handler: @escaping @Sendable () -> Void
  ) {
    self.snapshotLabel = snapshotLabel
    self.isPlaceholder = isPlaceholder
    self.handler = handler
  }

  /// Requests that the current session's run end with `.dismissed`.
  public func callAsFunction() { handler() }

  public var description: String { snapshotLabel }
  public var debugDescription: String { snapshotLabel }

  package static let placeholder = Self(
    snapshotLabel: "DismissSessionAction.default",
    isPlaceholder: true,
    handler: {}
  )
}

extension DismissSessionAction: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else { return false }
    return snapshotLabel == other.snapshotLabel && isPlaceholder == other.isPlaceholder
  }
}

private enum DismissSessionActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = DismissSessionAction.placeholder
}

extension EnvironmentValues {
  /// Ends the current terminal session's run and keeps its state. See
  /// ``DismissSessionAction``.
  public package(set) var dismissSession: DismissSessionAction {
    get { self[DismissSessionActionKey.self] }
    set { self[DismissSessionActionKey.self] = newValue }
  }
}

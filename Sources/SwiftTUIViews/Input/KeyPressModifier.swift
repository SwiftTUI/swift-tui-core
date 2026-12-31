public import SwiftTUICore

/// Matches focused key input for `View.onKeyPress`.
public struct KeyPressMatch: Equatable, Sendable {
  private enum Storage: Equatable, Sendable {
    case any
    case exact(KeyPress)
  }

  private let storage: Storage

  private init(storage: Storage) {
    self.storage = storage
  }

  /// Matches every key press delivered to the focused view.
  public static let any = Self(storage: .any)

  /// Matches an exact key plus modifier combination.
  public static func key(
    _ key: Key,
    modifiers: EventModifiers = []
  ) -> Self {
    Self(storage: .exact(KeyPress(key, modifiers: modifiers)))
  }

  /// Matches an exact key press.
  public static func keyPress(_ keyPress: KeyPress) -> Self {
    Self(storage: .exact(keyPress))
  }

  package var capturedKey: KeyPress? {
    guard case .exact(let press) = storage else { return nil }
    return press.shortcut
  }

  package func matches(_ keyPress: KeyPress) -> Bool {
    switch storage {
    case .any:
      true
    case .exact(let expected):
      expected.shortcut == keyPress.shortcut || expected.shortcut == keyPress.alternateShortcut
    }
  }
}

extension View {
  /// Registers a key handler while this view or its hosted content has focus.
  ///
  /// Return `.handled` to consume the key press. Return `.ignored` to leave it
  /// available to handlers closer to the focused target and then to default
  /// control behavior. Enclosing handlers run first; handlers stacked on the
  /// same identity run outermost modifier first.
  public func onKeyPress(
    _ match: KeyPressMatch = .any,
    perform action: @escaping (KeyPress) -> KeyPressResult
  ) -> ModifiedContent<Self, KeyPressModifier> {
    modifier(
      KeyPressModifier(
        match: match,
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        action: action
      )
    )
  }

  /// Registers a key handler whose outcome can carry main-actor work that runs
  /// right after the handler (framework controls that perform main-actor
  /// actions from a key press).
  package func onKeyPress(
    _ match: KeyPressMatch = .any,
    performWithFollowUp action: @escaping (KeyPress) -> KeyPressOutcome
  ) -> ModifiedContent<Self, KeyPressModifier> {
    modifier(
      KeyPressModifier(
        match: match,
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        outcome: action
      )
    )
  }

  /// Registers a key handler for an exact key plus modifier combination while
  /// this view or its hosted content has focus.
  public func onKeyPress(
    _ key: Key,
    modifiers: EventModifiers = [],
    perform action: @escaping (KeyPress) -> KeyPressResult
  ) -> ModifiedContent<Self, KeyPressModifier> {
    onKeyPress(.key(key, modifiers: modifiers), perform: action)
  }
}

/// A key handler's result plus work to run after it, in the handler's isolation.
package struct KeyPressOutcome {
  package var result: KeyPressResult
  package var followUp: (() -> Void)?

  package init(_ result: KeyPressResult, followUp: (() -> Void)? = nil) {
    self.result = result
    self.followUp = followUp
  }
}

public struct KeyPressModifier: IterativePrimitiveViewModifier {
  package let match: KeyPressMatch
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  package let outcome: (KeyPress) -> KeyPressOutcome

  package init(
    match: KeyPressMatch,
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping (KeyPress) -> KeyPressResult
  ) {
    self.init(match: match, stateOwnerScope: stateOwnerScope) { KeyPressOutcome(action($0)) }
  }

  package init(
    match: KeyPressMatch,
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    outcome: @escaping (KeyPress) -> KeyPressOutcome
  ) {
    self.match = match
    self.stateOwnerScope = stateOwnerScope
    self.outcome = outcome
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      let node = completed
      // A disabled ancestor must suppress key-press handling, matching how
      // `Button`/`Toggle` skip action registration when `isEnabled` is false.
      // Without this guard a `.disabled(true)` subtree still registers focused
      // key-press handlers, so the key would dispatch to a view the user cannot
      // interact with.
      guard context.environmentValues.isEnabled else {
        return [node]
      }
      let intake = HandlerDescriptorIntake(
        context: context,
        preferringSnapshot: stateOwnerScope
      )
      intake.registerKeyPressHandler(
        identity: node.identity, phase: .interception, capturedKey: match.capturedKey
      ) { keyPress in
        guard match.matches(keyPress) else {
          return false
        }
        let outcome = outcome(keyPress)
        outcome.followUp?()
        return outcome.result == .handled
      }
      return [node]

    }
  }
}

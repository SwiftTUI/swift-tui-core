import SwiftTUICore

private enum SubmitActionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: SubmitAction? = nil
}

extension SubmitActionKey: MemoEnvironmentComparison {
  // A new closure denies reuse even when it was rebuilt from the same inputs.
  // The alarm can prove that a scope added or removed handlers, but cannot
  // infer a capture change from two freshly composed actions.
  static func isKnownToDiffer(_ lhs: TypedReuseValue, _ rhs: TypedReuseValue) -> Bool {
    guard let left = lhs.value(as: SubmitAction?.self),
      let right = rhs.value(as: SubmitAction?.self)
    else { return true }
    return left?.handlerCount != right?.handlerCount
  }
}

extension EnvironmentValues {
  package var submitAction: SubmitAction? {
    get { self[SubmitActionKey.self] }
    set { self[SubmitActionKey.self] = newValue }
  }
}

extension View {
  /// Adds an action to perform when the user submits a value from a text
  /// input inside this view.
  ///
  /// By default, Return submits a focused `TextField` or `SecureField`
  /// and inserts a newline in a `TextEditor`. Bind a chord to
  /// `TextEditingCommand.submit` to submit from a multiline editor.
  /// Enclosing actions run from outermost to innermost. A blocking
  /// `submitScope(_:)` excludes actions above that boundary. With no
  /// eligible action, Return keeps its default routing.
  @MainActor
  public func onSubmit(
    _ action: @escaping @MainActor @Sendable () -> Void
  ) -> ModifiedContent<Self, SubmitActionModifier> {
    modifier(
      SubmitActionModifier(
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        action: action
      )
    )
  }

  /// Prevents text-input submissions inside this view from reaching
  /// `onSubmit` actions declared above it.
  @MainActor
  public func submitScope(
    _ isBlocking: Bool = true
  ) -> ModifiedContent<Self, SubmitScopeModifier> {
    modifier(SubmitScopeModifier(isBlocking: isBlocking))
  }
}

public struct SubmitActionModifier: IterativePrimitiveViewModifier,
  ContextEditingPrimitiveViewModifier, Sendable
{
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  package let action: @MainActor @Sendable () -> Void

  package init(
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping @MainActor @Sendable () -> Void
  ) {
    self.stateOwnerScope = stateOwnerScope
    self.action = action
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let prepared =
      content.preparedDynamicPropertyContext(in: context)
      ?? dynamicPropertyContentPreparation(content: content, in: context)
    return content.resolveElementsWork(in: prepared)
  }

  package func dynamicPropertyContentPreparation<Content: View>(
    content _: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveContext {
    let composed = SubmitAction(
      stateOwnerScope: stateOwnerScope,
      action: action,
      inherited: context.environmentValues.submitAction
    )
    return context.settingEnvironment(\.submitAction, to: composed)
  }
}

public struct SubmitScopeModifier: IterativePrimitiveViewModifier,
  ContextEditingPrimitiveViewModifier, Sendable, Equatable
{
  package let isBlocking: Bool

  package init(isBlocking: Bool) {
    self.isBlocking = isBlocking
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveElementsWork(
      in: content.preparedDynamicPropertyContext(in: context)
        ?? dynamicPropertyContentPreparation(content: content, in: context)
    )
  }

  package func dynamicPropertyContentPreparation<Content: View>(
    content _: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveContext {
    isBlocking ? context.settingEnvironment(\.submitAction, to: nil) : context
  }
}

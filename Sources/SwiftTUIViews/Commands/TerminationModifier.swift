public import SwiftTUICore

extension View {
  /// Registers a handler that runs before the interactive session terminates.
  ///
  /// Return `.cancel` to keep the session alive for cancellable requests such
  /// as configured exit keys and host termination signals. Input-stream EOF
  /// still ends the session after handlers run.
  public func onTerminationRequest(
    perform action: @escaping (TerminationRequest) -> TerminationDisposition
  ) -> ModifiedContent<Self, TerminationRequestModifier> {
    modifier(
      TerminationRequestModifier(
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        action: action
      )
    )
  }
}

public struct TerminationRequestModifier: IterativePrimitiveViewModifier {
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  package let action: (TerminationRequest) -> TerminationDisposition

  package init(
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping (TerminationRequest) -> TerminationDisposition
  ) {
    self.stateOwnerScope = stateOwnerScope
    self.action = action
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      let node = completed
      let intake = HandlerDescriptorIntake(
        context: context,
        preferringSnapshot: stateOwnerScope
      )
      intake.registerTerminationHandler(
        identity: node.identity,
        handler: { request in action(request) }
      )
      return [node]

    }
  }
}

import SwiftTUICore

/// Controls whether focus can enter a scope's content.
public enum FocusContainment: Sendable {
  /// Focus can move among the controls inside the scope.
  case open
  /// Neither the scope nor any of its content is a keyboard focus stop.
  case sealed
}

extension View {
  /// Groups this view's focus targets and controls whether focus can enter them.
  /// Changing containment keeps the same content and its state.
  public func focusScope(containment: FocusContainment) -> some View {
    FocusScopeContent(content: self, containment: containment)
  }
}

/// A scope needs its own node so sealing also suppresses a focusable leaf.
private struct FocusScopeContent<Content: View>: PrimitiveView, IterativeResolvableView {
  let content: Content
  let containment: FocusContainment

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    content.resolveWork(in: context.child(component: .named("content"))).map { child in
      var metadata = focusStructureMetadata(scopeBoundary: true)
      metadata.sealsFocusDescendants = containment == .sealed
      return [
        ResolvedNode(
          identity: context.identity, kind: .view(.focusScope), children: [child],
          environmentSnapshot: context.environment, transactionSnapshot: context.transaction,
          semanticMetadata: metadata)
      ]
    }
  }
}

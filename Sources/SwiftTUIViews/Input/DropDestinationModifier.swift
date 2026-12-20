public import SwiftTUICore

extension View {
  /// Handles file drops within this view's placed bounds.
  ///
  /// Returning `false` lets an enclosing destination handle the drop. When a
  /// terminal pastes paths without coordinates, the focused view and its
  /// ancestors get the first chance, followed by a single unambiguous chain
  /// of visible destinations. If all decline, normal text paste continues.
  @MainActor
  public func dropDestination(
    action: @escaping @MainActor @Sendable ([DroppedPath], DropContext) -> Bool
  ) -> ModifiedContent<Self, DropDestinationRegistrationModifier> {
    modifier(
      DropDestinationRegistrationModifier(
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        action: action
      )
    )
  }

  /// Handles file drops when the action needs only the paths.
  @MainActor
  public func dropDestination(
    action: @escaping @MainActor @Sendable ([DroppedPath]) -> Bool
  ) -> ModifiedContent<Self, DropDestinationRegistrationModifier> {
    dropDestination { paths, _ in
      action(paths)
    }
  }
}

public struct DropDestinationRegistrationModifier: IterativePrimitiveViewModifier, Sendable {
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  package let action: @MainActor @Sendable ([DroppedPath], DropContext) -> Bool

  package init(
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping @MainActor @Sendable ([DroppedPath], DropContext) -> Bool
  ) {
    self.stateOwnerScope = stateOwnerScope
    self.action = action
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    // Keep a transparent Group's children in their original stack slots.
    // They share the declaration's handler, including on a location-free drop.
    content.resolveElementsWork(in: context).map { elements in
      guard !elements.isEmpty else { return [] }
      var nodes = elements
      let base = nodes.count == 1 ? nodes[0].identity : context.identity
      let existing = nodes.map { node -> [Identity] in
        guard node.semanticMetadata.isDropDestination else { return [] }
        return node.layoutMetadata.dropDestinationOwners ?? [node.identity]
      }
      // Several modifiers may have collapsed onto a single resolved leaf.
      // Give each attachment a stable registration slot, without inserting a
      // wrapper node that would change layout, focus, or view identity.
      var owner = base
      var slot = 0
      while existing.contains(where: { $0.contains(owner) }) {
        owner = base.child(.indexed("__dropDestination", index: slot))
        slot += 1
      }
      for index in nodes.indices {
        nodes[index].semanticMetadata.isDropDestination = true
        if nodes[index].identity != owner || !existing[index].isEmpty {
          nodes[index].layoutMetadata.setDropDestinationOwners([owner] + existing[index])
        }
      }
      let intake = HandlerDescriptorIntake(
        context: context, preferringSnapshot: stateOwnerScope)
      intake.registerDropDestination(at: owner, handler: action)
      return nodes
    }
  }
}

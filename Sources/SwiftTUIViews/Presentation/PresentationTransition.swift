import SwiftTUICore

extension PromptPresentationSpec {
  /// Apply the presenter's choice after the style has selected its surface.
  func withTransition(_ transition: AnyTransition?) -> Self {
    guard let transition else { return self }
    var result = self
    result.prepareSurface = { context in
      let prepared = prepareSurface(context)
      return PreparedPortalSurface { hasMessage, hasActions in
        var surface = prepared.make(hasMessage, hasActions)
        surface.transition = transition
        return surface
      }
    }
    return result
  }
}

extension View {
  /// Mark the sized surface before placement expands its host to the viewport.
  func presentationPanelTransition(_ transition: AnyTransition?) -> some View {
    modifier(PresentationTransitionModifier(role: .panel, transition: transition))
  }

  /// The backdrop follows the panel's timing but never its translation or scale.
  func presentationBackdropTransition(_ transition: AnyTransition?) -> some View {
    modifier(PresentationTransitionModifier(role: .backdrop, transition: transition?.backdropFade))
  }
}

private struct PresentationTransitionModifier: IterativePrimitiveViewModifier {
  let role: PresentationTransitionRole
  let transition: AnyTransition?

  func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>, in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    guard let transition else { return content.resolveElementsWork(in: context) }
    return TransitionRegistrationModifier(transition: transition)
      .makeResolveWork(content: content, in: context)
      .map { nodes in
        nodes.map { node in
          var root = node
          root.presentationTransitionRole = role
          return root
        }
      }
  }
}

extension AnyTransition {
  fileprivate var backdropFade: AnyTransition {
    let insertion = insertionModifiers() != .identity || bodyBox != nil
    let removal = removalModifiers() != .identity || bodyBox != nil
    return AnyTransition(
      insertion: { insertion ? .init(opacity: 0) : .identity },
      removal: { removal ? .init(opacity: 0) : .identity },
      bodyBox: nil,
      insertionAnimation: insertionAnimation,
      removalAnimation: removalAnimation,
      motion: { false }
    )
  }
}

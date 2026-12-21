import SwiftTUICore

/// Which layers may receive input while a presentation is visible.
/// This choice is independent of the layout, surface fill and backdrop.
public enum PresentationInteraction: Hashable, Sendable {
  /// Confine focus and interaction to the presentation and any panels above it.
  case modal
  /// Keep the presenter's controls available outside the panel.
  case modeless
  /// Announce the content as status. All input passes through to the layers below.
  case passive
}

/// User gestures that close a presentation. A binding write and the environment
/// dismiss action remain available even when this set is empty.
public struct PresentationDismissalTriggers: OptionSet, Hashable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  /// Dismiss when focused handlers decline Escape.
  public static let escape = Self(rawValue: 1 << 0)
  /// Dismiss on a primary press outside the panel and consume the press.
  public static let outsidePress = Self(rawValue: 1 << 1)
}

package struct PresentationInputPolicy: Hashable, Sendable {
  package var interaction: PresentationInteraction
  package var dismissOn: PresentationDismissalTriggers

  package init(
    interaction: PresentationInteraction, dismissOn: PresentationDismissalTriggers?
  ) {
    self.interaction = interaction
    self.dismissOn = interaction == .passive ? [] : dismissOn ?? .escape
  }

  var modalPolicy: PortalModalPolicy {
    interaction == .modal ? .disablesBaseInteraction : .nonModal
  }

  package var accessibilityRole: AccessibilityRole {
    switch interaction {
    case .modal: .sheet
    case .modeless: .region
    case .passive: .status
    }
  }
}

extension View {
  /// Applied to the measured panel itself, before placement in its full-screen host.
  package func presentationInput(_ item: PromptPresentationItem) -> some View {
    modifier(PresentationInputModifier(item: item))
  }
}

private struct PresentationInputModifier: IterativePrimitiveViewModifier {
  let item: PromptPresentationItem

  func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>, in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    content.resolveWork(in: context).map { completed in
      var node = completed
      guard let policy = item.inputPolicy else { return [node] }
      node.layoutMetadata.setPresentationInput(
        .init(
          isPassive: policy.interaction == .passive,
          outsideDismissal: policy.dismissOn.contains(.outsidePress)
            ? item.id.token.kind.map { .presentation($0.coordinatorKind, item.id.ownerStableKey) }
            : nil))
      if policy.interaction == .passive {
        var structure = node.semanticMetadata.accessibilityStructure ?? .init()
        structure.children = .combine
        structure.isPassivePresentation = true
        node.semanticMetadata.accessibilityStructure = structure
        node.semanticMetadata.accessibilityLiveRegion = .polite
      } else {
        installPresentationAccessibility(
          on: &node, in: context, dismiss: policy.dismissOn.isEmpty ? nil : item.dismiss)
      }
      return [node]
    }
  }
}

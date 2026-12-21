public import SwiftTUICore

/// A contribution absorbed by the nearest palette declaration and projected
/// into public command data with primitive-owned activation routes.
package struct ActivePaletteCommand: Sendable {
  package let identity: Identity
  package let name: String
  package let description: String?
  package let isEnabled: Bool
  // Detect a fresh callback even when the command's visible fields are
  // unchanged. Kept on the immutable frame snapshot, never a live registry.
  final class Activation: Sendable {
    let callback: @MainActor @Sendable () -> Void

    init(_ callback: @escaping @MainActor @Sendable () -> Void) {
      self.callback = callback
    }
  }

  let activation: Activation
  package var action: @MainActor @Sendable () -> Void { activation.callback }

  package init(
    identity: Identity,
    name: String,
    description: String?,
    isEnabled: Bool,
    action: @escaping @MainActor @Sendable () -> Void
  ) {
    self.identity = identity
    self.name = name
    self.description = description
    self.isEnabled = isEnabled
    self.activation = Activation(action)
  }
}

/// The direct contributions survive a refold of an ancestor's preferences.
/// Callback identity has no bearing on layout or placement reuse.
struct PaletteContributions: Sendable, Equatable {
  var commands: [ActivePaletteCommand]

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.commands.elementsEqual(rhs.commands) {
      $0.identity == $1.identity && $0.name == $1.name && $0.description == $1.description
        && $0.isEnabled == $1.isEnabled
    }
  }
}

extension LayoutMetadata {
  var directPaletteCommands: [ActivePaletteCommand] {
    layoutValue(for: ObjectIdentifier(PaletteContributions.self), as: PaletteContributions.self)?
      .commands ?? []
  }

  mutating func appendPaletteCommand(_ command: ActivePaletteCommand) {
    var commands = directPaletteCommands
    commands.append(command)
    self = settingLayoutValue(
      PaletteContributions(commands: commands), for: ObjectIdentifier(PaletteContributions.self),
      debugName: "palette-commands", debugValue: commands.map(\.name).joined(separator: "|"))
  }
}

/// Appends commands in declaration order. The nearest palette sheet
/// absorbs them even while its presentation is closed.
package enum PaletteCommandsPreferenceKey: PreferenceKey {
  package static var defaultValue: [ActivePaletteCommand] { [] }

  package static func reduce(
    value: inout [ActivePaletteCommand],
    nextValue: () -> [ActivePaletteCommand]
  ) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  /// Contributes a searchable command to the nearest enclosing palette sheet.
  @MainActor
  public func paletteCommand(
    name: String,
    description: String? = nil,
    isEnabled: Bool = true,
    action: @escaping @MainActor @Sendable () -> Void
  ) -> ModifiedContent<Self, PaletteCommandRegistrationModifier> {
    modifier(
      PaletteCommandRegistrationModifier(
        name: name,
        description: description,
        isEnabled: isEnabled,
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot(),
        action: action
      )
    )
  }
}

public struct PaletteCommandRegistrationModifier: IterativePrimitiveViewModifier, Sendable {
  package let name: String
  package let description: String?
  package let isEnabled: Bool
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?
  package let action: @MainActor @Sendable () -> Void

  package init(
    name: String,
    description: String?,
    isEnabled: Bool,
    stateOwnerScope: ImperativeStateOwnerScopeSnapshot?,
    action: @escaping @MainActor @Sendable () -> Void
  ) {
    self.name = name
    self.description = description
    self.isEnabled = isEnabled
    self.stateOwnerScope = stateOwnerScope
    self.action = action
  }

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    // The modifier decorates the original node. Moving its base to a new
    // graph edge without mounting a matching wrapper disconnects controls
    // from their owning state and leaves explicit-ID subtrees unreachable.
    return content.resolveWork(in: context).map { completed in
      var node = completed
      let intake = HandlerDescriptorIntake(
        context: context,
        preferringSnapshot: stateOwnerScope
      )
      // Only modifiers on this node contribute to its local ordinal.
      // Descendant commands, labels and the reduced preference cannot shift it.
      let site = context.identity.child(
        .indexed("PaletteCommand", index: node.layoutMetadata.directPaletteCommands.count))
      let contribution = ActivePaletteCommand(
        identity: site,
        name: name,
        description: description,
        isEnabled: isEnabled && context.environmentValues.isEnabled,
        action: intake.wrappingSendable(action)
      )
      node.layoutMetadata.appendPaletteCommand(contribution)
      node.preferenceValues.merge(
        PaletteCommandsPreferenceKey.self,
        value: [contribution]
      )
      return [node]

    }
  }
}

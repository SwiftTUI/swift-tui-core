import SwiftTUICore

/// A declarative description of a single toolbar item contributed by a
/// descendant view via `.toolbarItem(_:)`.
///
/// Items are hoisted up the resolved tree via `ToolbarItemsPreferenceKey`
/// until the nearest ``ToolbarView`` absorbs them and renders a toolbar strip.
public struct ToolbarItemConfig: Sendable {
  public enum Position: Hashable, Sendable {
    case top
    case bottom
    case automatic
  }

  public var title: String
  public var icon: Image?
  public var position: Position
  public var isEnabled: Bool
  public var systemHint: String?
  /// The item's action, held in the session's confined-value table so the
  /// `Sendable` toolbar preference can carry it.
  package var actionHandle: ConfinedAction<Void>
  package var sourceIdentity: Identity?

  /// The item's action. It runs on the session that built the item.
  public var action: () -> Void {
    let handle = actionHandle
    return handle.plainAction() ?? { handle() }
  }

  public init(
    title: String,
    icon: Image? = nil,
    position: Position = .automatic,
    isEnabled: Bool = true,
    systemHint: String? = nil,
    action: @escaping () -> Void
  ) {
    let stateOwnerScope = currentImperativeStateOwnerScopeSnapshot()
    self.title = title
    self.icon = icon
    self.position = position
    self.isEnabled = isEnabled
    self.systemHint = Button<Text>.normalizeSystemHint(systemHint)
    sourceIdentity = nil
    if let stateOwnerScope {
      actionHandle = ConfinedAction(perform: {
        withImperativeStateOwnerScope(stateOwnerScope) {
          action()
        }
      })
    } else {
      actionHandle = ConfinedAction(perform: action)
    }
  }
}

extension ToolbarItemConfig: TypedReuseEqualityProviding {
  package func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else {
      return false
    }
    // The action registry refreshes handlers independently of resolved-tree
    // product equality. Compare the authored toolbar contract while excluding
    // only that refreshed closure, matching the registry's ownership seam.
    return title == other.title
      && toolbarImagesEqual(icon, other.icon)
      && toolbarPositionsEqual(position, other.position)
      && isEnabled == other.isEnabled
      && systemHint == other.systemHint
      && sourceIdentity == other.sourceIdentity
  }
}

private func toolbarImagesEqual(_ left: Image?, _ right: Image?) -> Bool {
  switch (left, right) {
  case (nil, nil):
    return true
  case (let left?, let right?):
    return left.source == right.source
      && left.isResizable == right.isResizable
      && left.scalingMode == right.scalingMode
  default:
    return false
  }
}

private func toolbarPositionsEqual(
  _ left: ToolbarItemConfig.Position,
  _ right: ToolbarItemConfig.Position
) -> Bool {
  switch (left, right) {
  case (.top, .top), (.bottom, .bottom), (.automatic, .automatic):
    return true
  default:
    return false
  }
}

/// Preference key that accumulates toolbar-item contributions from
/// descendants up to the nearest toolbar host, which consumes and clears it.
package enum ToolbarItemsPreferenceKey: PreferenceKey {
  package static var defaultValue: [ToolbarItemConfig] { [] }

  package static func reduce(
    value: inout [ToolbarItemConfig],
    nextValue: () -> [ToolbarItemConfig]
  ) {
    value.append(contentsOf: nextValue())
  }
}

private enum DirectToolbarItemContributionsKey {}
private enum PrependedToolbarItemContributionsKey {}
private let prependedToolbarItemContributionsMetadataKey = ObjectIdentifier(
  PrependedToolbarItemContributionsKey.self)

private let directToolbarItemContributionsMetadataKey = ObjectIdentifier(
  DirectToolbarItemContributionsKey.self
)

private struct DirectToolbarItemContributions: Sendable, Equatable {
  var items: [ToolbarItemConfig]

  static func == (lhs: Self, rhs: Self) -> Bool {
    // Action callbacks are refreshed by the toolbar's registration publication.
    // Layout equality compares the full typed item contract, never its title
    // summary: icons, enablement, hints and declaration owners all matter.
    lhs.items.count == rhs.items.count
      && zip(lhs.items, rhs.items).allSatisfy { $0.isEqualForReuse(to: $1) }
  }
}

extension LayoutMetadata {
  /// Toolbar preferences attached to this node rather than inherited from a
  /// child. `ResolvedNode.children` correctly rebuilds aggregate preferences
  /// from the replacement children, so late toolbar reconciliation reapplies
  /// these authored contributions afterward instead of silently dropping
  /// them on a retained-snapshot rebuild.
  package var directToolbarItemContributions: [ToolbarItemConfig] {
    layoutValue(
      for: directToolbarItemContributionsMetadataKey,
      as: DirectToolbarItemContributions.self
    )?.items ?? []
  }

  package var prependedToolbarItemContributions: [ToolbarItemConfig] {
    layoutValue(
      for: prependedToolbarItemContributionsMetadataKey,
      as: DirectToolbarItemContributions.self
    )?.items ?? []
  }

}
extension ResolvedNode {
  package var directToolbarItemContributions: [ToolbarItemConfig] {
    layoutMetadata.directToolbarItemContributions
  }

  package var prependedToolbarItemContributions: [ToolbarItemConfig] {
    layoutMetadata.prependedToolbarItemContributions
  }

  package mutating func setNavigationTitleContribution(_ item: ToolbarItemConfig?) {
    guard item != nil || !prependedToolbarItemContributions.isEmpty else { return }
    let items = item.map { [$0] } ?? []
    layoutMetadata = layoutMetadata.settingLayoutValue(
      DirectToolbarItemContributions(items: items),
      for: prependedToolbarItemContributionsMetadataKey,
      debugName: "toolbar-prepended-contributions",
      debugValue: items.map(\.title).joined(separator: "|"))
  }

  package mutating func appendDirectToolbarItemContribution(
    _ item: ToolbarItemConfig
  ) {
    var items = directToolbarItemContributions
    items.append(item)
    layoutMetadata = layoutMetadata.settingLayoutValue(
      DirectToolbarItemContributions(items: items),
      for: directToolbarItemContributionsMetadataKey,
      debugName: "toolbar-item-contributions",
      debugValue: items.map(\.title).joined(separator: "|")
    )
  }
}

extension View {
  /// Contributes a single toolbar item to the nearest enclosing ``ToolbarView``.
  ///
  /// Contributions accumulate in declaration order and are delivered
  /// as a single aggregated list to the absorbing scope.
  public func toolbarItem(_ config: ToolbarItemConfig) -> ModifiedContent<
    Self, ToolbarItemContributionModifier
  > {
    modifier(
      ToolbarItemContributionModifier(
        config: config,
        stateOwnerScope: currentImperativeStateOwnerScopeSnapshot()
      )
    )
  }
}

public struct ToolbarItemContributionModifier: IterativePrimitiveViewModifier, Sendable {
  package let config: ToolbarItemConfig
  package let stateOwnerScope: ImperativeStateOwnerScopeSnapshot?

  package func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      var node = completed
      let intake = HandlerDescriptorIntake(
        context: context,
        preferringSnapshot: stateOwnerScope
      )
      var wrappedConfig = config
      wrappedConfig.sourceIdentity = node.identity
      wrappedConfig.isEnabled = config.isEnabled && context.environmentValues.isEnabled
      // Nested wrap: the config's own construction-time capture (if any) stays
      // innermost and wins at dispatch; this attachment-scope wrap is the
      // fallback for configs constructed outside any state owner scope. The
      // attachment itself is authored in the enclosing body, so that captured
      // owner wins over the lower node where this contribution resolves.
      let inner = config.actionHandle.plainAction(preferring: context.confinedValueTable)
      let wrapped = intake.wrapping { () -> Void in inner?() }
      wrappedConfig.actionHandle = ConfinedAction(
        perform: wrapped,
        in: context.confinedValueTable ?? .current
      )
      node.appendDirectToolbarItemContribution(wrappedConfig)
      node.preferenceValues.merge(
        ToolbarItemsPreferenceKey.self,
        value: [wrappedConfig]
      )
      return [node]

    }
  }
}

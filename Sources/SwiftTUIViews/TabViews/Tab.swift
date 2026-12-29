import SwiftTUICore

/// Declares a single tab inside a `TabView`.
public struct Tab<SelectionValue: Hashable & Sendable, Content: View>: View {
  private var label: TabItemLabel
  private let selectionValue: SelectionValue
  private let content: Content

  public init<S: StringProtocol>(
    _ title: S,
    detail: String? = nil,
    badge: String? = nil,
    value: SelectionValue,
    @ViewBuilder content: () -> Content
  ) {
    label = TabItemLabel(
      String(title),
      detail: detail,
      badge: badge
    )
    selectionValue = value
    self.content = content()
  }

  /// Sets the badge on the tab label without wrapping its declaration.
  public func badge(_ title: String?) -> Self {
    var copy = self
    copy.label.badge = title
    return copy
  }

  /// A zero count hides the badge.
  public func badge(_ count: Int) -> Self {
    let title: String? = count == 0 ? nil : String(count)
    return badge(title)
  }

  public var body: some View {
    content
      .semanticMetadata(
        .init(tabItemLabel: label)
      )
      .tag(selectionValue)
  }
}

extension Tab: TabDeclarationView {
  package var tabDeclarationMetadata: PeekedTabChildMetadata {
    PeekedTabChildMetadata(
      label: label,
      tag: SelectionTag(value: selectionValue)
    )
  }
}

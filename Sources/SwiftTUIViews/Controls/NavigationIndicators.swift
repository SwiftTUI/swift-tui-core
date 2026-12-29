public import SwiftTUICore

/// Separators between navigation segments. Powerline requires a patched font.
public enum SegmentSeparator: Sendable {
  case chevron, inset, powerline

  public func text(for tier: GlyphTier) -> String {
    switch self {
    case .chevron: tier >= .standard ? "›" : ">"
    case .inset: tier == .ascii ? "||" : "▏▕"
    case .powerline: tier >= .standard ? "\u{E0B0}" : ">"
    }
  }
}

/// A one-row path. The most recent segment survives truncation first.
public struct Breadcrumb: View {
  private let segments: [String]
  private let separator: SegmentSeparator
  @Environment(\.glyphTier) private var tier

  public init(_ segments: [String], separator: SegmentSeparator = .chevron) {
    self.segments = segments
    self.separator = separator
  }

  public var body: some View {
    Text(segments.joined(separator: " " + separator.text(for: tier) + " "))
      .lineLimit(1).truncationMode(.head)
      .accessibilityLabel(segments.joined(separator: ", "))
  }
}

/// A compact, zero-based page indicator. Use the same selection binding as a
/// paged TabView. The spoken page number is one-based.
public struct PageIndicator: View {
  private let count: Int
  private let current: Binding<Int>
  @Environment(\.glyphTier) private var tier

  public init(count: Int, selection: Binding<Int>) {
    self.count = max(0, count)
    self.current = selection
  }

  public init(count: Int, current: Int) {
    self.init(count: count, selection: .constant(current))
  }

  static func dots(count: Int, current: Int, width: Int, tier: GlyphTier) -> String {
    guard width > 0, count > 0 else { return "" }
    let index = min(max(0, current), count - 1)
    let visible = min(width, count)
    let first = min(max(0, index - visible / 2), count - visible)
    let dot = tier >= .standard ? "○" : "."
    let selected = tier >= .standard ? "●" : "*"
    return String(repeating: dot, count: index - first) + selected
      + String(repeating: dot, count: visible - (index - first) - 1)
  }

  public var body: some View {
    if count > 0 {
      let index = min(max(0, current.wrappedValue), count - 1)
      GeometryReader { proxy in
        Text(Self.dots(count: count, current: index, width: proxy.size.width, tier: tier))
          .frame(maxWidth: .infinity, alignment: .center)
      }
      .frame(height: 1)
      .accessibilityElement()
      .accessibilityLabel("Page")
      .accessibilityValue("\(index + 1) of \(count)")
    }
  }
}

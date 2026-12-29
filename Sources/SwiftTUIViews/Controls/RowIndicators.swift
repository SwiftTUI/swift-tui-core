public import SwiftTUICore

/// The leading selection mark in a list. All variants occupy one cell.
public enum ListSelectionIndicator: CaseIterable, Sendable {
  case bar, chevron, smallChevron, triangle, ascii

  func glyph(for tier: GlyphTier) -> Character {
    guard tier != .ascii else { return ">" }
    switch self {
    case .bar: return BorderSet.accentBar.left
    case .chevron: return tier >= .standard ? "❯" : ">"
    case .smallChevron: return tier >= .standard ? "›" : ">"
    case .triangle: return tier >= .standard ? "▸" : ">"
    case .ascii: return ">"
    }
  }
}

extension View {
  /// Selects a marker while preserving the rest of the inherited glyph table.
  public func listSelectionIndicator(_ indicator: ListSelectionIndicator) -> some View {
    EnvironmentReader(\.glyphTier) { tier in
      self.transformEnvironment(\.chromeGlyphs) { $0.listMarker = indicator.glyph(for: tier) }
    }
  }
}

/// A short label filled with the theme's badge paint. At low colour depths
/// and on ASCII hosts the brackets keep its boundary visible without colour.
public struct Chip: View {
  private let title: String
  private let tone: TerminalTone
  @Environment(\.glyphTier) private var tier
  @Environment(\.colorLevel) private var colorLevel

  public init(_ title: String, tone: TerminalTone = .accent) {
    self.title = title
    self.tone = tone
  }

  public var body: some View {
    let paint = TerminalChromeStyle.terminalBadge(tone)
    let brackets = tier == .ascii || colorLevel <= .ansi16
    HStack(spacing: 0) {
      if brackets { Text("[") } else { Text("▐").foregroundStyle(paint) }
      Text(title).lineLimit(1).background(paint)
      if brackets { Text("]") } else { Text("▌").foregroundStyle(paint) }
    }
    .accessibilityElement()
    .accessibilityLabel(title)
  }
}

/// A count or short message for a row. Zero hides a numeric badge.
public struct Badge: View {
  private let title: String?
  public init(_ title: String?) { self.title = title }
  public init(_ count: Int) { title = count == 0 ? nil : String(count) }
  public var body: some View {
    if let title, !title.isEmpty { Chip(title) }
  }
}

extension View {
  /// Adds a trailing badge to a row. Use nil to omit the badge and spacer.
  @ViewBuilder
  public func badge(_ title: String?) -> some View {
    if let title, !title.isEmpty {
      HStack(spacing: 1) {
        self
        Spacer()
        Badge(title)
      }
    } else {
      self
    }
  }

  public func badge(_ count: Int) -> some View {
    let title: String? = count == 0 ? nil : String(count)
    return badge(title)
  }
}

/// A transcript entry, result or continuation with a fixed two-cell gutter.
public struct TranscriptRow: View {
  public enum Kind: Sendable { case entry, result, continuation }
  private let text: String
  private let kind: Kind
  private let streaming: Bool
  @Environment(\.glyphTier) private var tier

  public init(_ text: String, kind: Kind = .entry, streaming: Bool = false) {
    self.text = text
    self.kind = kind
    self.streaming = streaming
  }

  private var gutter: String {
    switch kind {
    case .entry: tier >= .standard ? "•" : "*"
    case .result: tier >= .standard ? "⎿" : tier == .basic ? "└" : "+"
    case .continuation: tier == .ascii ? "|" : "┊"
    }
  }

  public var body: some View {
    let cursor = tier == .ascii ? "_" : "▍"
    HStack(alignment: .top, spacing: 1) {
      Text(gutter).foregroundStyle(.muted).accessibilityHidden()
      Text(text + (streaming ? cursor : ""))
    }
    .accessibilityElement()
    .accessibilityLabel(text)
  }
}

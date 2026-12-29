/// Truncation strategy used when text exceeds its available width.
public enum TextTruncationMode: String, Equatable, Hashable, Sendable {
  case head
  case middle
  case tail
}

/// Wrapping strategy used during text layout.
public enum TextWrappingStrategy: String, Equatable, Hashable, Sendable {
  case wordBoundary
}

/// Text styling metadata before semantic styles are resolved.
public struct TextStyle: Equatable, Sendable {
  /// Text emphasis flags such as bold or italic.
  public struct TextEmphasis: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    public static let bold = Self(rawValue: 1 << 0)
    public static let italic = Self(rawValue: 1 << 1)
    public static let faint = Self(rawValue: 1 << 2)
    public static let blink = Self(rawValue: 1 << 3)
    public static let reverse = Self(rawValue: 1 << 4)
    /// A solid line above the text in its foreground color.
    public static let overline = Self(rawValue: 1 << 5)

    public var debugNames: [String] {
      var names: [String] = []
      if contains(.bold) {
        names.append("bold")
      }
      if contains(.italic) {
        names.append("italic")
      }
      if contains(.faint) {
        names.append("faint")
      }
      if contains(.blink) {
        names.append("blink")
      }
      if contains(.reverse) {
        names.append("reverse")
      }
      if contains(.overline) {
        names.append("overline")
      }
      return names
    }

  }

  public var baseStyle: BaseStyle

  /// Protected document text keeps its contrast against the painted surface
  /// even when the control no longer accepts input.
  package var maintainsDisabledContrast = false

  public init(
    foregroundStyle: AnyShapeStyle? = nil,
    backgroundStyle: AnyShapeStyle? = nil,
    emphasis: TextEmphasis = [],
    underlineStyle: TextLineStyle? = nil,
    strikethroughStyle: TextLineStyle? = nil,
    opacity: Double? = nil
  ) {
    baseStyle = .init(
      foregroundStyle: foregroundStyle,
      backgroundStyle: backgroundStyle,
      emphasis: emphasis,
      underlineStyle: underlineStyle,
      strikethroughStyle: strikethroughStyle,
      opacity: opacity
    )
  }

  public var foregroundStyle: AnyShapeStyle? {
    get { baseStyle.foregroundStyle }
    set { baseStyle.foregroundStyle = newValue }
  }

  public var backgroundStyle: AnyShapeStyle? {
    get { baseStyle.backgroundStyle }
    set { baseStyle.backgroundStyle = newValue }
  }

  public var emphasis: TextEmphasis {
    get { baseStyle.emphasis }
    set { baseStyle.emphasis = newValue }
  }

  public var underlineStyle: TextLineStyle? {
    get { baseStyle.underlineStyle }
    set { baseStyle.underlineStyle = newValue }
  }

  public var strikethroughStyle: TextLineStyle? {
    get { baseStyle.strikethroughStyle }
    set { baseStyle.strikethroughStyle = newValue }
  }

  public var opacity: Double {
    get { baseStyle.opacity }
    set { baseStyle.opacity = newValue }
  }

  public var explicitOpacity: Double? {
    get { baseStyle.explicitOpacity }
    set { baseStyle.explicitOpacity = newValue }
  }

  public var isDefault: Bool {
    baseStyle.isDefault && !maintainsDisabledContrast
  }
}

/// Only framework drawing and chrome carry these hints. The same character
/// in user text must survive even when the terminal lacks a canvas grid.
package enum TerminalGlyphFallback: Equatable, Sendable {
  case brailleShape
  case gradientFill
  case sextantCanvas
  case octantCanvas
  case scalar(Unicode.Scalar, UInt8)

  package init?(for glyph: Character, replacement: Character) {
    guard let source = glyph.unicodeScalars.first, !source.isASCII,
      glyph.unicodeScalars.count == 1, let byte = replacement.asciiValue
    else { return nil }
    self = .scalar(source, byte)
  }

  package func asciiReplacement(for glyph: Character) -> Character? {
    guard let scalar = glyph.unicodeScalars.first, glyph.unicodeScalars.count == 1 else {
      return nil
    }
    switch self {
    case .gradientFill: return " "
    case .sextantCanvas:
      return CanvasGridBuffer.sextantFallbacks[glyph] == nil ? nil : "#"
    case .octantCanvas:
      return CanvasGridBuffer.octantFallbacks[glyph] == nil ? nil : "#"
    case .brailleShape:
      return (0x2801...0x28FF).contains(scalar.value) ? "#" : nil
    case .scalar(let source, let byte):
      guard source == scalar, (0x20...0x7E).contains(byte) else { return nil }
      return Character(Unicode.Scalar(byte))
    }
  }
}

/// Shared style fields used by text and draw metadata.
public struct BaseStyle: Equatable, Sendable {
  package var terminalFallback: TerminalGlyphFallback?
  public var foregroundStyle: AnyShapeStyle?
  public var backgroundStyle: AnyShapeStyle?
  public var emphasis: TextStyle.TextEmphasis
  public var underlineStyle: TextLineStyle?
  public var strikethroughStyle: TextLineStyle?
  public var explicitOpacity: Double?

  public init(
    foregroundStyle: AnyShapeStyle? = nil,
    backgroundStyle: AnyShapeStyle? = nil,
    emphasis: TextStyle.TextEmphasis = [],
    underlineStyle: TextLineStyle? = nil,
    strikethroughStyle: TextLineStyle? = nil,
    opacity: Double? = nil
  ) {
    self.foregroundStyle = foregroundStyle
    self.backgroundStyle = backgroundStyle
    self.emphasis = emphasis
    self.underlineStyle = underlineStyle
    self.strikethroughStyle = strikethroughStyle
    explicitOpacity = opacity
  }

  public var opacity: Double {
    get { explicitOpacity ?? 1 }
    set { explicitOpacity = newValue }
  }

  public var isDefault: Bool {
    foregroundStyle == nil
      && terminalFallback == nil
      && backgroundStyle == nil
      && emphasis.isEmpty
      && underlineStyle == nil
      && strikethroughStyle == nil
      && explicitOpacity == nil
  }

  public func merging(_ other: Self) -> Self {
    var merged = self
    merged.terminalFallback = other.terminalFallback ?? terminalFallback
    merged.foregroundStyle = other.foregroundStyle ?? foregroundStyle
    merged.backgroundStyle = other.backgroundStyle ?? backgroundStyle
    merged.emphasis.formUnion(other.emphasis)
    merged.underlineStyle = other.underlineStyle ?? underlineStyle
    merged.strikethroughStyle = other.strikethroughStyle ?? strikethroughStyle
    // Opacity compounds multiplicatively, matching SwiftUI: `.opacity(0.4)`
    // followed by `.opacity(1)` stays 0.4 — an explicit reset is impossible.
    if let opacity = other.explicitOpacity {
      merged.explicitOpacity = (explicitOpacity ?? 1) * opacity
    }
    return merged
  }
}

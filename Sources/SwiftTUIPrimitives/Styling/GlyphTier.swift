/// The repertoire a host recommends for control glyphs, in increasing order.
///
/// Choose a glyph before measuring the control. For example, an ASCII choice
/// like `[x]` takes more space than a single checkbox symbol. A tier describes
/// control chrome, not a restriction on the language of authored text.
///
/// Terminals start at ``ascii`` or ``standard`` according to their capability
/// profile. Browser surfaces start at ``legacy`` and in-memory surfaces at
/// ``standard``. Set
/// `SWIFTTUI_GLYPHS` to `ascii`, `basic`, `standard` or `legacy` to override
/// detection. `SWIFTTUI_ASCII=1` and the command-line `--ascii` take precedence.
/// Support for a particular font or the width of a symbol is not guaranteed.
public enum GlyphTier: String, CaseIterable, Comparable, Sendable {
  /// Printable 7-bit ASCII.
  case ascii
  /// Adds Box Drawing and Block Elements (U+2500 through U+259F).
  case basic
  /// Adds braille, geometric shapes, arrows and common symbols.
  case standard
  /// Adds Symbols for Legacy Computing, including sextants, octants and
  /// complementary eighth blocks.
  case legacy

  private var rank: Int {
    switch self {
    case .ascii: 0
    case .basic: 1
    case .standard: 2
    case .legacy: 3
    }
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rank < rhs.rank
  }
}

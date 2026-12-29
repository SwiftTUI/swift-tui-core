/// An embedded font for banner text.
///
/// The 13 banner fonts support spaces and the ASCII letters A–Z and a–z. All except
/// `bloodyx` support the digits 0–9. Native ASCII punctuation coverage varies.
///
/// - `font3D`, `doom`, `future`, `pagga`, `slant`, `smBlock`, `small` and
///   `standard` draw all 32 punctuation characters.
/// - `ansiShadow` draws `!#$%&()*,-./:;<>?@[]^_`.
/// - `calvinSm` draws `!#$%&*,-.?@[]^_`.
/// - `cnerip` draws `!`, `"`, `.` and `|`.
/// - `bloodyx` draws only `!` and `.`.
/// - `font208` has no punctuation.
/// - `digits` is a numeric face for clocks. It draws digits, a space,
///   colon, period and minus sign on five rows. Each digit uses four columns.
///
/// If the chosen font lacks a character, the whole figure uses `standard`.
/// If that font also lacks a character, the whole figure displays as plain
/// text. Both fallbacks keep explicit line breaks.
public enum TextFigureFont: String, CaseIterable, Sendable {
  case font208 = "208"
  case font3D = "3d"
  case ansiShadow = "ansi-shadow"
  case bloodyx
  case calvinSm = "calvin-sm"
  case cnerip
  case doom
  case future
  case pagga
  case slant
  case smBlock = "sm-block"
  case small
  case standard
  /// Fixed-width digits, colon, minus sign, decimal point and space.
  case digits
}

public struct TextFigureColorMode: Equatable, Sendable {
  package enum Storage: Equatable, Sendable {
    case authored
    case fillUnstyled(AnyShapeStyle?)
    case monochrome
    case override(AnyShapeStyle?)
    case tinted(AnyShapeStyle?)
  }

  package var storage: Storage

  public static let authored = Self(storage: .authored)
  public static let fillUnstyled = Self(storage: .fillUnstyled(nil))
  public static let monochrome = Self(storage: .monochrome)
  public static let `override` = Self(storage: .override(nil))
  public static let tinted = Self(storage: .tinted(nil))

  public static func fillUnstyled<S: ShapeStyle>(_ style: S) -> Self {
    Self(storage: .fillUnstyled(AnyShapeStyle(style)))
  }

  public static func `override`<S: ShapeStyle>(_ style: S) -> Self {
    Self(storage: .override(AnyShapeStyle(style)))
  }

  public static func tinted<S: ShapeStyle>(_ style: S) -> Self {
    Self(storage: .tinted(AnyShapeStyle(style)))
  }
}

public struct TextFigurePayload: Equatable, Hashable, Sendable {
  public var content: String
  public var font: TextFigureFont
  public var colorMode: TextFigureColorMode

  public init(
    content: String,
    font: TextFigureFont,
    colorMode: TextFigureColorMode = .authored
  ) {
    self.content = content
    self.font = font
    self.colorMode = colorMode
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(content)
    hasher.combine(font)
  }
}

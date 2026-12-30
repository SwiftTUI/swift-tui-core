import SwiftTUICore

/// Graphics-oriented terminal capabilities detected by the host runtime.
public struct TerminalGraphicsCapabilities: Equatable, Sendable {
  public enum GraphicsProtocol: String, Equatable, Sendable {
    case kitty
    case sixel
  }

  public var supportedProtocols: [GraphicsProtocol]
  public var preferredProtocol: GraphicsProtocol?
  public var sixelColorRegisters: Int?
  public var sixelGeometry: PixelSize?
  public var cellPixelSize: PixelSize?

  public init(
    supportedProtocols: [GraphicsProtocol] = [],
    preferredProtocol: GraphicsProtocol? = nil,
    sixelColorRegisters: Int? = nil,
    sixelGeometry: PixelSize? = nil,
    cellPixelSize: PixelSize? = nil
  ) {
    self.supportedProtocols = supportedProtocols
    self.preferredProtocol = preferredProtocol
    self.sixelColorRegisters = sixelColorRegisters
    self.sixelGeometry = sixelGeometry
    self.cellPixelSize = cellPixelSize
  }

  public static let none = Self()

  public var supportsKitty: Bool {
    supportedProtocols.contains(.kitty)
  }

  public var supportsSixel: Bool {
    supportedProtocols.contains(.sixel)
  }
}

enum TerminalGraphicsQuery {
  case kittySupport(id: UInt32)
  case primaryDeviceAttributes
  case sixelColorRegisters
  case sixelGeometry
  case textAreaPixels
  case cellPixels

  var request: String {
    switch self {
    case .kittySupport(let id):
      return "\u{001B}_Gi=\(id),s=1,v=1,a=q,t=d,f=24;AAAA\u{001B}\\\u{001B}[c"
    case .primaryDeviceAttributes:
      return "\u{001B}[c"
    case .sixelColorRegisters:
      return "\u{001B}[?1;1;0S"
    case .sixelGeometry:
      return "\u{001B}[?2;1;0S"
    case .textAreaPixels:
      return "\u{001B}[14t"
    case .cellPixels:
      return "\u{001B}[16t"
    }
  }
}

enum TerminalInputCapabilityQuery {
  case decPrivateMode(mode: Int)
  case kittyKeyboardFlags
  case inlineCursor
  case session(includingKeyboardFlags: Bool, measureWidths: Bool, includingMouse: Bool = true)

  // All three CPRs use a distinct row (>1) so a dropped reply cannot shift
  // the others, and a late response cannot look like modified F3 (CSI 1;…R).
  static let widthQueries =
    "\u{1B}[2;1H\u{B7}\u{1B}[6n\u{1B}[2K"
    + "\u{1B}[3;1H\u{2764}\u{FE0F}\u{1B}[6n\u{1B}[2K"
    + "\u{1B}[4;1H\u{1F469}\u{200D}\u{1F4BB}\u{1B}[6n\u{1B}[2K\u{1B}[H"

  // XTGETTCAP encodes the terminfo capability name ("RGB") in hexadecimal.
  // Query pixel dimensions even in cell-only mode for layout and image sizing.
  private static let displayQueries =
    "\u{1B}[>q\u{1B}P+q524742\u{1B}\\"
    + [2026, 2027, 2031, 1004].map { Self.decPrivateMode(mode: $0).request }.joined()
    + TerminalGraphicsQuery.cellPixels.request + TerminalGraphicsQuery.textAreaPixels.request
  static let sessionQueries =
    displayQueries + [1003, 1006, 1016].map { Self.decPrivateMode(mode: $0).request }.joined()

  var request: String {
    switch self {
    case .decPrivateMode(let mode):
      return "\u{001B}[?\(mode)$p"
    case .session(let includingKeyboardFlags, let measureWidths, let includingMouse):
      // Keep one DA1 terminator and one timeout for the entire startup exchange.
      let terminator =
        includingKeyboardFlags
        ? Self.kittyKeyboardFlags.request : TerminalGraphicsQuery.primaryDeviceAttributes.request
      let queries = includingMouse ? Self.sessionQueries : Self.displayQueries
      return queries + (measureWidths ? Self.widthQueries : "") + terminator
    case .inlineCursor:
      // CUD never scrolls. A CPR from row one is indistinguishable from
      // modified F3. Move down first and reject a report at the clamp.
      return "\u{1B}[B\u{1B}[6n" + TerminalGraphicsQuery.primaryDeviceAttributes.request
    case .kittyKeyboardFlags:
      // The flags query piggybacks a primary-device-attributes query, the
      // same trick as the kitty graphics probe: every terminal answers
      // `\e[c`, so the DA report is the guaranteed terminator that keeps
      // the probe from stalling on terminals that ignore `\e[?u`.
      return "\u{001B}[?u\u{001B}[c"
    }
  }
}

/// XTWINOPS returns height before width. Reject missing fields, zeroes and
/// implausible dimensions before using them as divisors or image extents.
func parsePixelSize(parameters: [UInt8]) -> PixelSize? {
  let fields = parameters.split(separator: 0x3B, omittingEmptySubsequences: false)
  guard fields.count == 3, fields[0].count == 1, let code = fields[0].first,
    code == 0x36 || code == 0x34,
    let height = Int(String(decoding: fields[1], as: UTF8.self)),
    let width = Int(String(decoding: fields[2], as: UTF8.self))
  else { return nil }
  let limit = code == 0x36 ? 1_024 : 65_535
  guard (1...limit).contains(height), (1...limit).contains(width) else { return nil }
  return PixelSize(width: width, height: height)
}

/// Reject padded text areas, which do not establish an exact pixel divisor.
func cellSizeFromTextArea(_ area: PixelSize, grid: CellSize) -> PixelSize? {
  guard grid.width > 0, grid.height > 0,
    area.width.isMultiple(of: grid.width), area.height.isMultiple(of: grid.height)
  else { return nil }
  let width = area.width / grid.width
  let height = area.height / grid.height
  guard (1...1_024).contains(width), (1...1_024).contains(height) else { return nil }
  return .init(width: width, height: height)
}

/// XTGETTCAP replies encode both the name and the value in hexadecimal.
/// ncurses RGB can be a boolean, a bit count or three slash-separated counts.
func parseDirectColorReply(_ payload: ArraySlice<UInt8>) -> Bool? {
  if payload.elementsEqual("0+r524742".utf8) { return false }
  if payload.elementsEqual("1+r524742".utf8) { return true }
  let prefix = "1+r524742=".utf8
  guard payload.starts(with: prefix) else { return nil }
  var encoded = payload.dropFirst(prefix.count)
  var digits = [UInt8]()
  while !encoded.isEmpty {
    guard encoded.count >= 2,
      let byte = UInt8(String(decoding: encoded.prefix(2), as: UTF8.self), radix: 16),
      (0x30...0x39).contains(byte) || byte == 0x2F
    else { return nil }
    digits.append(byte)
    encoded = encoded.dropFirst(2)
  }
  let fields = digits.split(separator: 0x2F, omittingEmptySubsequences: false)
  guard fields.count == 1 || fields.count == 3 else { return nil }
  var supportsRGB = true
  for field in fields {
    guard let bits = UInt8(String(decoding: field, as: UTF8.self)) else { return nil }
    if bits < 8 { supportsRGB = false }
  }
  return supportsRGB
}

/// XTVERSION replies use either a space (Rex, Ghostty) or parentheses
/// (XTerm, kitty) between the emulator name and version.
struct TerminalVersionReply: Equatable, Sendable {
  let name: String
  let version: String

  init?(_ payload: ArraySlice<UInt8>) {
    guard payload.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
    let text = String(decoding: payload, as: UTF8.self)
    guard let separator = text.firstIndex(where: { $0 == " " || $0 == "(" }),
      separator != text.startIndex
    else { return nil }
    name = String(text[..<separator]).lowercased()
    var remainder = text[text.index(after: separator)...]
    if text[separator] == "(" {
      guard remainder.last == ")" else { return nil }
      remainder = remainder.dropLast()
    }
    guard !remainder.isEmpty else { return nil }
    version = String(remainder)
  }
}

enum DECPrivateModeState: Int, Equatable, Sendable {
  case notRecognized = 0
  case set = 1
  case reset = 2
  case permanentlySet = 3
  case permanentlyReset = 4

  var canEnable: Bool {
    switch self {
    case .set, .reset, .permanentlySet:
      return true
    case .notRecognized, .permanentlyReset:
      return false
    }
  }
}

/// Only complete, top-level replies reach this collector. The input parser owns
/// framing so a pasted trace or an OSC payload cannot advertise graphics.
struct TerminalGraphicsProbe: Sendable {
  let kittyID: UInt32?
  private(set) var kittySupport: Bool?
  private(set) var deviceAttributes: [Int]?
  private(set) var graphics: [Int: (status: Int, values: [Int])] = [:]
  private(set) var pixels: [Int: PixelSize] = [:]

  init(kittyID: UInt32? = nil) {
    self.kittyID = kittyID
  }

  mutating func apc(_ payload: ArraySlice<UInt8>) {
    guard let kittyID, kittySupport == nil else { return }
    let prefix = "Gi=\(kittyID);".utf8
    guard payload.starts(with: prefix) else { return }
    kittySupport = payload.dropFirst(prefix.count).elementsEqual("OK".utf8)
  }

  mutating func csi(parameters: [UInt8], final: UInt8) {
    if final == 0x74, let size = parsePixelSize(parameters: parameters) {
      let code = Int(parameters[0]) - 0x30
      if pixels[code] == nil { pixels[code] = size }
      return
    }
    guard parameters.first == 0x3F, final == 0x63 || final == 0x53 else { return }
    var fields: [Int] = []
    for token in parameters.dropFirst().split(separator: 0x3B, omittingEmptySubsequences: false) {
      guard let value = Int(String(decoding: token, as: UTF8.self)) else { return }
      fields.append(value)
    }
    if final == 0x63 {
      if deviceAttributes == nil { deviceAttributes = fields }
      return
    }
    guard fields.count >= 2 else { return }
    let item = fields[0]
    let status = fields[1]
    guard item == 1 || item == 2, graphics[item] == nil, (0...3).contains(status) else { return }
    // Failure replies may include a placeholder zero. Only a successful
    // reply with the exact number of positive values can supply a limit.
    let values = Array(fields.dropFirst(2))
    if status == 0, values.count != item || values.contains(0) { return }
    graphics[item] = (status, values)
  }

  static func parse(_ bytes: [UInt8], kittyID: UInt32? = nil) -> Self? {
    guard String(validating: bytes, as: UTF8.self) != nil else { return nil }
    var parser = TerminalInputParser()
    parser.graphicsProbe = Self(kittyID: kittyID)
    _ = parser.feed(bytes)
    return parser.graphicsProbe
  }
}

func parseKittySupportResponse(
  in bytes: [UInt8],
  id: UInt32
) -> Bool? {
  TerminalGraphicsProbe.parse(bytes, kittyID: id)?.kittySupport
}

func parsePrimaryDeviceAttributes(
  from bytes: [UInt8]
) -> [Int]? {
  TerminalGraphicsProbe.parse(bytes)?.deviceAttributes
}

func parseXTSMGraphicsResponse(
  from bytes: [UInt8],
  item: Int
) -> (status: Int, values: [Int])? {
  TerminalGraphicsProbe.parse(bytes)?.graphics[item]
}

func parseWindowSizeResponse(
  from bytes: [UInt8],
  expectedCode: Int
) -> PixelSize? {
  TerminalGraphicsProbe.parse(bytes)?.pixels[expectedCode]
}

/// Query replies are private CSI envelopes. Use the input framer to avoid
/// treating a pasted trace or an OSC payload as a positive capability.
func parseSessionReports(from bytes: [UInt8]) -> TerminalInputParser? {
  guard String(validating: bytes, as: UTF8.self) != nil else { return nil }
  var scanner = TerminalInputParser()
  scanner.collectsSessionReplies = true
  _ = scanner.feed(bytes)
  return scanner
}

func parseKittyKeyboardFlagsReport(from bytes: [UInt8]) -> Int? {
  parseSessionReports(from: bytes)?.keyboardFlagsReply
}

func parseDECPrivateModeReport(
  from bytes: [UInt8],
  mode: Int
) -> DECPrivateModeState? {
  parseSessionReports(from: bytes)?.modeReplies[mode]
}

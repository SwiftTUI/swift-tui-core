import SwiftTUICore

enum TerminalAppearanceQuery: Sendable {
  case foreground
  case background
  case palette(index: Int)

  var request: String { "\u{1B}]\(responsePrefix)?\u{7}" }

  private var responsePrefix: String {
    switch self {
    case .foreground: "10;"
    case .background: "11;"
    case .palette(let index): "4;\(index);"
    }
  }

  /// Match only the OSC payload selected by the input framer. An embedded
  /// Escape would let an unterminated reply borrow the next one's terminator.
  func response(in payload: ArraySlice<UInt8>) -> String? {
    let prefix = responsePrefix.utf8
    guard payload.starts(with: prefix), !payload.contains(0x1B) else { return nil }
    return String(validating: payload.dropFirst(prefix.count), as: UTF8.self)
  }

  func extractResponse(from bytes: [UInt8]) -> String? {
    var scanner = TerminalInputParser()
    scanner.appearanceQuery = self
    _ = scanner.feed(bytes)
    return scanner.appearanceReply
  }

  func parseColor(
    from response: String
  ) -> Color? {
    let trimmed = response.trimmedUnicodeWhitespace()
    if trimmed.hasPrefix("rgb:") {
      return parseRGBSpec(String(trimmed.dropFirst(4)))
    }

    return parseHexSpec(trimmed)
  }
}

/// Reports a capability query that could not be sent, or whose reply could not
/// be read. A terminal that only stays silent is not reported: silence means
/// that it does not support the capability.
func reportFailedTerminalQuery(_ error: any Error) {
  RuntimeIssueMailbox.record(
    RuntimeIssue(
      severity: .warning, code: .Terminal.queryFailed, origin: .system,
      message: "SwiftTUI could not query the terminal. It uses the settings that need no query.",
      detail: String(describing: error)))
}

extension TerminalAppearance {
  static func detect(
    environment: [String: String],
    capabilityProfile: TerminalCapabilityProfile,
    queryColor: ((TerminalAppearanceQuery) throws -> Color?)? = nil
  ) -> Self {
    let heuristic = heuristicAppearance(
      environment: environment,
      capabilityProfile: capabilityProfile
    )

    guard let queryColor else {
      return heuristic
    }

    do {
      let foreground = try queryColor(.foreground)
      let background = try queryColor(.background)
      var palette = heuristic.palette
      var receivedColor = foreground != nil || background != nil

      for index in [1, 2, 3, 4, 6, 8] {
        if let color = try queryColor(.palette(index: index)) {
          palette[index] = color
          receivedColor = true
        }
      }

      guard receivedColor else { return heuristic }
      let tint = palette[4] ?? palette[6] ?? heuristic.tintColor
      return .init(
        foregroundColor: foreground ?? heuristic.foregroundColor,
        backgroundColor: background ?? heuristic.backgroundColor,
        tintColor: tint,
        palette: palette,
        source: .activeQuery
      )
    } catch {
      // recovery-reported: terminal.queryFailed
      reportFailedTerminalQuery(error)
      return heuristic
    }
  }

  private static func heuristicAppearance(
    environment: [String: String],
    capabilityProfile _: TerminalCapabilityProfile
  ) -> Self {
    let palette = defaultPalette

    if let colorFGBG = environment["COLORFGBG"] {
      let values =
        colorFGBG
        .split(whereSeparator: { $0 == ";" || $0 == ":" })
        .compactMap { Int($0) }

      if values.count >= 2 {
        let foregroundIndex = values[values.count - 2]
        let backgroundIndex = values[values.count - 1]
        let foreground = palette[foregroundIndex] ?? fallback.foregroundColor
        let background = palette[backgroundIndex] ?? fallback.backgroundColor
        return .init(
          foregroundColor: foreground,
          backgroundColor: background,
          tintColor: palette[4] ?? fallback.tintColor,
          palette: palette,
          source: .environmentHeuristics
        )
      }
    }

    return .init(
      foregroundColor: fallback.foregroundColor,
      backgroundColor: fallback.backgroundColor,
      tintColor: palette[4] ?? fallback.tintColor,
      palette: palette,
      source: .fallback
    )
  }
}

private func parseRGBSpec(
  _ spec: String
) -> Color? {
  let components = spec.split(separator: "/", omittingEmptySubsequences: false)
  guard components.count == 3 else {
    return nil
  }

  let values = components.compactMap(parseHexComponentNormalized)
  guard values.count == 3 else {
    return nil
  }

  return .init(red: values[0], green: values[1], blue: values[2])
}

private func parseHexSpec(
  _ spec: String
) -> Color? {
  // recovery-ok: the caller reports a reply that has no colour.
  try? Color(hex: spec)
}

private func parseHexComponentNormalized(
  _ raw: Substring
) -> Double? {
  // XParseColor uses one to four unsigned hex digits per channel. Bound
  // the width before computing the scale, even for arbitrarily many zeroes.
  guard (1...4).contains(raw.utf8.count), raw.allSatisfy(\.isHexDigit),
    let value = Int(raw, radix: 16)
  else { return nil }
  let maxValue = (1 << (4 * raw.utf8.count)) - 1
  return Double(value) / Double(maxValue)
}

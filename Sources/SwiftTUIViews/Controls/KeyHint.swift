public import SwiftTUICore

/// A shortcut and its action. Use the same key and modifiers with onKeyPress.
public struct KeyHint: View {
  public let chord: KeyPress
  public let label: String
  public let priority: Int
  @Environment(\.chromeGlyphs) private var glyphs

  public init(_ chord: KeyPress, _ label: String, priority: Int = 0) {
    self.chord = chord
    self.label = label
    self.priority = priority
  }

  public func keycap(using glyphs: ChromeGlyphs) -> String {
    let keys = glyphs.keys
    var result = ""
    if chord.modifiers.contains(.ctrl) { result += keys.control }
    if chord.modifiers.contains(.alt) { result += keys.option }
    if chord.modifiers.contains(.shift) { result += keys.shift }
    if chord.modifiers.contains(.command) { result += keys.command }
    if chord.modifiers.contains(.hyper) { result += "Hyper+" }
    if chord.modifiers.contains(.meta) { result += "Meta+" }
    let key: String
    switch chord.key {
    case .character(let c): key = String(c).uppercased()
    case .return: key = keys.enter
    case .escape: key = keys.escape
    case .backspace: key = keys.backspace
    case .tab: key = keys.tab
    case .functionKey(let number): key = "F" + String(number)
    case .space: key = "Space"
    case .arrowLeft: key = "Left"
    case .arrowRight: key = "Right"
    case .arrowUp: key = "Up"
    case .arrowDown: key = "Down"
    case .home: key = "Home"
    case .end: key = "End"
    case .insert: key = "Ins"
    case .delete: key = "Del"
    case .pageUp: key = "PgUp"
    case .pageDown: key = "PgDn"
    }
    return result + key
  }

  public var body: some View {
    HStack(spacing: 1) {
      Text(keycap(using: glyphs)).background(.terminalKeycap())
      Text(label)
    }
    .lineLimit(1)
  }
}

/// A single-row footer. Higher priorities get space first. Equal priorities
/// keep the earliest hint, and the surviving hints retain their original order.
public struct KeyHintBar: View {
  private let hints: [KeyHint]
  @Environment(\.chromeGlyphs) private var glyphs

  public init(_ hints: [KeyHint]) { self.hints = hints }

  func visible(width: Int, glyphs: ChromeGlyphs) -> [Int] {
    func cells(_ value: String) -> Int { value.reduce(0) { $0 + cellWidth(of: $1) } }
    let separator = cells(glyphs.keys.separator) + 2
    var remaining = width
    var kept: [Int] = []
    for index in hints.indices.sorted(by: { hints[$0].priority > hints[$1].priority }) {
      let hint = hints[index]
      let needed =
        cells(hint.keycap(using: glyphs)) + 1 + cells(hint.label)
        + (kept.isEmpty ? 0 : separator)
      if needed <= remaining {
        remaining -= needed
        kept.append(index)
      }
    }
    return kept.sorted()
  }

  public var body: some View {
    GeometryReader { proxy in
      let indices = visible(width: proxy.size.width, glyphs: glyphs)
      HStack(spacing: 1) {
        ForEach(indices, id: \.self) { index in
          if index != indices.first { Text(glyphs.keys.separator).foregroundStyle(.muted) }
          hints[index]
        }
      }
    }
    .frame(height: 1)
  }
}

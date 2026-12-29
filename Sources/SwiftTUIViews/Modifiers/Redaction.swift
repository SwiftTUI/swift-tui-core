public import SwiftTUICore

/// Reasons for obscuring content while retaining its layout.
public struct RedactionReasons: OptionSet, Sendable, Hashable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  /// Text occupies its measured columns and images show a solid placeholder.
  public static let placeholder = Self(rawValue: 1)
}

// Text and Image stamp this ambient attribute without adding a read to the
// author's dependency set. A change must therefore deny snapshot reuse.
private enum RedactionKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: RedactionReasons = []
}

extension EnvironmentValues {
  var drawsRedactionPlaceholder: Bool {
    self[untracked: RedactionKey.self].contains(.placeholder)
  }

  /// The reasons inherited by descendant text, images and custom views.
  public var redactionReasons: RedactionReasons {
    get { self[RedactionKey.self] }
    set { self[RedactionKey.self] = newValue }
  }
}

extension View {
  /// Masks descendant text and images during loading. Accessibility announces
  /// placeholders. Interactive controls keep their actions and their authored
  /// names. This visual treatment is not a security boundary.
  ///
  /// ```swift
  /// VStack {
  ///   Text("Recent work").unredacted()
  ///   Text(summary)
  /// }
  /// .redacted(reason: loading ? .placeholder : [])
  /// ```
  ///
  /// With SwiftTUIEffects, chain `.shimmer()` on placeholder text for an
  /// optional moving highlight that respects the host's motion policy.
  public func redacted(reason: RedactionReasons) -> some View {
    transformEnvironment(\.redactionReasons) { $0.formUnion(reason) }
  }

  /// Removes inherited redaction from this subtree.
  public func unredacted() -> some View {
    environment(\.redactionReasons, [])
  }
}

func placeholderText(for content: String, tier: GlyphTier) -> String {
  let mark: Character = tier == .ascii ? "#" : "░"
  var result = ""
  for character in content {
    if character.isWhitespace {
      result.append(character)
    } else {
      result += String(repeating: mark, count: max(0, cellWidth(of: character)))
    }
  }
  return result
}

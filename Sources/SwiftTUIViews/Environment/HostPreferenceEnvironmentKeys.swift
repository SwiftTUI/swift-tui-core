public import SwiftTUICore

private enum AccessibilityPreferencesKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = AccessibilityPreferences()
}

private enum GlyphTierKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = GlyphTier.standard
}

private enum StableOutputKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = false
}

private enum CursorFollowsFocusKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// The host's recommended repertoire for control glyphs.
  ///
  /// Read this before layout so that a longer fallback fits the control.
  /// A style can also read the tier from its configuration's style environment.
  /// Set it for a preview or when rendering a view once with a known terminal
  /// profile. The terminal writer still enforces the actual output capability.
  ///
  /// ```swift
  /// @Environment(\.glyphTier) private var tier
  ///
  /// var body: some View {
  ///   Text(tier >= .standard ? "→" : "->")
  /// }
  /// ```
  public var glyphTier: GlyphTier {
    get { self[GlyphTierKey.self] }
    set { self[GlyphTierKey.self] = newValue }
  }

  /// The effective host preferences; a subtree can override individual choices.
  public var accessibilityPreferences: AccessibilityPreferences {
    get { self[AccessibilityPreferencesKey.self] }
    set { self[AccessibilityPreferencesKey.self] = newValue }
  }

  /// Whether content should avoid nonessential motion.
  public var accessibilityReduceMotion: Bool {
    accessibilityPreferences.reduceMotion ?? false
  }

  /// Whether content should distinguish meaning with labels, shapes or patterns.
  public var accessibilityDifferentiateWithoutColor: Bool {
    get { accessibilityPreferences.differentiateWithoutColor ?? false }
    set { accessibilityPreferences.differentiateWithoutColor = newValue }
  }

  /// Whether content should prefer opaque surfaces.
  public var accessibilityReduceTransparency: Bool {
    get { accessibilityPreferences.reduceTransparency ?? false }
    set { accessibilityPreferences.reduceTransparency = newValue }
  }

  /// The palette that the user asks for; unspecified hosts use the standard one.
  public var accessibilityPalette: AccessibilityPalette {
    get { accessibilityPreferences.accessibilityPalette ?? .standard }
    set { accessibilityPreferences.accessibilityPalette = newValue }
  }

  /// Framework rendering policy that produces deterministic captured output
  /// without changing the public accessibility preference observed by apps.
  package var stableOutput: Bool {
    get { self[StableOutputKey.self] }
    set { self[StableOutputKey.self] = newValue }
  }

  /// The motion available for rendering. Stable output takes precedence
  /// over Reduce Motion. Start repeating effects only at ``MotionLevel/full``.
  public var motionLevel: MotionLevel {
    MotionLevel(stableOutput: stableOutput, reduceMotion: accessibilityReduceMotion)
  }

  /// Whether to suppress ambient motion, transitions and animated scrolling.
  package var renderingReduceMotion: Bool { motionLevel != .full }

  package var cursorFollowsFocus: Bool {
    get { self[CursorFollowsFocusKey.self] }
    set { self[CursorFollowsFocusKey.self] = newValue }
  }
}

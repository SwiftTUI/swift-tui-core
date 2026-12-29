import SwiftTUICore

// Pure composition over public style values, shared by the built-in bodies of
// the bound-control, value-control, and menu families. No primitive identity
// or handler crosses this helper; the owning control keeps activation and
// semantics.
struct ControlStyleRow<Content: View>: View {
  let chrome: ControlChrome
  let showsFocus: Bool
  let isPressed: Bool
  let styleEnvironment: StyleEnvironmentSnapshot
  var isSelected = false
  /// Reserves the focus rail’s width while unfocused, so gaining
  /// focus never shifts the content. `false` draws no rail at all — the
  /// compact treatments — rather than a rail that appears on focus.
  var reservesRail = true
  @ViewBuilder var content: Content

  var body: some View {
    HStack(alignment: .center, spacing: 1) {
      if reservesRail {
        controlFocusRail(
          glyphs: styleEnvironment.chromeGlyphs, isVisible: showsFocus,
          style: chrome.foregroundStyle, reservesSpaceWhenHidden: true)
      }
      content
    }
    .background {
      if showsFocus || isPressed || isSelected { Rectangle().fill(chrome.backgroundStyle) }
    }
    .controlStateCue(
      styleEnvironment, showsFocus: showsFocus && !reservesRail, isPressed: isPressed
    )
    .opacity(chrome.opacity)
    .foregroundStyle(chrome.foregroundStyle)
  }
}

extension StyleEnvironmentSnapshot {
  var differentiatesWithoutColor: Bool {
    accessibilityPreferences.differentiateWithoutColor == true
  }
}

extension View {
  /// Add a cue without changing the identity or geometry of a captured label.
  /// Descendant text with an explicit decoration still owns that decoration.
  func controlStateCue(
    _ environment: StyleEnvironmentSnapshot,
    showsFocus: Bool = false, isPressed: Bool = false, isEnabled: Bool = true
  ) -> some View {
    modifier(
      ControlStateCue(
        environment, showsFocus: showsFocus, isPressed: isPressed, isEnabled: isEnabled))
  }
}

/// Keep the modifier's identity stable across state changes. An inactive cue
/// leaves inherited decorations and the reusable resolve context untouched.
enum ControlStateCue: IterativePrimitiveViewModifier,
  ContextEditingPrimitiveViewModifier, Equatable, Sendable
{
  case none, disabled, pressed, focused

  init(
    _ environment: StyleEnvironmentSnapshot,
    showsFocus: Bool, isPressed: Bool, isEnabled: Bool
  ) {
    if !environment.differentiatesWithoutColor {
      self = .none
    } else if !isEnabled || !environment.isEnabled {
      self = .disabled
    } else if isPressed {
      self = .pressed
    } else {
      self = showsFocus ? .focused : .none
    }
  }

  func makeResolveWork<Content: View>(
    content: ModifierResolveInputs<Content>, in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    content.resolveElementsWork(
      in: content.preparedDynamicPropertyContext(in: context)
        ?? dynamicPropertyContentPreparation(content: content, in: context)
    )
  }

  func dynamicPropertyContentPreparation<Content: View>(
    content _: ModifierResolveInputs<Content>, in context: ResolveContext
  ) -> ResolveContext {
    applying(to: context)
  }

  func applying(to context: ResolveContext) -> ResolveContext {
    switch self {
    case .none: context
    case .disabled: context.settingEnvironment(\.strikethroughStyle, to: .init())
    case .pressed: context.settingEnvironment(\.underlineStyle, to: .init(pattern: .double))
    case .focused: context.settingEnvironment(\.underlineStyle, to: .init())
    }
  }
}

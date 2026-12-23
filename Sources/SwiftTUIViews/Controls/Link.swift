@_spi(Testing) public import SwiftTUICore

/// Displays focusable hyperlink text.
public struct Link: PrimitiveView, ResolvableView {
  package var label: Text
  package var destination: LinkDestination

  public init(
    _ title: String,
    destination: LinkDestination
  ) {
    label = Text(title)
    self.destination = destination
  }

  public init(
    _ label: Text,
    destination: LinkDestination
  ) {
    self.label = label
    self.destination = destination
  }

  package func resolveElements(
    in context: ResolveContext
  ) -> [ResolvedNode] {
    [resolvedNode(in: context)]
  }
}

extension Link: Equatable, Sendable {}

extension Link {
  private func resolvedNode(
    in context: ResolveContext
  ) -> ResolvedNode {
    registerOpenLinkAction(
      destination: destination,
      identity: context.identity,
      in: context
    )

    var semantics = focusableControlMetadata(
      focusInteractions: .activate, accessibilityRole: .link)
    semantics.accessibilityControl = .init(
      actions: [.focus, .activate], value: .text(destination.rawValue),
      opensLink: context.environmentValues.openLinkAction.usesHostDefault)
    return ResolvedNode(
      identity: context.identity,
      kind: .view(.link),
      environmentSnapshot: context.environment,
      transactionSnapshot: context.transaction,
      layoutMetadata: ambientTextLayoutMetadata(in: context),
      drawMetadata: .init(),
      semanticMetadata: semantics,
      drawPayload: .richText(
        resolvedRichTextPayload(
          for: self,
          in: context
        )
      )
    )
  }
}

@MainActor
package func resolvedRichTextPayload(
  for text: Text,
  in context: ResolveContext
) -> RichTextPayload {
  var builder = ResolvedRichTextBuilder(
    context: context,
    rootIdentity: context.identity
  )
  // Rich-text rasterization reads per-run styles, never node metadata, so
  // the ambient decorations seed the run inheritance chain here — value-level
  // styling still overrides through the run merge, and a top-level explicit
  // clear suppresses the seed.
  let decorations = ambientTextDecorations(in: context)
  var inheritedStyle = TextStyle()
  if !text.underlineExplicitlyCleared {
    inheritedStyle.underlineStyle = decorations.underline
  }
  if !text.strikethroughExplicitlyCleared {
    inheritedStyle.strikethroughStyle = decorations.strikethrough
  }
  let payload = RichTextPayload(
    runs: builder.runs(
      for: text,
      inheritedStyle: inheritedStyle
    )
  )
  builder.registerInlineLinkActions()
  return payload
}

@MainActor
package func resolvedRichTextPayload(
  for link: Link,
  in context: ResolveContext
) -> RichTextPayload {
  var builder = ResolvedRichTextBuilder(
    context: context,
    rootIdentity: context.identity
  )
  // A standalone link is its own rich-text root, so it seeds the ambient
  // decorations the same way `Text` does; the resolved link style then merges
  // over them and the label's own clears still win.
  let decorations = ambientTextDecorations(in: context)
  var inheritedStyle = TextStyle()
  if !link.label.underlineExplicitlyCleared {
    inheritedStyle.underlineStyle = decorations.underline
  }
  if !link.label.strikethroughExplicitlyCleared {
    inheritedStyle.strikethroughStyle = decorations.strikethrough
  }
  let payload = RichTextPayload(
    runs: builder.runs(
      for: link,
      inheritedStyle: inheritedStyle,
      inlineIdentifier: nil,
      linkIdentity: context.identity
    )
  )
  builder.registerInlineLinkActions()
  return payload
}

package func inlineTextStyle(
  from metadata: DrawMetadata
) -> TextStyle {
  TextStyle(
    foregroundStyle: metadata.foregroundStyle,
    backgroundStyle: metadata.backgroundStyle,
    emphasis: metadata.emphasis,
    underlineStyle: metadata.underlineStyle,
    strikethroughStyle: metadata.strikethroughStyle,
    opacity: metadata.opacity
  )
}

@MainActor
private struct ResolvedRichTextBuilder {
  let context: ResolveContext
  let rootIdentity: Identity
  var nextInlineLinkIndex = 0
  var inlineLinkActions: [(identifier: String, destination: LinkDestination)] = []

  mutating func runs(
    for text: Text,
    inheritedStyle: TextStyle
  ) -> [RichTextRun] {
    var effectiveStyle = inheritedStyle.merging(
      inlineTextStyle(from: text.drawMetadata)
    )
    if text.underlineExplicitlyCleared { effectiveStyle.underlineStyle = nil }
    if text.strikethroughExplicitlyCleared { effectiveStyle.strikethroughStyle = nil }

    switch text.storage {
    case .plain(let content):
      guard !content.isEmpty else {
        return []
      }
      return [
        .init(
          text: content,
          style: effectiveStyle
        )
      ]
    case .rich(let content):
      return runs(
        for: content,
        inheritedStyle: effectiveStyle
      )
    }
  }

  mutating func runs(
    for content: Text.RichContent,
    inheritedStyle: TextStyle
  ) -> [RichTextRun] {
    var resolvedRuns: [RichTextRun] = []

    for fragment in content.fragments {
      switch fragment {
      case .literal(let literal):
        guard !literal.isEmpty else {
          continue
        }
        resolvedRuns.append(
          .init(
            text: literal,
            style: inheritedStyle
          )
        )
      case .text(let text):
        resolvedRuns.append(
          contentsOf: runs(
            for: text,
            inheritedStyle: inheritedStyle
          )
        )
      case .link(let link):
        let inlineIdentifier = "InlineLink[\(nextInlineLinkIndex)]"
        nextInlineLinkIndex += 1
        let linkIdentity = inlineLinkIdentity(
          parent: rootIdentity,
          identifier: inlineIdentifier
        )
        resolvedRuns.append(
          contentsOf: runs(
            for: link,
            inheritedStyle: inheritedStyle,
            inlineIdentifier: inlineIdentifier,
            linkIdentity: linkIdentity
          )
        )
      }
    }

    return resolvedRuns
  }

  mutating func runs(
    for link: Link,
    inheritedStyle: TextStyle,
    inlineIdentifier: String?,
    linkIdentity: Identity
  ) -> [RichTextRun] {
    let linkStyle = linkTextStyle(
      for: linkIdentity,
      isInline: inlineIdentifier != nil,
      inheritedStyle: inheritedStyle,
      in: context
    )

    let labeledRuns = runs(
      for: link.label,
      inheritedStyle: linkStyle
    )

    if let inlineIdentifier {
      inlineLinkActions.append(
        (identifier: inlineIdentifier, destination: link.destination)
      )
    }

    return labeledRuns.map { run in
      var run = run
      run.destination = link.destination
      run.linkIdentifier = inlineIdentifier
      run.opensLinkInHost = context.environmentValues.openLinkAction.usesHostDefault
      return run
    }
  }

  mutating func registerInlineLinkActions() {
    for action in inlineLinkActions {
      registerOpenLinkAction(
        destination: action.destination,
        identity: inlineLinkIdentity(
          parent: rootIdentity,
          identifier: action.identifier
        ),
        in: context
      )
    }
  }
}

@MainActor
private func linkTextStyle(
  for identity: Identity,
  isInline: Bool,
  inheritedStyle: TextStyle,
  in context: ResolveContext
) -> TextStyle {
  let styleEnvironment = context.environmentValues.styleEnvironmentSnapshot
  let isFocused = context.environmentValues.focusedIdentity(comparedAgainst: [identity]) == identity
  let showsFocusEffect = context.environmentValues.isFocusEffectEnabled
  let isPressed = context.environmentValues.pressedIdentity(comparedAgainst: [identity]) == identity
  let linkStyle = context.environmentValues.linkStyle
  let configuration = LinkStyleConfiguration(
    isInline: isInline, isEnabled: context.environmentValues.isEnabled,
    isFocused: isFocused, showsFocusEffect: showsFocusEffect, isPressed: isPressed,
    styleEnvironment: styleEnvironment)
  var resolvedStyle = linkStyle.resolveStyle(for: configuration)
  // The only field the run merge would pass through unchecked: an opacity
  // outside the unit range bakes an unbounded factor into the cell color.
  if let opacity = resolvedStyle.opacity, !opacity.isFinite || !(0...1).contains(opacity) {
    RuntimeIssueMailbox.record(
      StyleMisuse.partiallyInvalidResolutionIssue(
        family: "LinkStyle", styleLabel: linkStyle.description,
        problems: ["opacity must be finite and between zero and one"], identity: identity))
    resolvedStyle.opacity = AutomaticLinkStyle().resolveStyle(for: configuration).opacity
  }
  if !isInline {
    sampleLinkPaint(&resolvedStyle, in: context)
  }
  var style = inheritedStyle.merging(
    TextStyle(
      foregroundStyle: resolvedStyle.foregroundStyle,
      backgroundStyle: resolvedStyle.backgroundStyle,
      emphasis: resolvedStyle.emphasis, opacity: resolvedStyle.opacity)
  )
  switch resolvedStyle.underline {
  case .inherited: break
  case .hidden: style.underlineStyle = nil
  case .visible(let underline): style.underlineStyle = underline
  }
  return style
}

/// Sample the standalone link once, before the label applies its own
/// overrides. A changing label can split, combine or replace all the runs.
/// Its text and its decorations always come from the current resolve.
@MainActor
private func sampleLinkPaint(_ style: inout ResolvedLinkStyle, in context: ResolveContext) {
  guard AnimatableValueStorage.effectiveSink != nil else { return }
  func color(_ style: AnyShapeStyle?) -> Color? {
    guard case .color(let color) = style else { return nil }
    return color
  }
  // Different vector types keep a missing or inherited color discrete.
  // Treating absence as a zero vector would invent transparent black.
  let opacity = style.opacity ?? 1
  func paint(_ color: Color, _ data: Color.AnimatableData) -> AnyShapeStyle {
    var color = color
    if color.animatableData != data { color.animatableData = data }
    return .color(color)
  }
  let sampledOpacity: Double
  switch (color(style.foregroundStyle), color(style.backgroundStyle)) {
  case (let foreground?, let background?):
    let target = AnimatablePair(
      AnimatablePair(foreground.animatableData, background.animatableData), opacity)
    let sample = AnimatableSiteResolver.layoutSample(target, in: context)
    style.foregroundStyle = paint(foreground, sample.first.first)
    style.backgroundStyle = paint(background, sample.first.second)
    sampledOpacity = sample.second
  case (let foreground?, nil):
    let sample = AnimatableSiteResolver.layoutSample(
      AnimatablePair(foreground.animatableData, opacity), in: context)
    style.foregroundStyle = paint(foreground, sample.first)
    sampledOpacity = sample.second
  case (nil, let background?):
    let sample = AnimatableSiteResolver.layoutSample(
      AnimatablePair(opacity, background.animatableData), in: context)
    style.backgroundStyle = paint(background, sample.second)
    sampledOpacity = sample.first
  case (nil, nil):
    sampledOpacity = AnimatableSiteResolver.layoutSample(opacity, in: context)
  }
  if sampledOpacity != opacity { style.opacity = min(1, max(0, sampledOpacity)) }
}

@MainActor
private func registerOpenLinkAction(
  destination: LinkDestination,
  identity: Identity,
  in context: ResolveContext
) {
  guard context.environmentValues.isEnabled else {
    return
  }

  let openLinkAction = context.environmentValues.openLinkAction
  let intake = HandlerDescriptorIntake(context: context)
  // The action value's own construction-time capture stays innermost and
  // wins at dispatch; the follow-up targets the action's authoring view (or
  // none), matching the pre-intake registration exactly.
  intake.registerAction(
    identity: identity,
    followUpInvalidationIdentity: openLinkAction.stateOwnerScope?.viewIdentity,
    handler: {
      openLinkAction(destination)
    }
  )
}

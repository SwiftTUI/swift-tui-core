import SwiftTUICore

// The layout modifier implementation types.
//
// Each `*Modifier` here is the `PrimitiveViewModifier` value that one of the
// fluent `View` layout methods in `ViewLayoutModifiers.swift` constructs. Their
// `resolve` methods translate a stored configuration into a `ResolvedNode`
// carrying the matching `LayoutBehavior`, which the layout engine then honors.
//
// Split out of `ViewLayoutModifiers.swift` so that file stays a focused
// catalogue of the public `extension View` modifier API. The two private
// resolution helpers travel with the structs that call them, keeping their
// file-scoped `private` access intact.

public struct PaddingModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var insets: EdgeInsets

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.padding),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .padding(presentedInsets(in: context))
        )
      ]

    }
  }
  // Eager modifiers already have a resolved-tree animation slot. An indexed
  // row first exists during layout, so it must present its insets here.
  private func presentedInsets(in context: ResolveContext) -> EdgeInsets {
    guard IndexedRowContext.current != nil else { return insets }
    // Interpolate the total as well as the leading edge. With one new
    // cell on each side, independently quantizing the two edges would
    // skip the one-cell intermediate height entirely.
    let data = AnimatablePair(
      AnimatablePair(insets.vertical, insets.top),
      AnimatablePair(insets.horizontal, insets.leading))
    let sample = AnimatableSiteResolver.layoutSample(data, in: context)
    guard sample != data else { return insets }
    return EdgeInsets(
      top: sample.first.second, leading: sample.second.second,
      bottom: SaturatingConversion.subtracting(sample.first.first, sample.first.second),
      trailing: SaturatingConversion.subtracting(sample.second.first, sample.second.second))
  }
}

public struct SafeAreaPaddingModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var edges: Edge.Set
  package var additional: Int

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let safeAreaInsets = context.environmentValues.safeAreaInsets.masked(to: edges)
    let appliedInsets = safeAreaInsets.adding(
      max(0, additional),
      to: edges
    )
    let contentContext =
      context.child(component: .named("content"))
      .transformingEnvironment(\.safeAreaInsets) { safeAreaInsets in
        safeAreaInsets = safeAreaInsets.adding(appliedInsets)
      }
    return resolveModifierContent(content, in: contentContext).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.safeAreaPadding),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .padding(appliedInsets)
        )
      ]

    }
  }
}

public struct IgnoreSafeAreaModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var edges: Edge.Set

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    let reclaimedInsets = context.environmentValues.safeAreaInsets.masked(to: edges)
    let contentContext =
      context.child(component: .named("content"))
      .transformingEnvironment(\.safeAreaInsets) { safeAreaInsets in
        safeAreaInsets = safeAreaInsets.zeroing(edges)
      }
    return resolveModifierContent(content, in: contentContext).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.ignoreSafeArea),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .safeAreaIgnoring(reclaimedInsets, fillsProposal: false)
        )
      ]

    }
  }
}

public struct SafeAreaInsetModifier<Inset: View>: IterativePrimitiveViewModifier {
  package var inset: Inset
  package var edge: Edge
  package var alignment: Alignment
  package var spacing: Int
  package var insetAuthoringScope: CapturedSubviewScope

  package init(
    inset: Inset,
    edge: Edge,
    alignment: Alignment,
    spacing: Int,
    insetAuthoringScope: CapturedSubviewScope
  ) {
    self.inset = inset
    self.edge = edge
    self.alignment = alignment
    self.spacing = spacing
    self.insetAuthoringScope = insetAuthoringScope
  }

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("base"))
    ).flatMap { baseNode in
      return resolveStoredModifierView(
        inset,
        authoringScope: insetAuthoringScope,
        in: context.child(component: .named("inset"))
      ).map { insetNode in
        return [
          ResolvedNode(
            identity: context.identity,
            kind: .view(.safeAreaInset),
            children: [baseNode, insetNode],
            environmentSnapshot: context.environment,
            transactionSnapshot: context.transaction,
            layoutBehavior: .safeAreaInset(
              edge: edge,
              alignment: alignment,
              spacing: max(0, spacing),
              safeArea: context.environmentValues.safeAreaInsets
            )
          )
        ]

      }

    }
  }
}

/// A wrapper that installs a `LayoutBehavior.border` on its child.
/// The layout engine reserves frame space for the border glyphs.
/// The rasterizer paints the glyphs into the reserved cells.
public struct BorderModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var placement: BorderPlacement
  package var foreground: AnyShapeStyle
  package var sides: Edge.Set
  package var stroke: StrokeStyle
  package var effect: CellEffectPass? = nil

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    var drawMetadata = DrawMetadata()
    drawMetadata.layoutBorderStroke = stroke
    drawMetadata.layoutBorderEffect = effect
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      var child = contentNode
      var layoutSides = sides
      if sides.contains(.trailing), stroke.borderSet.rightDisplayWidth == 1,
        child.drawMetadata.scrollIndicatorAppearance?.sharesBorder == false,
        var layout: ScrollViewLayout = child.layoutMetadata.layoutValue(
          for: ObjectIdentifier(ScrollViewLayout.self))
      {
        // The scroll layout owns the track, including its pointer geometry.
        // The border paints the same column without reserving a second one.
        child.drawMetadata.scrollIndicatorAppearance?.sharesBorder = true
        if placement == .outset {
          // A short document still needs its final column. The stroke always
          // reserves one cell, even before overflow makes the thumb appear.
          layoutSides.remove(.trailing)
          layout.contentInsets.trailing += 1
          layout.indicatorAxes.remove(.vertical)
          child.layoutBehavior = AnyLayout(layout).resolvedBehavior
        }
      }
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.border),
          children: [child],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .border(
            stroke.borderSet,
            placement: placement,
            foreground: foreground,
            sides: layoutSides
          ),
          drawMetadata: drawMetadata
        )
      ]

    }
  }
}

public struct FrameModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var width: Int?
  package var height: Int?
  package var alignment: Alignment

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.frame),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .frame(
            width: width.flatMap { $0 >= 0 ? $0 : nil },
            height: presentedHeight(in: context),
            alignment: alignment)
        )
      ]

    }
  }
  private func presentedHeight(in context: ResolveContext) -> Int? {
    guard let height, height >= 0 else {
      // Returning to a fixed height after an intrinsic one must not pick
      // up the stale measurement of the last fixed frame at this site.
      if IndexedRowContext.current != nil {
        _ = AnimatableSiteResolver.layoutSample(EmptyAnimatableData(), in: context)
      }
      return nil
    }
    guard IndexedRowContext.current != nil else { return height }
    return max(0, AnimatableSiteResolver.layoutSample(height, in: context))
  }
}

public struct OffsetModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var x: Int
  package var y: Int

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.offset),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .offset(x: x, y: y)
        )
      ]

    }
  }
}

public struct PositionModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var x: Int
  package var y: Int

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.position),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .position(x: x, y: y)
        )
      ]

    }
  }
}

public struct MatchedGeometryModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var config: MatchedGeometryConfig

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveElementsWork(in: context).map { nodes in
      return nodes.map { node in
        var tagged = node
        tagged.matchedGeometry = config
        return tagged
      }

    }
  }
}

public struct FlexibleFrameModifier: IterativePrimitiveViewModifier, Sendable, Equatable {
  package var minWidth: ProposedDimension?
  package var idealWidth: ProposedDimension?
  package var maxWidth: ProposedDimension?
  package var minHeight: ProposedDimension?
  package var idealHeight: ProposedDimension?
  package var maxHeight: ProposedDimension?
  package var alignment: Alignment

  @inline(never)
  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("content"))
    ).map { contentNode in
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.flexibleFrame),
          children: [contentNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          layoutBehavior: .flexibleFrame(
            minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth,
            minHeight: minHeight, idealHeight: idealHeight, maxHeight: maxHeight,
            alignment: alignment
          )
        )
      ]

    }
  }
}

struct BorderLabelModifier<Label: View>: IterativePrimitiveViewModifier {
  var label: Label
  var alignment: Alignment
  var style: BorderLabelNotch
  var authoringScope: CapturedSubviewScope

  func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    resolveModifierContent(content, in: context.child(component: .named("base"))).flatMap { base in
      guard case .border(let set, _, _, let sides) = base.layoutBehavior,
        set != .none, sides.contains(alignment.vertical == .bottom ? .bottom : .top)
      else { return .value([base]) }
      return resolveStoredModifierView(
        label.lineLimit(1).truncationMode(.tail).clipped().authoredAccessibilityLabel(),
        authoringScope: authoringScope, in: context.child(component: .named("borderLabel"))
      ).map { resolvedLabel in
        var node = base
        var child = resolvedLabel
        child.layoutMetadata = child.layoutMetadata.settingLayoutValue(
          BorderLabelPlacement(alignment: alignment, style: style),
          for: ObjectIdentifier(BorderLabelPlacement.self), debugName: "borderLabel",
          debugValue: "\(alignment.debugName).\(style)")
        if node.children.count == 1 {
          node.semanticMetadata.accessibilityRole = .group
          node.semanticMetadata = node.semanticMetadata.namingControl(with: label)
        }
        node.children.append(child)
        return [node]
      }
    }
  }
}

public struct OverlayModifier<OverlayContent: View>: IterativePrimitiveViewModifier {
  package var overlay: OverlayContent
  package var alignment: Alignment
  package var overlayAuthoringScope: CapturedSubviewScope

  package init(
    overlay: OverlayContent,
    alignment: Alignment,
    overlayAuthoringScope: CapturedSubviewScope
  ) {
    self.overlay = overlay
    self.alignment = alignment
    self.overlayAuthoringScope = overlayAuthoringScope
  }

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveModifierContent(
      content,
      in: context.child(component: .named("base"))
    ).flatMap { baseNode in
      return resolveStoredModifierView(
        overlay,
        authoringScope: overlayAuthoringScope,
        in: context.child(component: .named("overlay"))
      ).map { overlayNode in
        return [
          ResolvedNode(
            identity: context.identity,
            kind: .view(.overlay),
            children: [baseNode, overlayNode],
            environmentSnapshot: context.environment,
            transactionSnapshot: context.transaction,
            layoutBehavior: .decoration(primaryIndex: 0, alignment: alignment)
          )
        ]

      }

    }
  }
}

@inline(never)
@MainActor
private func resolveModifierContent<Base: View>(
  _ content: ModifierResolveInputs<Base>,
  in context: ResolveContext
) -> ResolveWork<ResolvedNode> {
  content.resolveWork(in: context)
}

@inline(never)
@MainActor
private func resolveStoredModifierView<Content: View>(
  _ content: Content,
  authoringScope: CapturedSubviewScope,
  in context: ResolveContext
) -> ResolveWork<ResolvedNode> {
  withStateOwnerScope(authoringScope.stateOwnerScope) {
    resolveNodeWork(content, in: context)
  }
}

public struct BackgroundModifier<BackgroundContent: View>: IterativePrimitiveViewModifier {
  package var background: BackgroundContent
  package var alignment: Alignment
  package var backgroundAuthoringScope: CapturedSubviewScope

  package init(
    background: BackgroundContent,
    alignment: Alignment,
    backgroundAuthoringScope: CapturedSubviewScope
  ) {
    self.background = background
    self.alignment = alignment
    self.backgroundAuthoringScope = backgroundAuthoringScope
  }

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return resolveStoredModifierView(
      background,
      authoringScope: backgroundAuthoringScope,
      in: context.child(component: .named("background"))
    ).flatMap { backgroundNode in
      return resolveModifierContent(
        content,
        in: context.child(component: .named("base"))
      ).map { baseNode in
        return [
          ResolvedNode(
            identity: context.identity,
            kind: .view(.background),
            children: [backgroundNode, baseNode],
            environmentSnapshot: context.environment,
            transactionSnapshot: context.transaction,
            layoutBehavior: .decoration(primaryIndex: 1, alignment: alignment)
          )
        ]

      }

    }
  }
}

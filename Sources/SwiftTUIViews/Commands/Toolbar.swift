public import SwiftTUICore

// The toolbar style vocabulary — `ToolbarStyle`, `ToolbarPlacement`, and the
// built-in `Default*ToolbarStyle` conformances — lives in `ToolbarStyle.swift`.

/// Arranges the nearest descendants' toolbar items around their content.
///
/// The host is independent of keyboard focus. Apply `toolbarStyle(_:)` to
/// this view or an ancestor to choose the strip layout and the edge for
/// automatic items. An explicit item position takes precedence.
///
/// ```swift
/// ToolbarView {
///   Editor().toolbarItem(.init(title: "Save", action: save))
/// }
/// .toolbarStyle(.defaultBottom)
/// ```
public struct ToolbarView<Content: View>: PrimitiveView, IterativeResolvableView {
  private let content: Content

  /// Creates a toolbar host. Multiple content views form a vertical stack.
  public init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let style = context.environmentValues.toolbarStyle
    // The child keeps its own payload, layout, graph identity and state even
    // as either strip appears and disappears. Only the host changes shape.
    return content.resolveWork(in: context.child(component: .named("content"))).flatMap { child in
      let base = ResolvedNode(
        identity: context.identity, kind: .view(.toolbarView), children: [child],
        environmentSnapshot: context.environment, transactionSnapshot: context.transaction
      ).withToolbarLatePreferenceHost(style: style, context: context)
      // A provisional surface can own a different strip from the final
      // one. Do not alternate their signatures and re-arm invalidation.
      if child.navigationRelayoutAllowance > 0 { return .value([base]) }
      let items = child.preferenceValues[ToolbarItemsPreferenceKey.self]
      return base.reconciledToolbarHostWork(items: items, style: style, context: context)
        .map { [$0] }
    }
  }
}

private enum ToolbarLatePreferenceHostKey {}

private let toolbarLatePreferenceHostMetadataKey = ObjectIdentifier(
  ToolbarLatePreferenceHostKey.self
)

private struct ToolbarLatePreferenceHostDescriptor: Sendable, Equatable {
  let owner: StateOwnerHandle?
  let identity: Identity
  let structuralPath: StructuralPath
  let environment: EnvironmentSnapshot
  let transaction: TransactionSnapshot
  let style: AnyToolbarStyle
  /// Rebuilds the host from the collected items. It captures the host's
  /// resolve context, so it stays in the session's table.
  let reconcile: ConfinedValue<(ResolvedNode, [ToolbarItemConfig]) -> ResolvedNode>

  static func == (lhs: Self, rhs: Self) -> Bool {
    // The callback is rebuilt from these captures, then rebased to current
    // frame inputs when invoked. Opaque custom styles still deny reuse.
    lhs.owner == rhs.owner && lhs.identity == rhs.identity
      && lhs.structuralPath == rhs.structuralPath && lhs.environment == rhs.environment
      && lhs.transaction == rhs.transaction && lhs.style.isEqualForReuse(to: rhs.style)
  }
}

package struct LatePreferenceReconciliationOutput {
  package var resolved: ResolvedNode
  package var changed: Bool
  package var requiresRelayout: Bool

  package init(
    resolved: ResolvedNode,
    changed: Bool,
    requiresRelayout: Bool
  ) {
    self.resolved = resolved
    self.changed = changed
    self.requiresRelayout = requiresRelayout
  }
}

/// Reconciles every late-preference consumer in `root`.
///
/// Reconciling resolves views: it mints and updates graph nodes, records
/// handler registrations on them and stores the strip cache. `onFrameGraph`
/// runs that work, and is called only when `root` hosts a consumer, so a
/// caller whose live graph is not the frame's own (the asynchronous frame
/// tail, suspended back to the committed baseline) can make the frame's
/// graph live for exactly the reconcile. It returns `nil` to skip the
/// reconcile, which leaves `root` as resolved.
package func reconcileLatePreferenceConsumers(
  in root: ResolvedNode,
  placed: PlacedNode,
  onFrameGraph: (() -> LatePreferenceReconciliationOutput) -> LatePreferenceReconciliationOutput? =
    { $0() }
) -> LatePreferenceReconciliationOutput {
  let unreconciled = LatePreferenceReconciliationOutput(
    resolved: root, changed: false, requiresRelayout: false)
  var hasHost = false
  var authored: [Identity: LayoutMetadata] = [:]
  root.walkPreorder { node, _ in
    let metadata = node.layoutMetadata
    guard !metadata.layoutValues.isEmpty else { return .descend }
    if metadata.toolbarHost != nil || metadata.paletteHost != nil
      || node.needsPaletteAbsorption || node.navigationHost != nil
    {
      hasHost = true
    }
    if !metadata.directToolbarItemContributions.isEmpty
      || !metadata.prependedToolbarItemContributions.isEmpty
      || !metadata.directPaletteCommands.isEmpty
    {
      authored[node.identity] = metadata
    }
    return .descend
  }
  guard hasHost else { return unreconciled }
  let inputs = RealizedContributions(placed: placed, authored: authored)
  return onFrameGraph { inputs.reconcile(root) } ?? unreconciled
}

extension LayoutMetadata {
  fileprivate var toolbarHost: ToolbarLatePreferenceHostDescriptor? {
    layoutValue(
      for: toolbarLatePreferenceHostMetadataKey, as: ToolbarLatePreferenceHostDescriptor.self)
  }

  fileprivate var paletteHost: LatePaletteHost? {
    layoutValue(for: ObjectIdentifier(LatePaletteHost.self), as: LatePaletteHost.self)
  }

  fileprivate var paletteBoundary: Identity? {
    layoutValue(for: ObjectIdentifier(PaletteSheetBoundary.self), as: Identity.self)
  }
}

/// Placement determines which alternatives and indexed rows actually exist.
/// Prefer the current authored metadata for their actions: a layout cache can
/// reuse placement across a change to a callback. Indexed rows live only in
/// the placed tree. Do not enumerate their source or force offscreen rows.
private struct RealizedContributions {
  var tools: [Identity: [ToolbarItemConfig]] = [:]
  var commands: [Identity: [ActivePaletteCommand]] = [:]
  var unhosted: [ToolbarItemConfig] = []
  var navigationLabels: [Identity: String] = [:]

  init(placed: PlacedNode, authored: [Identity: LayoutMetadata]) {
    enum Visit {
      case enter(PlacedNode, toolbar: Identity?, palette: Identity?)
      case leave(LayoutMetadata, toolbar: Identity?, palette: Identity?)
    }
    // Contributions on a host itself are on its *outside*. Only the host's
    // children are absorbed. Navigation titles precede descendant items,
    // while chained modifiers append in declaration order on the way out.
    var stack = [Visit.enter(placed, toolbar: nil, palette: nil)]
    while let next = stack.popLast() {
      switch next {
      case .enter(let node, let toolbar, let palette):
        guard !node.isTransient else { continue }
        if node.kind == .view(.navigationStack) {
          navigationLabels[node.identity] = node.semanticMetadata.accessibilityLabel
        }
        let metadata = authored[node.identity] ?? node.layoutMetadata
        append(metadata.prependedToolbarItemContributions, to: toolbar)
        if !metadata.directToolbarItemContributions.isEmpty
          || !metadata.directPaletteCommands.isEmpty
        {
          stack.append(.leave(metadata, toolbar: toolbar, palette: palette))
        }
        let childToolbar = node.layoutMetadata.toolbarHost?.identity ?? toolbar
        let childPalette = node.layoutMetadata.paletteBoundary ?? palette
        for child in node.children.reversed() {
          stack.append(.enter(child, toolbar: childToolbar, palette: childPalette))
        }
      case .leave(let metadata, let toolbar, let palette):
        append(metadata.directToolbarItemContributions, to: toolbar)
        if let palette, !metadata.directPaletteCommands.isEmpty {
          commands[palette, default: []].append(contentsOf: metadata.directPaletteCommands)
        }
      }
    }
  }

  private mutating func append(_ items: [ToolbarItemConfig], to toolbar: Identity?) {
    guard !items.isEmpty else { return }
    if let toolbar {
      tools[toolbar, default: []].append(contentsOf: items)
    } else {
      unhosted.append(contentsOf: items)
    }
  }

  func reconcile(_ root: ResolvedNode) -> LatePreferenceReconciliationOutput {
    // A host can appear anywhere in a deeply nested tree. Keep the path
    // on the heap and copy a child array only when a host actually changes.
    struct Frame {
      var children: [ResolvedNode]
      var nextIndex = 0
      var changed = false
      var refoldPalette = false
      var navigationKeys: Set<ObjectIdentifier> = []
    }
    var parents: [Frame] = []
    var frame = Frame(children: root.children)
    var requiresRelayout = false
    while true {
      if frame.nextIndex < frame.children.count {
        let index = frame.nextIndex
        frame.nextIndex += 1
        let child = frame.children[index]
        if child.children.isEmpty && child.layoutMetadata.layoutValues.isEmpty { continue }
        parents.append(frame)
        frame = Frame(children: child.children)
        continue
      }
      var parent = parents.popLast()
      var node = parent.map { $0.children[$0.nextIndex - 1] } ?? root
      if frame.changed {
        // The child setter refolds preferences. Keep the node's declarations
        // and the original consumption of unrelated preference keys.
        var preferences = node.preferenceValues
        if frame.navigationKeys.isEmpty {
          node.children = frame.children
        } else {
          frame.navigationKeys = node.replaceChildren(
            frame.children, refoldingPreferenceKeys: frame.navigationKeys)
          preferences = node.preferenceValues
        }
        if frame.refoldPalette {
          preferences[PaletteCommandsPreferenceKey.self] =
            node.preferenceValues[PaletteCommandsPreferenceKey.self]
            + node.layoutMetadata.directPaletteCommands
        }
        node.preferenceValues = preferences
      }
      // Layout realization refolds inherited keys from the new children,
      // even below a closed sheet. Only the commands attached outside the
      // sheet may reach its parent.
      if node.needsPaletteAbsorption {
        node.preferenceValues[PaletteCommandsPreferenceKey.self] =
          node.layoutMetadata.directPaletteCommands
        frame.refoldPalette = true
        frame.changed = true
      }
      // A stack waits for its own surface, including any inner host. A
      // changed surface needs placement before a toolbar can collect from it.
      if let resume = node.navigationHost?.resume?.value(), let surface = node.children.first {
        let updated = resume(surface, node)
        if updated.children.first?.identity != surface.identity
          || navigationLabels[node.identity] != updated.semanticMetadata.accessibilityLabel
          || node.semanticMetadata.accessibilityControl
            != updated.semanticMetadata.accessibilityControl
        {
          requiresRelayout = true
        }
        frame.navigationKeys.formUnion(node.preferenceValues.keyIdentifiers)
        frame.navigationKeys.formUnion(updated.preferenceValues.keyIdentifiers)
        frame.changed = true
        node = updated
      }
      if !requiresRelayout || frame.navigationKeys.isEmpty, let updated = reconcileHost(node) {
        requiresRelayout = requiresRelayout || !updated.isEquivalentForPlacement(to: node)
        frame.changed = frame.changed || updated != node
        node = updated
      }
      guard var previous = parent else {
        node.preferenceValues[ToolbarItemsPreferenceKey.self] = unhosted
        return .init(
          resolved: node, changed: frame.changed, requiresRelayout: requiresRelayout)
      }
      parent = nil
      if frame.changed {
        previous.children[previous.nextIndex - 1] = node
        previous.changed = true
        previous.refoldPalette = previous.refoldPalette || frame.refoldPalette
        previous.navigationKeys.formUnion(frame.navigationKeys)
      }
      frame = previous
    }
  }

  private func reconcileHost(_ node: ResolvedNode) -> ResolvedNode? {
    if let host = node.layoutMetadata.toolbarHost {
      guard let reconcile = host.reconcile.value() else {
        preconditionFailure("A toolbar host was reconciled off its session.")
      }
      return reconcile(node, tools[host.identity] ?? [])
    }
    if let host = node.layoutMetadata.paletteHost {
      let current = commands[host.source] ?? []
      if !host.contributions.commands.elementsEqual(
        current,
        by: { $0.action.isSameAction(as: $1.action) }
      ) {
        return host.refresh.value()?(current)
      }
    }
    return nil
  }
}

extension ResolvedNode {
  fileprivate var needsPaletteAbsorption: Bool {
    layoutMetadata.paletteBoundary != nil
      && !preferenceValues[PaletteCommandsPreferenceKey.self].elementsEqual(
        layoutMetadata.directPaletteCommands,
        by: { $0.action.isSameAction(as: $1.action) }
      )
  }

  fileprivate func withToolbarLatePreferenceHost(
    style: AnyToolbarStyle,
    context: ResolveContext
  ) -> ResolvedNode {
    var copy = self
    let debugValue = "\(style.snapshotLabel):\(style.placement)"
    // The reconcile below runs in the layout stage, off the resolve
    // stack, so `ResolveLifetimeScopeContext.current` is nil there and every
    // node it mints (`…/toolbar-scope` and its interior) is reported to no
    // scope and left with NO lifetime anchor at all — stranded and unreachable
    // the moment its declaring host stops committing it (F91). Capture the
    // declaring host here, where `ViewNodeContext.current` still names it, and
    // reinstall it around the reconcile exactly as delayed indexed-child
    // realization does for its own out-of-stack mints.
    let latePreferenceHost = ViewNodeContext.current
    copy.layoutMetadata = copy.layoutMetadata.settingLayoutValue(
      ToolbarLatePreferenceHostDescriptor(
        owner: latePreferenceHost?.stateOwnerHandle,
        identity: context.identity,
        structuralPath: context.structuralPath,
        environment: context.environment,
        transaction: context.transaction,
        style: style,
        reconcile: ConfinedValue<(ResolvedNode, [ToolbarItemConfig]) -> ResolvedNode>({
          [weak latePreferenceHost] node, items in
          let reconcile = {
            node.reconciledToolbarHost(
              items: items,
              style: style,
              context: context
            )
          }
          guard let viewGraph = context.viewGraph else {
            return reconcile()
          }
          return viewGraph.withCapturedResolveLifetimeScope(
            hostedBy: latePreferenceHost,
            reconcile
          )
        })
      ),
      for: toolbarLatePreferenceHostMetadataKey,
      debugName: "toolbar-host",
      debugValue: debugValue
    )
    return copy
  }

  fileprivate func reconciledToolbarHostWork(
    items: [ToolbarItemConfig],
    style: AnyToolbarStyle,
    context: ResolveContext
  ) -> ResolveWork<ResolvedNode> {
    let context = context.applyingCurrentFrameResolveInputs()
    var content = toolbarHostContent()
    // A selective update can replace the builder's group without running
    // ToolbarView again. Supply its implicit stack on both host paths.
    if content.children.count == 1, content.children[0].kind == .view(.group),
      case .intrinsic = content.children[0].layoutBehavior
    {
      content.children[0].layoutBehavior =
        VStackLayout(alignment: .leading, spacing: 0).builtinLayoutBehavior
    }

    var absorbedPreferences = preferenceValues
    absorbedPreferences[ToolbarItemsPreferenceKey.self] = []

    let topItems = items.filter { item in
      switch item.position {
      case .top: true
      case .bottom: false
      case .automatic: style.placement == .top
      }
    }
    let bottomItems = items.filter { item in
      switch item.position {
      case .top: false
      case .bottom: true
      case .automatic: style.placement == .bottom
      }
    }
    // The style owns item layout and the automatic edge; explicit positions
    // partition contributions into independent strips with stable identities.
    let topName: StaticString = style.placement == .top ? "toolbar-strip" : "toolbar-strip-top"
    let bottomName: StaticString =
      style.placement == .bottom ? "toolbar-strip" : "toolbar-strip-bottom"
    return resolvedToolbarItemsStripWork(
      items: topItems, style: style, context: context.child(component: .named(topName))
    ).flatMap { top in
      resolvedToolbarItemsStripWork(
        items: bottomItems, style: style, context: context.child(component: .named(bottomName))
      ).flatMap { bottom in
        // Late reconciliation cannot retire the previous graph subtree until
        // the host re-applies. A signature change schedules that one follow-up;
        // empty-strip signatures also track removal, without re-arming it.
        if top.itemSetChanged || bottom.itemSetChanged {
          context.invalidationProxy?.invalidator?.requestInvalidation(of: [identity])
        }
        guard top.node != nil || bottom.node != nil else {
          var passthrough = self
          passthrough.children = content.children
          passthrough.layoutBehavior = content.layoutBehavior
          passthrough.preferenceValues = absorbedPreferences
          return .value(passthrough)
        }
        return ToolbarScopeNode(
          contentChildren: content.children, contentLayoutBehavior: content.layoutBehavior,
          topStrip: top.node, bottomStrip: bottom.node
        ).resolveWork(in: context.child(component: .named("toolbar-scope"))).map { toolbarNode in
          var scopeWithStrips = self
          scopeWithStrips.children = [toolbarNode]
          var edges: Edge.Set = []
          if top.node != nil { edges.insert(.top) }
          if bottom.node != nil { edges.insert(.bottom) }
          scopeWithStrips.layoutBehavior = .safeAreaIgnoring(
            context.environmentValues.safeAreaInsets.masked(to: edges), fillsProposal: true)
          scopeWithStrips.preferenceValues = absorbedPreferences
          return scopeWithStrips
        }
      }
    }
  }

  fileprivate func reconciledToolbarHost(
    items: [ToolbarItemConfig], style: AnyToolbarStyle, context: ResolveContext
  ) -> ResolvedNode {
    reconciledToolbarHostWork(items: items, style: style, context: context).run()
  }

  fileprivate func toolbarHostContent() -> (
    children: [ResolvedNode],
    layoutBehavior: LayoutBehavior
  ) {
    guard children.count == 1, children[0].kind == .view(.toolbarScope) else {
      return (children, layoutBehavior)
    }
    var node = children[0]
    while node.kind == .view(.toolbarScope) || node.kind == .view(.toolbarInset) {
      guard let child = node.children.first else { return (children, layoutBehavior) }
      node = child
    }
    guard node.kind == .view(.toolbarContent) else {
      return (children, layoutBehavior)
    }
    return (node.children, node.layoutBehavior)
  }
}

private enum EmptyToolbarStrip: Hashable { case empty }

/// The strip subtree plus whether its item-set/style signature differs from
/// the one the signature cache last stored for this strip — i.e. a committed
/// strip was REPLACED by a different item set. A plain cache miss (first
/// frame, environment or transaction drift, a suppressed-reuse frame) is not
/// a replacement and must not re-arm the host follow-up frame.
private struct ResolvedToolbarStrip {
  var node: ResolvedNode?
  var itemSetChanged: Bool
}

private func resolvedToolbarItemsStripWork(
  items: [ToolbarItemConfig],
  style: AnyToolbarStyle,
  context: ResolveContext
) -> ResolveWork<ResolvedToolbarStrip> {
  if items.isEmpty {
    let previous = context.viewGraph?.signatureCacheStoredSignature(
      namespace: .toolbarStrip, owner: context.identity)
    let emptySignature = AnyID(EmptyToolbarStrip.empty)
    // Store only the absence signature. No view, handlers or paint is mounted
    // for an empty edge; the marker is never restored as a resolved subtree.
    context.viewGraph?.storeInSignatureCache(
      namespace: .toolbarStrip, owner: context.identity,
      signature: emptySignature,
      node: ResolvedNode(identity: context.identity, kind: .view(.emptyToolbarStrip)))
    return .value(
      ResolvedToolbarStrip(
        node: nil, itemSetChanged: previous != nil && previous != emptySignature))
  }
  // The strip derives from the content's toolbar-item preference fold — data
  // the invalidation tracker does not see — and it resolves beside the host's
  // content, outside every invalidation cone its contributors form. A fresh
  // resolve means the strip cache below could not vouch for the committed
  // strip (first frame, a changed item set or style, environment or
  // transaction drift, suppressed reuse), so retained reuse and memo reuse
  // must both stand down for it. Value-blind retained reuse otherwise serves the
  // strip's interior from the previous item set: the screen shows the new
  // items while each slot's graph node keeps its old `ToolbarItemButton`,
  // and that button re-registers the old item's action the next time it
  // re-evaluates on its own (a press), so a click runs a neighboring item.
  var freshStripContext = context
  freshStripContext.withinChurnedSubtree = true

  guard let signature = ToolbarStripSignature(items: items, style: style) else {
    // No reuse signature (a custom layout without measurement/placement
    // signatures): the strip resolves fresh every frame and carries no
    // comparable item-set identity — never re-arm the host follow-up here.
    return ToolbarItemsStrip(items: items, style: style).resolveWork(in: freshStripContext).map {
      ResolvedToolbarStrip(node: $0, itemSetChanged: false)
    }
  }

  let cacheSignature = AnyID(signature)
  let previousSignature = context.viewGraph?.signatureCacheStoredSignature(
    namespace: .toolbarStrip,
    owner: context.identity
  )
  let itemSetChanged =
    previousSignature != nil && previousSignature != cacheSignature
  if !context.effectiveSuppressesRetainedReuse(at: context.identity),
    let reused = context.viewGraph?.signatureCachedResolvedNode(
      namespace: .toolbarStrip,
      owner: context.identity,
      signature: cacheSignature,
      environment: context.environment,
      transaction: context.transaction
    )
  {
    // The cached tree's restored handlers close over the RESOLVE-TIME item
    // closures, so the reuse leg must re-point them at the current items.
    // The target identities are discovered from the reused subtree's own
    // node records — the same records `restoreRuntimeRegistrations` replays
    // — so they track the strip's real lowering by construction (F175: a
    // hand-mirrored identity mint silently stranded the refresh on any
    // lowering change). Disabled items never register an action (Button
    // gates registration on `isEnabled`) and the cache signature includes
    // `isEnabled`, so the discovered identities pair positionally with the
    // enabled items; on any count mismatch fall through to a fresh resolve
    // instead of refreshing blindly.
    let enabledItems = items.filter(\.isEnabled)
    let refreshIdentities =
      context.viewGraph?.actionRegistrationIdentities(inReusedSubtree: reused) ?? []
    if refreshIdentities.count == enabledItems.count {
      context.viewGraph?.recordReusedSubtree(
        reused,
        invalidator: context.invalidationProxy?.invalidator,
        retained: true
      )
      context.viewGraph?.restoreRuntimeRegistrations(
        for: reused,
        into: context.runtimeRegistrations
      )
      refreshToolbarItemActionRegistrations(enabledItems, at: refreshIdentities, in: context)
      context.recordResolvedReuse(count: reused.subtreeNodeCount)
      var structurallyStamped = reused
      structurallyStamped.structuralPath = context.structuralPath
      return .value(ResolvedToolbarStrip(node: structurallyStamped, itemSetChanged: false))
    }
  }

  return ToolbarItemsStrip(items: items, style: style).resolveWork(in: freshStripContext).map {
    resolved in
    context.viewGraph?.storeInSignatureCache(
      namespace: .toolbarStrip,
      owner: context.identity,
      signature: cacheSignature,
      node: resolved
    )
    return ResolvedToolbarStrip(node: resolved, itemSetChanged: itemSetChanged)
  }
}

private func refreshToolbarItemActionRegistrations(
  _ enabledItems: [ToolbarItemConfig],
  at identities: [Identity],
  in stripContext: ResolveContext
) {
  for (item, identity) in zip(enabledItems, identities) {
    let action = item.actionHandle.plainAction(preferring: stripContext.confinedValueTable)
    stripContext.viewGraph?.refreshActionRegistration(
      identity: identity,
      handler: {
        action?()
        return true
      },
      // sourceIdentity locates the contribution, not the body that authored
      // its action. Untracked writes need the runtime's root backstop.
      followUpInvalidationIdentity: nil,
      in: stripContext.draftActionRegistry
    )
  }
}

private struct ToolbarStripSignature: Hashable {
  var styleType: String
  var placement: ToolbarPlacement
  var layout: String
  var items: [ToolbarStripItemSignature]

  init?(
    items: [ToolbarItemConfig],
    style: AnyToolbarStyle
  ) {
    // The signature comes from the *concrete* layout, captured when the
    // style was erased — see `AnyToolbarStyleBox.layoutSignature`.
    guard let layout = style.layoutSignature else {
      return nil
    }
    styleType = style.snapshotLabel
    placement = style.placement
    self.layout = layout
    self.items = items.map(ToolbarStripItemSignature.init(item:))
  }

}

private struct ToolbarStripItemSignature: Hashable {
  var title: String
  var icon: ToolbarStripIconSignature?
  var position: ToolbarItemConfig.Position
  var isEnabled: Bool
  var systemHint: String?

  init(item: ToolbarItemConfig) {
    title = item.title
    icon = item.icon.map(ToolbarStripIconSignature.init(icon:))
    position = item.position
    isEnabled = item.isEnabled
    systemHint = item.systemHint
  }
}

private struct ToolbarStripIconSignature: Hashable {
  var source: ImageSource
  var isResizable: Bool
  var scalingMode: ImageScalingMode

  init(icon: Image) {
    source = icon.source
    isResizable = icon.isResizable
    scalingMode = icon.scalingMode
  }
}

func toolbarLayoutSignature<L: Layout>(
  _ layout: L
) -> String? {
  let layoutType = String(reflecting: L.self)
  if let builtinLayout = layout as? any BuiltinLayoutBehaviorProviding {
    return "builtin:\(layoutType):\(String(reflecting: builtinLayout.builtinLayoutBehavior))"
  }
  guard
    let measurementSignature = layout.measurementReuseSignature,
    let placementSignature = layout.placementReuseSignature
  else {
    return nil
  }

  return "signed:\(layoutType):measure:\(measurementSignature):"
    + "place:\(placementSignature)"
}

private struct ToolbarScopeNode: PrimitiveView, ResolvableView {
  let contentChildren: [ResolvedNode]
  let contentLayoutBehavior: LayoutBehavior
  let topStrip: ResolvedNode?
  let bottomStrip: ResolvedNode?

  func resolveElements(in context: ResolveContext) -> [ResolvedNode] {
    makeResolveWork(in: context).run()
  }

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    ToolbarContentNode(children: contentChildren, layoutBehavior: contentLayoutBehavior)
      .resolveWork(in: context.child(component: .named("content"))).flatMap { content in
        let inner: ResolveWork<ResolvedNode>
        if let topStrip, bottomStrip != nil {
          inner = ToolbarInsetNode(content: content, strip: topStrip, edge: .top)
            .resolveWork(in: context.child(component: .named("top-inset")))
        } else {
          inner = .value(content)
        }
        return inner.map { content in
          let edge: Edge = bottomStrip == nil ? .top : .bottom
          let strip = bottomStrip ?? topStrip
          return [
            ResolvedNode(
              identity: context.identity, kind: .view(.toolbarScope),
              children: [content] + (strip.map { [$0] } ?? []),
              environmentSnapshot: context.environment, transactionSnapshot: context.transaction,
              layoutBehavior: .safeAreaInset(
                edge: edge, alignment: edge == .top ? .top : .bottom, spacing: 0, safeArea: .zero)
            )
          ]
        }
      }
  }
}

private struct ToolbarInsetNode: PrimitiveView, ResolvableView {
  let content: ResolvedNode
  let strip: ResolvedNode
  let edge: Edge

  func resolveElements(in context: ResolveContext) -> [ResolvedNode] {
    [
      ResolvedNode(
        identity: context.identity, kind: .view(.toolbarInset), children: [content, strip],
        environmentSnapshot: context.environment, transactionSnapshot: context.transaction,
        layoutBehavior: .safeAreaInset(
          edge: edge, alignment: edge == .top ? .top : .bottom, spacing: 0, safeArea: .zero)
      )
    ]
  }
}

private struct ToolbarContentNode: PrimitiveView, ResolvableView {
  let children: [ResolvedNode]
  let layoutBehavior: LayoutBehavior

  func resolveElements(in context: ResolveContext) -> [ResolvedNode] {
    // The hosted children are values captured from the frame's resolve, not
    // re-resolved here — a capture-host injection. Every reconcile runs
    // against the graph that resolve wrote (the asynchronous tail makes the
    // prepared state live around it), so the captured stamps name the live
    // nodes and the apply's restamping walk may fast-skip them.
    return [
      ResolvedNode(
        identity: context.identity,
        kind: .view(.toolbarContent),
        children: children,
        environmentSnapshot: context.environment,
        transactionSnapshot: context.transaction,
        layoutBehavior: layoutBehavior
      )
    ]
  }
}

/// Arranges the contributed toolbar items using the style's item
/// layout. Each item is rendered as a Button whose label is the item
/// title; when an icon is present, the title is prefixed by the icon
/// with a single-cell gap.
///
/// The strip claims the full horizontal width of its host and paints a
/// chrome-surface background behind it so the toolbar reads as a
/// distinct bar rather than a floating row of buttons flush against
/// the content.
private struct ToolbarItemsStrip: PrimitiveView, ResolvableView {
  let items: [ToolbarItemConfig]
  let style: AnyToolbarStyle

  func resolveElements(in context: ResolveContext) -> [ResolvedNode] {
    makeResolveWork(in: context).run()
  }

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let layout = style.itemLayout
    let buttons = VariadicView(items.map(ToolbarItemButton.init(config:)))
    let content = layout {
      buttons
    }
    // Frame-then-background so the fill covers the full row width, not
    // just the items' natural extent. Items stay flush-leading; the
    // Rectangle fills the trailing slack.
    let strip =
      content
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        Rectangle().fill(AnyShapeStyle(.terminalSurfaceBackground))
      }
    return strip.resolveWork(in: context).map { resolved in
      // Fresh buttons are authored by ToolbarItemButton, whose identity is
      // also below the contributor's body. Apply the same action backstop as
      // the reuse path so the next activation cannot strand untracked writes.
      let enabledItems = items.filter(\.isEnabled)
      let identities =
        context.viewGraph?.actionRegistrationIdentities(inReusedSubtree: resolved) ?? []
      if identities.count == enabledItems.count {
        refreshToolbarItemActionRegistrations(enabledItems, at: identities, in: context)
      }
      return [resolved]
    }
  }
}

private struct ToolbarItemButton: View {
  let config: ToolbarItemConfig

  var body: some View {
    Button(action: config.action) {
      if let icon = config.icon {
        HStack(spacing: 1) {
          icon
          Text(config.title)
        }
      } else {
        Text(config.title)
      }
    }
    .systemHint(config.systemHint)
    .accessibilityLabel(config.title)
    .disabled(!config.isEnabled)
  }
}

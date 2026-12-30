public import SwiftTUICore

/// A data-driven destination host for terminal-native surface replacement.
///
/// `NavigationStack` has no built-in chrome. It renders the root content when
/// its path and destination bindings are inactive, and renders the topmost
/// destination declared by that data otherwise.
public struct NavigationStack<Root: View>: PrimitiveView, Identifiable, IterativeResolvableView {
  /// The framework-derived identity of this stack.
  ///
  /// Stack lifetime and navigation identity follow structural view identity.
  /// Callers do not supply an identifier to the initializer.
  public let id: AnyID
  private let pathBinding: NavigationPathBinding?
  private let root: Root

  public init(
    @ViewBuilder root: () -> Root
  ) {
    id = implicitNavigationStackID()
    pathBinding = nil
    self.root = root()
  }

  /// Creates a stack whose pushed destinations are derived from `path`.
  ///
  /// Append values to push, remove the last value to pop, and remove every
  /// value to return to the root. Register the matching view builder with
  /// ``View/navigationDestination(for:destination:)`` inside the stack.
  public init<Element: Hashable & Sendable>(
    path: Binding<[Element]>,
    @ViewBuilder root: () -> Root
  ) {
    id = implicitNavigationStackID()
    pathBinding = NavigationPathBinding(path)
    self.root = root()
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    return withDynamicPropertyUpdateScope(self, for: context) {
      resolvedNode(in: context).map { [$0] }
    }
  }

  private func resolvedNode(in context: ResolveContext) -> ResolveWork<ResolvedNode> {
    // Publish this stack's identity as the declaration scope for the
    // `navigationDestination(...)` modifiers resolving in its subtree. The
    // stack's identity is structural (position-based) and sits outside any
    // branch its root toggles, so it is stable
    // per stack and unique across sibling stacks — the branch-independent,
    // per-stack-unique root a stable-`.id` source needs for its pushed surface
    // (see `navigationDestinationDeclarationRoot`).
    let rootContext =
      context
      .child(component: .named("Root"))
      .settingEnvironment(\.navigationDestinationDeclarationScope, to: context.identity)
    return root.resolveWork(in: rootContext).flatMap { rootNode in
      let chain = NavigationChain(path: pathBinding)
      return chain.advance(from: rootNode, in: context).map { result in
        var visible = result.visible
        visible.semanticMetadata.isAccessibilityContent = true
        var node = ResolvedNode(
          identity: context.identity, kind: .view(.navigationStack), children: [visible],
          environmentSnapshot: context.environment, transactionSnapshot: context.transaction,
          semanticMetadata: focusStructureMetadata(scopeBoundary: true)
        )
        node.semanticMetadata.accessibilityRole = .region
        result.install(on: &node, in: context)
        let output = result.chain.output
        node.applyPreferenceOperation(producing: NavigationOutput.ownedKeys) { stack in
          (stack.navigationHost?.output ?? output).fold(into: &stack)
        }
        return node
      }
    }
  }
}

private func implicitNavigationStackID() -> AnyID {
  if let scope = currentStateOwnerScope() {
    return AnyID(scope.structuralPath)
  }
  return AnyID("NavigationStack")
}

private struct NavigationPathBinding {
  var bindingID: AnyID?
  var valueTypeID: ObjectIdentifier
  var valueTypeName: String
  var values: () -> [AnyHashableSendable]
  var popLast: () -> Void

  init<Element: Hashable & Sendable>(_ binding: Binding<[Element]>) {
    let stateOwnerScope = makeLazySubviewStateOwnerScope()
    bindingID = binding.bindingSourceID
    valueTypeID = ObjectIdentifier(Element.self)
    valueTypeName = String(reflecting: Element.self)
    values = {
      withStateOwnerScope(stateOwnerScope) {
        binding.wrappedValue.map(AnyHashableSendable.init)
      }
    }
    popLast = {
      guard binding.hasLiveNavigationOwner else { return }
      withStateOwnerScope(stateOwnerScope) {
        var path = binding.wrappedValue
        guard !path.isEmpty else { return }
        path.removeLast()
        binding.wrappedValue = path
      }
    }
  }
}

extension View {
  /// Registers a Boolean-driven destination for the nearest navigation stack.
  public func navigationDestination<Destination: View>(
    isPresented: Binding<Bool>,
    @ViewBuilder destination: () -> Destination
  ) -> some View {
    modifier(
      BooleanNavigationDestinationModifier(
        isPresented: isPresented,
        destination: destination(),
        destinationStateOwnerScope: makeLazySubviewStateOwnerScope(),
        dismissStateOwnerScope: makeLazySubviewStateOwnerScope()
      )
    )
  }

  /// Registers an item-driven destination for the nearest navigation stack.
  public func navigationDestination<Item: Identifiable & Sendable, Destination: View>(
    item: Binding<Item?>,
    @ViewBuilder destination: @escaping (Item) -> Destination
  ) -> some View where Item.ID: Sendable {
    modifier(
      ItemNavigationDestinationModifier(
        item: item,
        destination: destination,
        destinationStateOwnerScope: makeLazySubviewStateOwnerScope(),
        dismissStateOwnerScope: makeLazySubviewStateOwnerScope()
      )
    )
  }

  /// Registers a destination builder for values stored in the nearest
  /// navigation stack's typed path.
  public func navigationDestination<Data: Hashable & Sendable, Destination: View>(
    for data: Data.Type,
    @ViewBuilder destination: @escaping (Data) -> Destination
  ) -> some View {
    modifier(
      ValueNavigationDestinationModifier(
        data: data,
        destination: destination,
        destinationStateOwnerScope: makeLazySubviewStateOwnerScope()
      )
    )
  }
}

public struct BooleanNavigationDestinationModifier<Destination: View>:
  IterativePrimitiveViewModifier
{
  var isPresented: Binding<Bool>
  var destination: Destination
  var destinationStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      var node = completed
      let sourceIdentity = node.identity
      let modifierOrdinal = navigationDestinationModifierOrdinal(on: node)
      let declarationIdentity = navigationDestinationDeclarationIdentity(
        sourceIdentity: sourceIdentity,
        sourceEntity: node.entityIdentity,
        modifierOrdinal: modifierOrdinal,
        scope: context.environmentValues.navigationDestinationDeclarationScope,
        bindingSourceID: isPresented.navigationDestinationBindingKey
      )
      let activationOrdinal = updateNavigationDestinationActivation(
        sourceIdentity: sourceIdentity,
        modifierOrdinal: modifierOrdinal,
        bindingSourceID: isPresented.navigationDestinationBindingKey,
        activeKey: isPresented.wrappedValue ? .boolean : nil,
        in: context
      )
      let dismissInvalidator = context.invalidationProxy?.invalidator

      let instance = activationOrdinal.map { ordinal in
        NavigationDestinationInstance(
          identity: declarationIdentity.child(.init(rawValue: "Activation[\(ordinal)]")),
          payload: NavigationDestinationPayload(
            navigationDestinationStateOwnerScope: destinationStateOwnerScope,
            declarationIdentity: declarationIdentity
          ) {
            destination
          },
          bindingID: isPresented.bindingSourceID,
          isActive: { [isPresented, dismissStateOwnerScope] in
            isPresented.hasLiveNavigationOwner
              && withStateOwnerScope(dismissStateOwnerScope) { isPresented.wrappedValue }
          },
          dismiss: { [isPresented, dismissStateOwnerScope, dismissInvalidator, sourceIdentity] in
            withStateOwnerScope(dismissStateOwnerScope) {
              isPresented.wrappedValue = false
            }
            dismissInvalidator?.requestInvalidation(of: [sourceIdentity])
          }
        )
      }

      let contribution = NavigationDestinationDeclarationPreferenceValue(
        declarations: [
          .init(
            sourceIdentity: sourceIdentity,
            declarationIdentity: declarationIdentity,
            instance: instance
          )
        ]
      )
      node.applyPreferenceOperation { node in
        node.preferenceValues.merge(
          NavigationDestinationDeclarationPreferenceKey.self, value: contribution)
      }
      return [node]

    }
  }
}

public struct ItemNavigationDestinationModifier<Item: Identifiable & Sendable, Destination: View>:
  IterativePrimitiveViewModifier
where Item.ID: Sendable {
  var item: Binding<Item?>
  var destination: (Item) -> Destination
  var destinationStateOwnerScope: StateOwnerScope?
  var dismissStateOwnerScope: StateOwnerScope?

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      var node = completed
      let sourceIdentity = node.identity
      let modifierOrdinal = navigationDestinationModifierOrdinal(on: node)
      let declarationIdentity = navigationDestinationDeclarationIdentity(
        sourceIdentity: sourceIdentity,
        sourceEntity: node.entityIdentity,
        modifierOrdinal: modifierOrdinal,
        scope: context.environmentValues.navigationDestinationDeclarationScope,
        bindingSourceID: item.navigationDestinationBindingKey
      )
      let currentItem = item.wrappedValue
      let activeKey = currentItem.map { NavigationDestinationActivationKey($0.id) }
      let activationOrdinal = updateNavigationDestinationActivation(
        sourceIdentity: sourceIdentity,
        modifierOrdinal: modifierOrdinal,
        bindingSourceID: item.navigationDestinationBindingKey,
        activeKey: activeKey,
        in: context
      )
      let dismissInvalidator = context.invalidationProxy?.invalidator

      let instance: NavigationDestinationInstance? =
        if let currentItem, let activationOrdinal {
          NavigationDestinationInstance(
            identity:
              declarationIdentity
              .child(.named("Item"))
              .explicitID(currentItem.id)
              .child(.init(rawValue: "Activation[\(activationOrdinal)]")),
            payload: NavigationDestinationPayload(
              navigationDestinationStateOwnerScope: destinationStateOwnerScope,
              declarationIdentity: declarationIdentity
            ) {
              destination(currentItem)
            },
            bindingID: item.bindingSourceID,
            isActive: { [item, dismissStateOwnerScope, id = currentItem.id] in
              item.hasLiveNavigationOwner
                && withStateOwnerScope(dismissStateOwnerScope) { item.wrappedValue?.id == id }
            },
            dismiss: { [item, dismissStateOwnerScope, dismissInvalidator, sourceIdentity] in
              withStateOwnerScope(dismissStateOwnerScope) {
                item.wrappedValue = nil
              }
              dismissInvalidator?.requestInvalidation(of: [sourceIdentity])
            }
          )
        } else {
          nil
        }

      let contribution = NavigationDestinationDeclarationPreferenceValue(
        declarations: [
          .init(
            sourceIdentity: sourceIdentity,
            declarationIdentity: declarationIdentity,
            instance: instance
          )
        ]
      )
      node.applyPreferenceOperation { node in
        node.preferenceValues.merge(
          NavigationDestinationDeclarationPreferenceKey.self, value: contribution)
      }
      return [node]

    }
  }
}

/// The modifier value produced by
/// ``View/navigationDestination(for:destination:)``.
public struct ValueNavigationDestinationModifier<Data: Hashable & Sendable, Destination: View>:
  IterativePrimitiveViewModifier
{
  var data: Data.Type
  var destination: (Data) -> Destination
  var destinationStateOwnerScope: StateOwnerScope?

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      var node = completed
      let sourceIdentity = node.identity
      let modifierOrdinal = navigationDestinationModifierOrdinal(on: node)
      let declarationIdentity = navigationDestinationDeclarationIdentity(
        sourceIdentity: sourceIdentity,
        sourceEntity: node.entityIdentity,
        modifierOrdinal: modifierOrdinal,
        scope: context.environmentValues.navigationDestinationDeclarationScope
      )

      let contribution = NavigationValueDestinationPreferenceValue(
        declarations: [
          .init(
            sourceIdentity: sourceIdentity,
            declarationIdentity: declarationIdentity,
            valueTypeID: ObjectIdentifier(data),
            valueTypeName: String(reflecting: data),
            makePayload: { [destination, destinationStateOwnerScope] value in
              guard let value = value.unwrap(as: Data.self) else {
                return nil
              }
              return NavigationDestinationPayload(
                navigationDestinationStateOwnerScope: destinationStateOwnerScope,
                declarationIdentity: declarationIdentity
              ) {
                destination(value)
              }
            }
          )
        ]
      )
      node.applyPreferenceOperation { node in
        node.preferenceValues.merge(
          NavigationValueDestinationPreferenceKey.self, value: contribution)
      }
      return [node]

    }
  }
}

package func navigationDestinationPopAction(
  in preferences: NavigationDestinationPopPreferenceValue,
  along scopePath: [Identity],
  confinedValues: ConfinedValueTable? = nil
) -> (() -> Void)? {
  let entries = preferences.entries
  guard !entries.isEmpty else {
    return nil
  }
  guard !scopePath.isEmpty else {
    return entries.last?.dismiss.plainAction(preferring: confinedValues)
  }

  let scopedEntries = entries.filter { scopeDepth(of: $0.scopeIdentity, in: scopePath) >= 0 }
  return scopedEntries.max { lhs, rhs in
    scopeDepth(of: lhs.scopeIdentity, in: scopePath)
      < scopeDepth(of: rhs.scopeIdentity, in: scopePath)
  }?.dismiss.plainAction(preferring: confinedValues)
}

private let navigationDestinationDepthLimit = 32

/// A stack owns the active instance, not the registration which originally
/// produced it. Store the latter's absence on the stack's checkpointed node.
/// Never archive these closures as dormant application state.
private struct NavigationMount {
  struct Push {
    var instance: NavigationDestinationInstance
    var detached = false
  }
  var bindings: [Identity: Push] = [:]
  struct Action {
    let lease: NavigationActionLease
    let dismiss: () -> Void
  }
  var actions: [Identity: Action] = [:]

  static func read(from host: ViewNode?) -> Self {
    host?.stateSlotStorage(ordinal: StateSlotOrdinals.navigationMount)?
      .value(as: Self.self) ?? Self()
  }
}

private final class NavigationActionLease: Sendable {
  let bindingID: AnyID?
  init(_ bindingID: AnyID?) { self.bindingID = bindingID }
}

/// The part of the chain which owns a stack's preference boundary. A refold
/// is pure: it does not run builders, install handlers or dismiss bindings.
private struct NavigationOutput: Sendable {
  var covered = PreferenceValues()
  var pops: [NavigationDestinationPopEntry] = []
  var resets: [NavigationBindingReset] = []
  var issues: [RuntimeIssue] = []

  static let ownedKeys: Set<ObjectIdentifier> = [
    ObjectIdentifier(ToolbarItemsPreferenceKey.self),
    ObjectIdentifier(PaletteCommandsPreferenceKey.self),
    ObjectIdentifier(NavigationTitlePreferenceKey.self),
    ObjectIdentifier(NavigationDestinationDeclarationPreferenceKey.self),
    ObjectIdentifier(NavigationValueDestinationPreferenceKey.self),
    ObjectIdentifier(NavigationDestinationPopPreferenceKey.self),
    ObjectIdentifier(RuntimeIssuePreferenceKey.self),
  ]

  func fold(into node: inout ResolvedNode) {
    guard let visible = node.children.first else { return }
    var preferences = covered
    // Covered surfaces supply ordinary values, never live input or chrome.
    preferences[ToolbarItemsPreferenceKey.self] = []
    preferences[PaletteCommandsPreferenceKey.self] = []
    preferences[NavigationDestinationPopPreferenceKey.self].entries.removeAll()
    let title = visible.preferenceValues[NavigationTitlePreferenceKey.self]
    let item = title.map {
      ToolbarItemConfig(title: $0, position: .top, isEnabled: false, action: {})
    }
    node.setNavigationTitleContribution(item)
    if let item { preferences.merge(ToolbarItemsPreferenceKey.self, value: [item]) }
    preferences.merge(visible.preferenceValues)
    preferences[NavigationDestinationDeclarationPreferenceKey.self] = .init()
    preferences[NavigationValueDestinationPreferenceKey.self] = .init()
    preferences[NavigationTitlePreferenceKey.self] = nil
    preferences.merge(
      NavigationDestinationPopPreferenceKey.self, value: .init(entries: pops, resets: resets))
    preferences.mergeRuntimeIssues(issues)
    node.semanticMetadata.accessibilityLabel = title ?? "Navigation"
    node.preferenceValues = preferences
  }
}

/// Continue at the first surface which needs placement. In particular, do
/// not pick an eager sibling before a reader earlier in the same surface has
/// contributed its typed builder. The next pass measures the chosen detail,
/// never the hidden root or a speculative row of an indexed collection.
private struct NavigationChain {
  var path: NavigationPathBinding?
  var values: [AnyHashableSendable]
  var builders: [NavigationValueDestinationDeclaration] = []
  var inherited: [NavigationDestinationDeclaration] = []
  var output = NavigationOutput()
  var activeSurfaceContentNodeIDs: Set<ViewNodeID> = []
  var mounted = NavigationMount()

  init(path: NavigationPathBinding?) {
    self.path = path
    values = path?.values() ?? []
  }

  func advance(
    from surface: ResolvedNode, in context: ResolveContext, realized: Bool = false
  ) -> ResolveWork<NavigationResolution> {
    .deferred {
      if !realized && surface.customLayoutFallbackSummary.layoutRealizedContentCount > 0 {
        return .value(.init(chain: self, visible: surface, pending: true))
      }
      var chain = self
      guard var instance = chain.nextInstance(from: surface, in: context) else {
        return .value(.init(chain: chain, visible: surface, pending: false))
      }
      context.viewGraph?.reportDetachedResolvedLifetimeResult(surface)
      chain.output.covered.merge(surface.preferenceValues)
      chain.guardDismissal(of: &instance, in: context)
      chain.output.pops.append(.init(scopeIdentity: instance.identity, dismiss: instance.dismiss))
      // A declaration captures the builder's owner. Its destination reads
      // the enclosing stack environment, plus the local dismissal action.
      let placement = context.replacingIdentity(with: instance.identity)
        .settingEnvironment(\.navigationDestinationDeclarationScope, to: instance.identity)
      return NavigationDestinationSurface(instance: instance).resolveWork(in: placement)
        .flatMap { completed in
          // A folded .id can collapse the surface onto its host. Its payload
          // is the distinct node that the teardown barrier needs to track.
          if let id = completed.children.first?.viewNodeID {
            chain.activeSurfaceContentNodeIDs.insert(id)
          }
          return chain.advance(from: completed, in: context)
        }
    }
  }

  private mutating func nextInstance(
    from surface: ResolvedNode, in context: ResolveContext
  ) -> NavigationDestinationInstance? {
    let depth = output.pops.count
    let declarations = surface.preferenceValues[NavigationDestinationDeclarationPreferenceKey.self]
      .declarations
    inherited.append(contentsOf: declarations)
    guard depth < navigationDestinationDepthLimit else {
      if values.count > depth || inherited.contains(where: { $0.instance != nil }) {
        output.issues.append(navigationDepthLimitIssue(identity: context.identity))
      }
      return nil
    }
    if let path, depth < values.count {
      builders.append(
        contentsOf:
          surface.preferenceValues[NavigationValueDestinationPreferenceKey.self].declarations)
      let value = values[depth]
      // The first declaration at the root-most level owns the type.
      if let declaration = builders.first(where: { $0.valueTypeID == path.valueTypeID }),
        let payload = declaration.makePayload.value(preferring: context.confinedValueTable)?(value)
      {
        return .init(
          identity: declaration.declarationIdentity.child(.init(rawValue: "Path[\(depth)]"))
            .explicitID(value),
          payload: payload, bindingID: path.bindingID, dismiss: path.popLast)
      }
      output.issues.append(
        RuntimeIssue(
          severity: .warning,
          code: .Navigation.missingValueDestination, origin: .app,
          message:
            "No navigation destination is registered for path value type \(path.valueTypeName); the path stopped at index \(depth).",
          identity: context.identity))
      self.path = nil
    }

    // Binding destinations from the root and intermediate surfaces can
    // present above a typed path. A binding conflict has its own last-wins rule.
    defer { inherited.removeAll() }
    let parent = output.pops.last?.scopeIdentity ?? context.identity
    let previous = NavigationMount.read(from: ViewNodeContext.current).bindings[parent]
    let instances = inherited.compactMap(\.instance)
    guard let winner = instances.last else {
      guard var previous, previous.instance.bindingID != nil,
        !inherited.contains(where: {
          $0.declarationIdentity == previous.instance.payload.declarationIdentity
        }),
        previous.instance.isActive.value(preferring: context.confinedValueTable)?() == true
      else { return nil }
      previous.detached = true
      mounted.bindings[parent] = previous
      return previous.instance
    }
    if instances.count > 1 {
      output.resets.append(contentsOf: instances.dropLast().map(NavigationBindingReset.init))
      output.issues.append(
        RuntimeIssue(
          severity: .warning, code: .Navigation.multipleActiveDestinations, origin: .app,
          message:
            "\(instances.count) binding-driven navigation destinations were active in the same surface; the last declaration won and every earlier binding was reset.",
          identity: context.identity))
    }
    if let previous, previous.detached, let id = previous.instance.bindingID,
      id == winner.bindingID,
      previous.instance.isActive.value(preferring: context.confinedValueTable)?() == true
    {
      // End exactly the detached activation, through the live declaration.
      output.resets.append(NavigationBindingReset(winner))
      return nil
    }
    mounted.bindings[parent] = .init(instance: winner)
    return winner
  }

  private mutating func guardDismissal(
    of instance: inout NavigationDestinationInstance,
    in context: ResolveContext
  ) {
    guard let host = ViewNodeContext.current, let owner = host.stateOwnerHandle else { return }
    let identity = instance.identity
    let prior = NavigationMount.read(from: host).actions[identity]?.lease
    let lease: NavigationActionLease
    if let prior, prior.bindingID == instance.bindingID {
      lease = prior
    } else {
      lease = NavigationActionLease(instance.bindingID)
    }
    let table = context.confinedValueTable
    let dismiss = instance.dismiss
    let isActive = instance.isActive
    mounted.actions[identity] = .init(lease: lease) {
      if isActive.value(preferring: table)?() == true { dismiss(preferring: table) }
    }
    instance.dismiss = ConfinedAction(
      perform: {
        guard let live = LiveViewGraphRegistry.node(for: owner),
          let current = NavigationMount.read(from: live).actions[identity], current.lease === lease
        else { return }
        current.dismiss()
      }, in: table ?? .current)
  }
}

private struct NavigationResolution {
  var chain: NavigationChain
  var visible: ResolvedNode
  var pending: Bool

  func install(on node: inout ResolvedNode, in context: ResolveContext) {
    let host = ViewNodeContext.current
    if pending || node.navigationHost != nil {
      let chain = chain
      let resume: ConfinedValue<LateNavigationHost.Resume>?
      if pending {
        resume = ConfinedValue { [weak host] surface, node in
          let run = {
            let current = context.applyingCurrentFrameResolveInputs()
            let result = chain.advance(from: surface, in: current, realized: true).run()
            var updated = node
            result.install(on: &updated, in: current)
            var visible = result.visible
            visible.semanticMetadata.isAccessibilityContent = true
            let keys = surface.preferenceValues.keyIdentifiers.union(
              visible.preferenceValues.keyIdentifiers)
            updated.replaceChildren([visible], refoldingPreferenceKeys: keys)
            current.viewGraph?.installLayoutRealizedHost(updated)
            return updated
          }
          guard let graph = context.viewGraph else { return run() }
          return graph.withCapturedResolveLifetimeScope(hostedBy: host, run)
        }
      } else {
        resume = nil
      }
      node.layoutMetadata = node.layoutMetadata.settingLayoutValue(
        LateNavigationHost(output: chain.output, resume: resume),
        for: ObjectIdentifier(LateNavigationHost.self),
        debugName: "navigation-host", debugValue: String(chain.output.pops.count))
    }
    guard !pending else { return }
    if let host {
      context.viewGraph?.recordActiveNavigationSurfaces(
        hostNodeID: host.viewNodeID, contentNodeIDs: chain.activeSurfaceContentNodeIDs)
      if !chain.mounted.actions.isEmpty
        || host.hasStateSlot(ordinal: StateSlotOrdinals.navigationMount)
      {
        withTransientDormantStateSlot {
          host.setStateSlotSilently(
            ordinal: StateSlotOrdinals.navigationMount, value: chain.mounted)
        }
      }
    }
    var issues = chain.output.covered
    issues.mergeRuntimeIssues(visible.preferenceValues[RuntimeIssuePreferenceKey.self])
    issues.mergeRuntimeIssues(chain.output.issues)
    for issue in issues[RuntimeIssuePreferenceKey.self] {
      context.viewGraph?.recordFrameRuntimeIssue(issue)
    }
    if let dismiss = chain.output.pops.last?.dismiss.plainAction(
      preferring: context.confinedValueTable)
    {
      installAccessibilityFocusActions(on: &node)
      node.semanticMetadata.accessibilityControl = .init(
        actions: [.accessibilityFocus, .accessibilityBlur, .custom], customActions: ["Back"])
      HandlerDescriptorIntake(context: context).composeAccessibilityAction(
        identity: context.identity, preservingExisting: false
      ) { action in
        guard action == .custom("Back") else { return nil }
        dismiss()
        return .changed
      }
    }
  }
}

struct LateNavigationHost: Sendable {
  typealias Resume = (ResolvedNode, ResolvedNode) -> ResolvedNode
  fileprivate var output: NavigationOutput
  var resume: ConfinedValue<Resume>?
}

extension ResolvedNode {
  /// Before its first placement a stack can be just two nodes. Its
  /// destinations can each require another pass to reveal their declarations.
  package var navigationRelayoutAllowance: Int {
    guard customLayoutFallbackSummary.layoutRealizedContentCount > 0 else { return 0 }
    var allowance = 0
    walkPreorder { node, _ in
      guard node.customLayoutFallbackSummary.layoutRealizedContentCount > 0 else {
        return .skipChildren
      }
      if node.navigationHost?.resume != nil {
        allowance = navigationDestinationDepthLimit + 1
        return .stop
      }
      return .descend
    }
    return allowance
  }

  var navigationHost: LateNavigationHost? {
    layoutMetadata.layoutValue(
      for: ObjectIdentifier(LateNavigationHost.self), as: LateNavigationHost.self)
  }
}

private func navigationDepthLimitIssue(identity: Identity) -> RuntimeIssue {
  RuntimeIssue(
    severity: .warning,
    code: .Navigation.depthLimitExceeded, origin: .app,
    message:
      "Navigation exceeded the \(navigationDestinationDepthLimit)-destination safety limit; deeper destinations were not resolved.",
    identity: identity
  )
}

private struct NavigationDestinationSurface: PrimitiveView, IterativeResolvableView {
  var instance: NavigationDestinationInstance

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let contentContext = context.child(component: .named("Content"))
      .settingEnvironment(
        \.dismissAction,
        to: DismissAction(presentation: instance.identity, handler: instance.dismiss))
    return instance.payload.resolveWork(in: contentContext).map { payloadNode in
      let metadata = focusStructureMetadata(scopeBoundary: true)
      return [
        ResolvedNode(
          identity: context.identity,
          kind: .view(.navigationDestination),
          children: [payloadNode],
          environmentSnapshot: context.environment,
          transactionSnapshot: context.transaction,
          semanticMetadata: metadata
        )
      ]
    }
  }
}

private enum NavigationDestinationActivationKey: Equatable, Hashable, Sendable {
  case boolean
  case item(AnyHashableSendable)

  init<ID: Hashable & Sendable>(_ itemID: ID) {
    self = .item(AnyHashableSendable(itemID))
  }
}

extension Binding {
  fileprivate var hasLiveNavigationOwner: Bool {
    guard let bindingSourceOwner else { return true }
    return LiveViewGraphRegistry.node(for: bindingSourceOwner) != nil
  }

  /// The presentation binding's key for destination storage: its authored
  /// declaration, falling back to its source. Never the source owner's
  /// lifetime, which tab dormancy renews for the same declaration (STUI-1307):
  /// keying on it re-minted the destination, restarting its `@State` and
  /// stranding the previous activation's restored records on every return.
  /// Distinct declarations still get distinct storage (STUI-905).
  fileprivate var navigationDestinationBindingKey: AnyID? {
    bindingDeclarationID ?? bindingSourceID
  }
}

private struct NavigationDestinationActivationState: Equatable, Sendable {
  var bindingSourceID: AnyID?
  var activeKey: NavigationDestinationActivationKey?
  var activeOrdinal: Int
  var nextOrdinal: Int

  static let inactive = Self(
    bindingSourceID: nil,
    activeKey: nil,
    activeOrdinal: -1,
    nextOrdinal: 0
  )
}

private func navigationDestinationModifierOrdinal(on node: ResolvedNode) -> Int {
  // Bound and typed destinations share one sequence on the source element.
  // Its preferences also carry declarations from descendants, whose modifiers
  // must not change this source's position when they appear or disappear.
  let bound = node.preferenceValues[NavigationDestinationDeclarationPreferenceKey.self]
  let typed = node.preferenceValues[NavigationValueDestinationPreferenceKey.self]
  return bound.declarations.count { $0.sourceIdentity == node.identity }
    + typed.declarations.count { $0.sourceIdentity == node.identity }
}

private func navigationDestinationDeclarationIdentity(
  sourceIdentity: Identity,
  sourceEntity: EntityIdentity?,
  modifierOrdinal: Int,
  scope: Identity?,
  bindingSourceID: AnyID? = nil
) -> Identity {
  let identity = navigationDestinationDeclarationRoot(
    sourceIdentity: sourceIdentity,
    sourceEntity: sourceEntity,
    scope: scope
  )
  .child(.init(rawValue: "NavigationDestination[\(modifierOrdinal)]"))
  // A conditional can replace one declaration with another at the same
  // stable source and modifier ordinal without an intervening inactive frame.
  // Keep their destination storage separate while preserving same-binding
  // source reorders and cardinality changes.
  return bindingSourceID.map { identity.explicitID($0) } ?? identity
}

/// The branch-independent root the pushed destination surface's identity is
/// built on.
///
/// The declaration, activation, and pushed-surface identities are all derived
/// from this root, so it decides whether the surface's `@State` survives a
/// change in the *source*'s structural identity. A source whose structural
/// `node.identity` flips every frame while its activation stays live — a
/// sibling reorder (a `ConditionalContent` branch swap) or a child-cardinality
/// toggle (a single resolved child vs a synthesized `Group` node) — would
/// otherwise re-mint the surface node and reset its `@State`.
///
/// When the source carries a stable entity (`.id(...)`) *and* resolves inside a
/// `NavigationStack`, root on the enclosing stack's identity plus the source
/// entity: the stack identity is outside the toggled branch (stable and
/// per-stack-unique) and the entity value is branch-independent, so the surface
/// identity is stable across the flip yet cannot collide with another stack's
/// same-`.id` source (their stack scopes differ). Without a stable entity or an
/// enclosing scope there is no branch-independent key, so fall back to the
/// source's structural identity — matching a source that legitimately loses
/// state when its identity changes.
private func navigationDestinationDeclarationRoot(
  sourceIdentity: Identity,
  sourceEntity: EntityIdentity?,
  scope: Identity?
) -> Identity {
  guard let sourceEntity, let scope else {
    return sourceIdentity
  }
  return
    scope
    .child(.named("NavigationDestinationSource"))
    .explicitID(sourceEntity.description)
}

private enum NavigationDestinationDeclarationScopeKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: Identity? = nil
}

extension EnvironmentValues {
  /// The identity of the nearest enclosing `NavigationStack`, published so a
  /// `navigationDestination(...)` modifier can root a stable-`.id` source's
  /// pushed surface on a branch-independent, per-stack-unique key. See
  /// ``navigationDestinationDeclarationRoot``.
  package var navigationDestinationDeclarationScope: Identity? {
    get { self[NavigationDestinationDeclarationScopeKey.self] }
    set { self[NavigationDestinationDeclarationScopeKey.self] = newValue }
  }
}

private func updateNavigationDestinationActivation(
  sourceIdentity: Identity,
  modifierOrdinal: Int,
  bindingSourceID: AnyID?,
  activeKey: NavigationDestinationActivationKey?,
  in context: ResolveContext
) -> Int? {
  guard let ownerNode = context.viewGraph?.node(at: sourceIdentity) else {
    return activeKey == nil ? nil : 0
  }

  let slotOrdinal = navigationDestinationActivationStateSlot(modifierOrdinal)
  var state = withPersistentDormantStateSlot {
    ownerNode.stateSlot(
      ordinal: slotOrdinal,
      seed: NavigationDestinationActivationState.inactive
    )
  }

  guard let activeKey else {
    state.activeKey = nil
    state.activeOrdinal = -1
    withPersistentDormantStateSlot {
      ownerNode.setStateSlotSilently(
        ordinal: slotOrdinal,
        value: state
      )
    }
    return nil
  }

  if state.activeKey == activeKey, state.bindingSourceID == bindingSourceID {
    return state.activeOrdinal
  }

  state.activeKey = activeKey
  state.bindingSourceID = bindingSourceID
  state.activeOrdinal = state.nextOrdinal
  state.nextOrdinal += 1
  withPersistentDormantStateSlot {
    ownerNode.setStateSlotSilently(
      ordinal: slotOrdinal,
      value: state
    )
  }
  return state.activeOrdinal
}

private func navigationDestinationActivationStateSlot(_ modifierOrdinal: Int) -> Int {
  StateSlotOrdinals.navigationDestinationActivation(modifierOrdinal)
}

private func scopeDepth(
  of identity: Identity,
  in scopePath: [Identity]
) -> Int {
  scopePath.firstIndex(of: identity) ?? -1
}

import Synchronization

/// Sizing policies for content that is authored during resolve but realized
/// only after layout has concrete geometry.
package enum LayoutDependentContentSizingPolicy: Equatable, Sendable {
  case fillsProposal(unspecifiedIdeal: CellSize)

  package func measuredSize(for proposal: ProposedSize) -> CellSize {
    switch self {
    case .fillsProposal(let unspecifiedIdeal):
      return CellSize(
        width: measuredDimension(proposal.width, ideal: unspecifiedIdeal.width),
        height: measuredDimension(proposal.height, ideal: unspecifiedIdeal.height)
      )
    }
  }

  private func measuredDimension(
    _ dimension: ProposedDimension,
    ideal: Int
  ) -> Int {
    switch dimension {
    case .finite(let value):
      return max(0, value)
    case .unspecified, .infinity:
      return max(0, ideal)
    }
  }
}

/// The geometry available when layout realizes a layout-realized content boundary.
package struct LayoutRealizationContext: Equatable, Sendable {
  package var boundaryIdentity: Identity
  package var proposal: ProposedSize
  package var bounds: CellRect
  package var safeAreaInsets: EdgeInsets
  package var cellPixelMetrics: CellPixelMetrics
  package var pointerInputCapabilities: PointerInputCapabilities
  package var placedFrameTable: PlacedFrameTable

  package init(
    boundaryIdentity: Identity,
    proposal: ProposedSize,
    bounds: CellRect,
    safeAreaInsets: EdgeInsets,
    cellPixelMetrics: CellPixelMetrics,
    pointerInputCapabilities: PointerInputCapabilities,
    placedFrameTable: PlacedFrameTable = .init()
  ) {
    self.boundaryIdentity = boundaryIdentity
    self.proposal = proposal
    self.bounds = bounds
    self.safeAreaInsets = safeAreaInsets
    self.cellPixelMetrics = cellPixelMetrics
    self.pointerInputCapabilities = pointerInputCapabilities
    self.placedFrameTable = placedFrameTable
  }
}

package struct LayoutDependentContentSignature: Equatable, Sendable {
  package var boundaryIdentity: Identity
  package var proposal: ProposedSize
  package var bounds: CellRect
  package var safeAreaInsets: EdgeInsets
  package var cellPixelMetrics: CellPixelMetrics
  package var pointerInputCapabilities: PointerInputCapabilities
  package var placedFrameTable: PlacedFrameTable

  package init(_ context: LayoutRealizationContext) {
    boundaryIdentity = context.boundaryIdentity
    proposal = context.proposal
    bounds = context.bounds
    safeAreaInsets = context.safeAreaInsets
    cellPixelMetrics = context.cellPixelMetrics
    pointerInputCapabilities = context.pointerInputCapabilities
    placedFrameTable = context.placedFrameTable
  }
}

package struct LayoutDependentContentRealization: Sendable {
  package var signature: LayoutDependentContentSignature
  package var children: [ResolvedNode]

  package init(
    signature: LayoutDependentContentSignature,
    children: [ResolvedNode]
  ) {
    self.signature = signature
    self.children = children
  }
}

package protocol LayoutDependentContentRealizer: AnyObject {
  func realize(in context: LayoutRealizationContext) -> [ResolvedNode]
}

/// The Sendable name of a registered layout-dependent realizer.
package struct LayoutDependentContentToken: Hashable, Sendable {
  package var rawValue: UInt64
}

/// Tokens whose handles died, waiting for the head to drop their realizers.
///
/// A handle can die on any isolation (the last copy of a resolved tree), so
/// it records its token here, under a lock; the table drains the queue on the
/// head.
package final class LayoutDependentContentRetirements: Sendable {
  private let tokens = Mutex<[LayoutDependentContentToken]>([])

  package init() {}

  fileprivate func retire(_ token: LayoutDependentContentToken) {
    tokens.withLock { $0.append(token) }
  }

  fileprivate func drain() -> [LayoutDependentContentToken] {
    tokens.withLock { pending in
      defer { pending.removeAll() }
      return pending
    }
  }
}

/// A handle to authored content that is realized once concrete geometry is
/// known.
///
/// The handle carries only a token. The realizer, which evaluates authored
/// closures against the live graph, lives in the head-side
/// ``LayoutDependentContentTable`` that registered it. A layout pass that
/// needs the content records a ``LayoutDependentContentRealizationRequest``
/// carrying this handle, and the head resolves the token and realizes it
/// between passes. The realizer is dropped from the table when the last copy
/// of the handle dies.
package final class LayoutDependentContentHandle: Sendable {
  package let token: LayoutDependentContentToken
  private let retirements: LayoutDependentContentRetirements

  fileprivate init(
    token: LayoutDependentContentToken,
    retirements: LayoutDependentContentRetirements
  ) {
    self.token = token
    self.retirements = retirements
  }

  deinit {
    retirements.retire(token)
  }
}

/// The head-side owner of layout-dependent realizers, keyed by token.
///
/// One table belongs to the graph (or scratch scope) that runs the head
/// phase. Entries die with their handles.
package final class LayoutDependentContentTable {
  private var realizers: [LayoutDependentContentToken: any LayoutDependentContentRealizer] = [:]
  private var nextToken: UInt64 = 0
  private let retirements = LayoutDependentContentRetirements()

  nonisolated package init() {}

  package var registeredCount: Int {
    drainRetirements()
    return realizers.count
  }

  package func register(
    _ realizer: any LayoutDependentContentRealizer
  ) -> LayoutDependentContentHandle {
    drainRetirements()
    nextToken += 1
    let token = LayoutDependentContentToken(rawValue: nextToken)
    realizers[token] = realizer
    return LayoutDependentContentHandle(token: token, retirements: retirements)
  }

  package func realize(
    _ handle: LayoutDependentContentHandle,
    in context: LayoutRealizationContext
  ) -> [ResolvedNode] {
    guard let realizer = realizers[handle.token] else {
      return []
    }
    return realizer.realize(in: context)
  }

  private func drainRetirements() {
    for token in retirements.drain() {
      realizers[token] = nil
    }
  }
}

@available(*, unavailable)
extension LayoutDependentContentTable: Sendable {}

package struct LayoutRealizedContentBoundary: Sendable {
  package var identity: Identity
  package var sizingPolicy: LayoutDependentContentSizingPolicy
  package var safeAreaInsets: EdgeInsets
  package var cellPixelMetrics: CellPixelMetrics
  package var pointerInputCapabilities: PointerInputCapabilities
  package var debugName: String
  package var handle: LayoutDependentContentHandle

  package init(
    identity: Identity,
    sizingPolicy: LayoutDependentContentSizingPolicy,
    safeAreaInsets: EdgeInsets,
    cellPixelMetrics: CellPixelMetrics,
    pointerInputCapabilities: PointerInputCapabilities,
    debugName: String,
    handle: LayoutDependentContentHandle
  ) {
    self.identity = identity
    self.sizingPolicy = sizingPolicy
    self.safeAreaInsets = safeAreaInsets
    self.cellPixelMetrics = cellPixelMetrics
    self.pointerInputCapabilities = pointerInputCapabilities
    self.debugName = debugName
    self.handle = handle
  }

  package var equivalenceSignature: String {
    "\(identity.path)#\(debugName)#\(sizingPolicy)"
  }
}

/// A single resolved node can stand for multiple nested modifiers. Keep
/// observation points in that same order so commit can read their values
/// without running an authored transform again after the frame has closed.
enum PreferenceOperation: Sendable {
  case local(ObjectIdentifier, ConfinedValue<(inout ResolvedNode) -> Void>)
  case edit(outputs: Set<ObjectIdentifier>, ConfinedValue<(inout ResolvedNode) -> Void>)
  case observe(PreferenceObservationKey, PreferenceValues)
}

extension ResolvedNode {
  /// A local write or transform depends only on its own key. An unrelated
  /// reader must not cause another evaluation of the author's closure.
  package mutating func applyPreferenceOperation<Key: PreferenceKey>(
    for key: Key.Type,
    _ operation: @escaping (inout ResolvedNode) -> Void
  ) {
    operation(&self)
    guard customLayoutFallbackSummary.layoutRealizedContentCount > 0 else { return }
    preferenceOperations.append(.local(ObjectIdentifier(key), ConfinedValue(operation)))
  }

  /// Apply an edit at its authored position. A host can also produce keys
  /// other than those carried by the changed child (e.g. a title makes a
  /// toolbar item). Propagate those keys through the rest of the fold.
  package mutating func applyPreferenceOperation(
    producing outputs: Set<ObjectIdentifier> = [],
    _ operation: @escaping (inout ResolvedNode) -> Void
  ) {
    operation(&self)
    recordPreferenceOperation(producing: outputs, operation)
  }

  /// Use when the eager operation also has a resolve-only effect, such as
  /// reporting newly discovered diagnostics. Replay only the pure fold.
  package mutating func recordPreferenceOperation(
    producing outputs: Set<ObjectIdentifier> = [],
    _ operation: @escaping (inout ResolvedNode) -> Void
  ) {
    guard customLayoutFallbackSummary.layoutRealizedContentCount > 0 else { return }
    preferenceOperations.append(.edit(outputs: outputs, ConfinedValue(operation)))
  }

  package mutating func recordPreferenceObservation(_ key: PreferenceObservationKey) {
    preferenceOperations.append(.observe(key, observationValue(for: key)))
  }

  private func observationValue(for key: PreferenceObservationKey) -> PreferenceValues {
    PreferenceValues().replacingEntries(for: [key.suffix.preferenceKeyID], from: preferenceValues)
  }

  package func applyingLayoutDependentRealizations(
    _ realizations: [Identity: [ResolvedNode]]
  ) -> ResolvedNode {
    rewritingLayoutRealizations(using: realizations) ?? self
  }

  /// Freeze the already reconciled tree for layout on a worker. Looking up
  /// the raw reader output here would undo consuming hosts and re-evaluate
  /// authored transforms merely to check offload eligibility.
  package func layoutRealizationWorkerSnapshot() -> ResolvedNode? {
    rewritingLayoutRealizations(using: nil)
  }

  /// Descend into the selected children, then rebuild only changed paths.
  /// An outer reader's result can still contain the previous children of an
  /// inner reader that realized later in the same layout pass.
  private func rewritingLayoutRealizations(
    using realizations: [Identity: [ResolvedNode]]?
  ) -> ResolvedNode? {
    // The summary also counts indexed worker children. Zero rules out a
    // rewrite, but a positive count still requires checking ordinary children.
    guard customLayoutFallbackSummary.layoutRealizedContentCount > 0 else { return nil }

    struct Frame {
      var children: [ResolvedNode]
      var nextIndex = 0
      var changed = false
      var workerBoundary = false
      var keys: Set<ObjectIdentifier> = []
    }

    func start(_ node: ResolvedNode) -> Frame {
      guard node.layoutRealizedContent != nil else { return Frame(children: node.children) }
      guard let realizations else {
        // Freeze only single-child boundaries. Ineligible boundaries
        // can still contain descendants which are eligible.
        let eligible = node.children.count == 1
        return Frame(children: node.children, changed: eligible, workerBoundary: eligible)
      }
      let realized = realizations[node.identity] ?? []
      return Frame(
        children: realized, changed: true,
        keys: Self.preferenceKeys(of: node.children).union(Self.preferenceKeys(of: realized)))
    }

    func finish(_ node: ResolvedNode, _ frame: inout Frame) -> ResolvedNode {
      var copy = node
      if realizations == nil {
        if frame.workerBoundary, let boundary = node.layoutRealizedContent {
          copy.layoutRealizedContent = nil
          copy.layoutBehavior = boundary.sizingPolicy.workerSnapshotLayoutBehavior
        }
        copy.children = frame.children
        copy.preferenceValues = node.preferenceValues
      } else {
        frame.keys = copy.replaceChildren(frame.children, refoldingPreferenceKeys: frame.keys)
      }
      return copy
    }

    // Keep the node itself in its parent's array. Only the first changed
    // child of each parent needs to copy that array.
    var parents: [Frame] = []
    var frame = start(self)
    while true {
      if frame.nextIndex < frame.children.count {
        let index = frame.nextIndex
        frame.nextIndex += 1
        guard frame.children[index].customLayoutFallbackSummary.layoutRealizedContentCount > 0
        else { continue }
        parents.append(frame)
        frame = start(frame.children[index])
        continue
      }
      guard var parent = parents.popLast() else {
        return frame.changed ? finish(self, &frame) : nil
      }
      if frame.changed {
        let index = parent.nextIndex - 1
        parent.children[index] = finish(parent.children[index], &frame)
        parent.changed = true
        if realizations != nil { parent.keys.formUnion(frame.keys) }
      }
      frame = parent
    }
  }

  /// Start each affected key from the new child fold, including the default
  /// when its last writer left. Replay local operations from the inside out.
  /// Keep declarations for unrelated keys that no changed child carried.
  @discardableResult
  package mutating func replaceChildren(
    _ newChildren: [ResolvedNode],
    refoldingPreferenceKeys refoldedKeys: Set<ObjectIdentifier>
  ) -> Set<ObjectIdentifier> {
    let resolvedPreferences = preferenceValues
    children = newChildren
    var keys = refoldedKeys
    for index in preferenceOperations.indices {
      switch preferenceOperations[index] {
      case .local(let key, let apply):
        if keys.contains(key), let operation = apply.value() { operation(&self) }
      case .edit(let outputs, let apply):
        if let operation = apply.value() { operation(&self) }
        keys.formUnion(outputs)
      case .observe(let key, _):
        // A local declaration outside the changed fold retains the value
        // captured here, including when another write follows this observer.
        if keys.contains(key.suffix.preferenceKeyID) {
          preferenceOperations[index] = .observe(key, observationValue(for: key))
        }
      }
    }
    preferenceValues = resolvedPreferences.replacingEntries(for: keys, from: preferenceValues)
    return keys
  }

  private static func preferenceKeys(of nodes: [ResolvedNode]) -> Set<ObjectIdentifier> {
    nodes.reduce(into: Set<ObjectIdentifier>()) { $0.formUnion($1.preferenceValues.keyIdentifiers) }
  }

}

extension LayoutDependentContentSizingPolicy {
  fileprivate var workerSnapshotLayoutBehavior: LayoutBehavior {
    switch self {
    case .fillsProposal(let unspecifiedIdeal):
      return .flexibleFrame(
        minWidth: nil,
        idealWidth: .finite(unspecifiedIdeal.width),
        maxWidth: .infinity,
        minHeight: nil,
        idealHeight: .finite(unspecifiedIdeal.height),
        maxHeight: .infinity,
        alignment: .topLeading
      )
    }
  }
}

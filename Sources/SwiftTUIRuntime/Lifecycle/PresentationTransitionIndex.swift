import SwiftTUICore

/// A detached entry owns changes to its own presence. Its placement wrappers,
/// action rows and descendants are never implicit transition targets. Resolve
/// marks the actual sized panel, backdrop and single authored content root.
/// A notification row is an independent lifetime inside a shared stack.
struct PresentationTransitionIndex: Sendable {
  struct Target: Sendable {
    var owner: Identity
    var role: PresentationTransitionRole
  }

  private var boundaries: Set<Identity> = []
  private var owners: Set<Identity> = []
  private var panels: Set<Identity> = []
  private var targets: [Identity: Target] = [:]
  private var readers: [Identity: Identity] = [:]
  /// Toast declarations share a single overlay. Their traversal order is the
  /// stack's layout order, with the newest notice at the bottom.
  private(set) var toastRows: [Identity] = []
  var toastOffsets: [Identity: CellPoint] = [:]

  mutating func record(_ node: ResolvedNode, parents: [Identity: Identity]) {
    if node.structuralEdgeRole == .detachedOverlayEntry || node.declarationOwnerEdge != nil {
      boundaries.insert(node.identity)
      owners.insert(node.identity)
      if let source = node.declarationOwnerEdge {
        readers[node.identity] = source.triggerIdentity ?? source.sourceIdentity
        if case .toast = source.token { toastRows.append(node.identity) }
      }
    }
    if node.structuralEdgeRole == .detachedOverlayHost
      || (node.structuralEdgeRole == .stackingContext && node.kind == .view(.overlayStack))
    {
      boundaries.insert(node.identity)
    }
    guard let role = node.presentationTransitionRole,
      let owner = owner(of: node.identity, parents: parents)
    else { return }
    targets[node.identity] = Target(owner: owner, role: role)
    if role == .panel { panels.insert(owner) }
  }

  func isBoundary(_ identity: Identity) -> Bool { boundaries.contains(identity) }

  func owner(of identity: Identity, parents: [Identity: Identity]) -> Identity? {
    guard !owners.isEmpty else { return nil }
    var current: Identity? = identity
    while let node = current {
      if owners.contains(node) { return node }
      current = parents[node]
    }
    return nil
  }

  func selectedTarget(_ identity: Identity) -> Target? {
    guard let target = targets[identity],
      target.role != .content || !panels.contains(target.owner)
    else { return nil }
    return target
  }

  func reader(of owner: Identity) -> Identity? { readers[owner] }
}

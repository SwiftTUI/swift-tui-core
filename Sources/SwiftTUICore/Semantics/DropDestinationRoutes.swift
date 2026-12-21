/// Committed drop targets in paint order. A destination can be a plain view,
/// and its descendants may have synthetic or explicitly re-rooted identities.
package struct DropDestinationRoutes: Equatable, Sendable {
  struct Target: Equatable, Sendable {
    var path: [Identity]
    var bounds: CellRect
    var contentShapes: [Path]
    var allowsHitTesting: Bool

    func contains(_ point: Point) -> Bool {
      allowsHitTesting && bounds.contains(point) && contentShapes.allSatisfy { $0.contains(point) }
    }
  }

  var targets: [Target] = []
  var pathsByFocus: [Identity: [Identity]] = [:]

  /// A sheet may be structurally nested under a background destination.
  /// Neither a miss nor a refusal in the sheet may escape to the presenter.
  mutating func restrictToModal(_ members: Set<Identity>) {
    targets.removeAll { target in
      guard let destination = target.path.last else { return true }
      return !members.contains(destination)
    }
    for index in targets.indices {
      targets[index].path.removeAll { !members.contains($0) }
    }
    pathsByFocus = pathsByFocus.compactMapValues {
      let path = $0.filter(members.contains)
      return path.isEmpty ? nil : path
    }
  }

  package func path(at point: Point, startingAt offset: Int = 0) -> [Identity] {
    targets.dropFirst(offset).last { $0.contains(point) }?.path ?? []
  }

  package func path(for focus: Identity?) -> [Identity] {
    focus.flatMap { pathsByFocus[$0] } ?? []
  }

  /// A location-free event can pick a destination without focus only when
  /// every visible destination is on the same outer-to-inner path.
  package var unambiguousPath: [Identity] {
    guard let deepest = targets.max(by: { $0.path.count < $1.path.count })?.path,
      targets.allSatisfy({ deepest.starts(with: $0.path) })
    else { return [] }
    return deepest
  }
}

/// Most destinations use their placed node's identity. A transparent Group
/// can share one handler across several children, and several modifiers can
/// share one placed node. Store the explicit outer-to-inner path only there.
private enum DropDestinationOwnersKey {}

extension LayoutMetadata {
  package var dropDestinationOwners: [Identity]? {
    layoutValue(for: ObjectIdentifier(DropDestinationOwnersKey.self))
  }

  package mutating func setDropDestinationOwners(_ owners: [Identity]) {
    self = settingLayoutValue(
      owners, for: ObjectIdentifier(DropDestinationOwnersKey.self),
      debugName: "drop-destination-owners",
      debugValue: owners.map(\.path).joined(separator: "|"))
  }
}

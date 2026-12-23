@MainActor
package struct RuntimeRegistrationNodeFingerprint: Equatable, Sendable {
  package var viewNodeID: ViewNodeID
  package var subtreeRoot: Identity
  package var resolvedIdentity: ResolvedIdentity
  package var mutationGeneration: UInt64
}

package struct RuntimeRegistrationGraphFingerprint: Equatable, Sendable {
  package var entriesByNodeID: [ViewNodeID: RuntimeRegistrationNodeFingerprint]

  package init(
    entriesByNodeID: [ViewNodeID: RuntimeRegistrationNodeFingerprint] = [:]
  ) {
    self.entriesByNodeID = entriesByNodeID
  }
}

package struct RuntimeRegistrationPublicationDelta: Equatable, Sendable {
  package var removalRoots: [Identity]
  package var restorationRoots: [Identity]

  package var isEmpty: Bool {
    removalRoots.isEmpty && restorationRoots.isEmpty
  }
}

extension RuntimeRegistrationGraphFingerprint {
  package func publicationDelta(
    to current: RuntimeRegistrationGraphFingerprint
  ) -> RuntimeRegistrationPublicationDelta {
    var removalRoots: Set<Identity> = []
    var restorationRoots: Set<Identity> = []
    let allNodeIDs = Set(entriesByNodeID.keys).union(current.entriesByNodeID.keys)

    for nodeID in allNodeIDs {
      let previousEntry = entriesByNodeID[nodeID]
      let currentEntry = current.entriesByNodeID[nodeID]
      guard previousEntry != currentEntry else {
        continue
      }
      if let previousEntry {
        removalRoots.insert(previousEntry.subtreeRoot)
        removalRoots.insert(previousEntry.resolvedIdentity.rawValue)
      }
      if let currentEntry {
        removalRoots.insert(currentEntry.subtreeRoot)
        removalRoots.insert(currentEntry.resolvedIdentity.rawValue)
        restorationRoots.insert(currentEntry.subtreeRoot)
        restorationRoots.insert(currentEntry.resolvedIdentity.rawValue)
      }
    }

    return RuntimeRegistrationPublicationDelta(
      removalRoots: coalescedSubtreeRoots(removalRoots),
      restorationRoots: coalescedSubtreeRoots(restorationRoots)
    )
  }
}

private func coalescedSubtreeRoots(
  _ identities: Set<Identity>
) -> [Identity] {
  let sortedIdentities = identities.sorted { lhs, rhs in
    if lhs.typedComponents.count != rhs.typedComponents.count {
      return lhs.typedComponents.count < rhs.typedComponents.count
    }
    return lhs < rhs
  }
  // Processing shallower identities first means an accepted root can never
  // be displaced by a later ancestor. Keep the same publication order while
  // sharing prefixes across the many sibling registrations of a large menu.
  var roots = RuntimeRegistrationSubtreeRoots([])
  for identity in sortedIdentities where !roots.covers(identity) {
    roots.append(identity)
  }
  return roots.identities
}

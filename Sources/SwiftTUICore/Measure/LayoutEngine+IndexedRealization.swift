// Layout's only access to indexed elements.
//
// Layout runs on values: an element the frame head has not realized yet is
// not realized here. The read records a realization request on the pass
// context and answers `nil`; the caller continues on a placeholder (or skips
// the element), and the incomplete pass is discarded and run again once the
// head has realized the requested elements.

extension IndexedChildSource {
  /// The element as one node, or `nil` after recording a request for it.
  package func layoutChild(
    at index: Int,
    passContext: LayoutPassContext?
  ) -> ResolvedNode? {
    if let child = availableChild(at: index) {
      return child
    }
    recordRealizationRequest(at: index, kind: .child, passContext: passContext)
    return nil
  }

  /// The element's stack cells, or `nil` after recording a request for them.
  package func layoutChildElements(
    at index: Int,
    passContext: LayoutPassContext?
  ) -> [ResolvedNode]? {
    if let elements = availableChildElements(at: index) {
      return elements
    }
    recordRealizationRequest(at: index, kind: .elements, passContext: passContext)
    return nil
  }

  private func recordRealizationRequest(
    at index: Int,
    kind: IndexedChildRealizationKind,
    passContext: LayoutPassContext?
  ) {
    guard let realizer = indexedChildRealizer else {
      return
    }
    passContext?.recordIndexedChildRealizationRequest(
      IndexedChildRealizationRequest(
        realizer: realizer,
        sourceIdentity: identityRoot,
        index: index,
        kind: kind
      )
    )
  }
}

extension LayoutEngine {
  /// Stores a product in the cross-frame measurement cache unless this pass
  /// has requested realizations: from then on a product may contain
  /// placeholders, and the cache would serve it to the rerun under the same
  /// resolved inputs. Products finished before the first request cannot
  /// depend on a placeholder and are stored as usual.
  func storeInMeasurementCache(
    _ measured: MeasuredNode,
    for node: ResolvedNode,
    passContext: LayoutPassContext?
  ) {
    guard let cache, passContext?.hasRealizationRequests != true else {
      return
    }
    cache.store(measured, for: node)
  }

  /// The product of a node whose content the frame head has not realized:
  /// an empty, estimate-derived size, so neither it nor any ancestor enters
  /// the measurement cache. The pass that produced it is discarded.
  func realizationPlaceholderMeasurement(
    for node: ResolvedNode,
    proposal: ProposedSize
  ) -> MeasuredNode {
    MeasuredNode(
      viewNodeID: node.viewNodeID,
      identity: node.identity,
      proposal: proposal,
      measuredSize: .zero,
      childMeasurements: [],
      containerAllocationSnapshot: nil,
      isEstimateDerived: true
    )
  }
}

extension LayoutPassContext {
  /// The most passes a frame runs to realize what its layout requests
  /// before it accepts a pass built on placeholders. Every rerun realizes at
  /// least one requested element or boundary; the bound only stops geometry
  /// that keeps changing what a layout-dependent boundary is realized at.
  package static let realizationPassLimit = 32

  /// How many reruns realize layout-dependent content one boundary per pass
  /// before the remaining requests of a pass are realized together.
  package static let sequentialLayoutRealizationPasses = 8
}

extension LayoutEngine {
  /// Measures and places `resolved` outside the frame tail — a main-actor
  /// caller that owns its graph (transition snapshots, tests) — running the
  /// same request/fulfill loop as the tail: each pass that requests
  /// head-realized content is discarded, the content is realized here, and
  /// the pass runs again on the same, reset, context. Pass the session's
  /// `confinedValues` when the tree holds lazy indexed sources: the session
  /// can run on any thread, so no thread-local lookup reliably finds it.
  package func measureAndPlaceRealizing(
    _ resolved: ResolvedNode,
    proposal: ProposedSize,
    origin: CellPoint = .zero,
    passContext: LayoutPassContext = LayoutPassContext(),
    contentTable: LayoutDependentContentTable? = nil,
    confinedValues: ConfinedValueTable? = nil
  ) -> (measured: MeasuredNode, placed: PlacedNode) {
    let baseline = passContext.realizationBaseline
    for pass in 0...LayoutPassContext.realizationPassLimit {
      let isLastPass = pass == LayoutPassContext.realizationPassLimit
      if isLastPass {
        passContext.measurePastRealizationRequests()
      }
      let measured = measure(resolved, proposal: proposal, passContext: passContext)
      if isLastPass || !passContext.hasRealizationRequests {
        let placed = place(resolved, measured: measured, origin: origin, passContext: passContext)
        if isLastPass || !passContext.hasRealizationRequests {
          return (measured, placed)
        }
      }
      let realizations = passContext.realizationRequests.fulfill(
        using: contentTable,
        confinedValues: confinedValues
      )
      passContext.prepareForRealizationRerun(
        fulfilled: realizations,
        restoring: baseline
      )
    }
    preconditionFailure("the last realization pass always returns")
  }
}

extension LayoutEngine {
  /// `measure` for a main-actor caller outside the frame tail, realizing
  /// whatever head-realized content the passes request (see
  /// ``measureAndPlaceRealizing(_:proposal:origin:passContext:)``).
  package func measureRealizing(
    _ resolved: ResolvedNode,
    proposal: ProposedSize = .unspecified,
    passContext: LayoutPassContext = LayoutPassContext(),
    grade: MeasurementGrade? = nil,
    contentTable: LayoutDependentContentTable? = nil,
    confinedValues: ConfinedValueTable? = nil
  ) -> MeasuredNode {
    let baseline = passContext.realizationBaseline
    for _ in 0..<LayoutPassContext.realizationPassLimit {
      let measured = measure(resolved, proposal: proposal, passContext: passContext, grade: grade)
      guard passContext.hasRealizationRequests else {
        return measured
      }
      let realizations = passContext.realizationRequests.fulfill(
        using: contentTable,
        confinedValues: confinedValues
      )
      passContext.prepareForRealizationRerun(
        fulfilled: realizations,
        restoring: baseline
      )
    }
    passContext.measurePastRealizationRequests()
    return measure(resolved, proposal: proposal, passContext: passContext, grade: grade)
  }
}

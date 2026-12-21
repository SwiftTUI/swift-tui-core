/// Sparse marker on the bounded panel, distinct from the full-size placement host.
package struct PresentationInputBoundary: Sendable {
  package let isPassive: Bool
  package let outsideDismissal: OverlayEntryKey?

  package init(isPassive: Bool, outsideDismissal: OverlayEntryKey?) {
    self.isPassive = isPassive
    self.outsideDismissal = outsideDismissal
  }
}

private enum PointingTipKey {}

extension LayoutMetadata {
  /// A read-only tip retains its usual Dismiss action while it is visible.
  /// The placement pass can temporarily hide it without ending the activation.
  package var pointingTip: PortalEntryID? {
    layoutValue(for: ObjectIdentifier(PointingTipKey.self))
  }

  package func trackingPointingTip(_ id: PortalEntryID) -> Self {
    settingLayoutValue(
      id, for: ObjectIdentifier(PointingTipKey.self),
      debugName: "pointing-tip", debugValue: id.description)
  }

  package var presentationInput: PresentationInputBoundary? {
    layoutValue(for: ObjectIdentifier(PresentationInputBoundary.self))
  }

  package mutating func setPresentationInput(_ input: PresentationInputBoundary) {
    self = settingLayoutValue(
      input, for: ObjectIdentifier(PresentationInputBoundary.self),
      debugName: "presentation-input",
      debugValue: input.isPassive ? "passive" : input.outsideDismissal?.description ?? "panel")
  }
}

/// The first eligible routes in paint order at a point inside this panel.
/// Route offsets work across re-rooted IDs and high-priority background gestures.
package struct PresentationHitBoundary: Equatable, Sendable {
  package let rect: CellRect
  package let firstHitOrder: Int
  package let firstScrollIndex: Int
  package let firstDropIndex: Int
  package let outsideDismissal: OverlayEntryKey?
}

extension SemanticSnapshot {
  package func presentationBoundary(at point: Point) -> PresentationHitBoundary? {
    presentationBoundaries.last { $0.rect.contains(point) }
  }

  package func outsideDismissal(at location: PointerLocation) -> OverlayEntryKey? {
    for boundary in presentationBoundaries.reversed() {
      if boundary.rect.contains(location.location) { break }
      guard let dismissal = boundary.outsideDismissal else { continue }
      // A nested menu can extend outside the panel that opened it.
      if interactionRegions.contains(where: {
        $0.hitTestOrder >= boundary.firstHitOrder && $0.contains(location)
      }) {
        break
      }
      return dismissal
    }
    return nil
  }
}

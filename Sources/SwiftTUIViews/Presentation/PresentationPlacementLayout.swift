import SwiftTUICore

/// The portal proposes the scene viewport. Only placement depends on the
/// source, which has already been placed in the same pass. Keep the default
/// nil placement reuse signature so a moving source is read on every pass.
struct PresentationPlacementLayout: Layout {
  let layout: PresentationLayout
  let source: Identity
  var passive = false

  func sizeThatFits(
    proposal: ProposedViewSize, subviews _: LayoutSubviews, cache _: inout Void
  ) -> LayoutSize {
    func extent(_ dimension: ProposedDimension) -> Int {
      if case .finite(let value) = dimension { return max(0, value) }
      return 10
    }
    return .init(width: extent(proposal.width), height: extent(proposal.height))
  }

  func placeSubviews(
    in bounds: LayoutRect, proposal _: ProposedViewSize,
    subviews: LayoutSubviews, cache _: inout Void
  ) {
    guard let surface = subviews.first else { return }
    // An unplaced child would be centered by the layout engine. Give a
    // temporarily hidden hint an explicit empty clip, preserving its state.
    let frame = placement(of: surface, in: bounds) ?? .zero
    surface.place(
      at: frame.origin, proposal: .init(width: frame.size.width, height: frame.size.height),
      exactSize: frame.size)
  }

  private func placement(of surface: LayoutSubview, in bounds: CellRect) -> CellRect? {
    guard !bounds.isEmpty else { return nil }
    func measure(
      _ width: PresentationLayout.Length, _ height: PresentationLayout.Length,
      within size: CellSize, pins: Edge.Set = []
    ) -> CellSize {
      let w =
        pins.contains(.horizontal)
        ? size.width
        : width.resolve(available: size.width, ideal: surface.sizeThatFits(.unspecified).width)
      let h =
        pins.contains(.vertical)
        ? size.height
        : height.resolve(
          available: size.height, ideal: surface.sizeThatFits(.init(width: w, height: nil)).height)
      return .init(width: w, height: h)
    }
    switch layout {
    case .container(let region, let pins, let alignment, let inset, let width, let height):
      let requested = PopoverAttachmentAnchor.rect(region).attachmentRect(in: bounds)
      let visible = bounds.intersection(requested)
      if visible == nil && passive { return nil }
      let container = visible ?? bounds
      let x = AxisSpace(
        length: container.size.width, start: pins.contains(.leading),
        end: pins.contains(.trailing), inset: inset)
      let y = AxisSpace(
        length: container.size.height, start: pins.contains(.top),
        end: pins.contains(.bottom), inset: inset)
      let size = measure(
        width, height, within: .init(width: x.available, height: y.available), pins: pins)
      let spare = ViewDimensions(width: x.available - size.width, height: y.available - size.height)
      return CellRect(
        origin: .init(
          x: container.origin.x + x.offset(spare.width, aligned: spare[alignment.horizontal]),
          y: container.origin.y + y.offset(spare.height, aligned: spare[alignment.vertical])),
        size: size)
    case .besideSource(let edge, let anchor, let gap, let width, let height):
      let size = measure(width, height, within: bounds.size)
      let origin = presentationSourceOrigin(
        for: size, source: surface.visibleSource(for: source, in: bounds), anchor: anchor,
        in: bounds, preferredEdge: edge, gap: gap, passive: passive)
      return origin.map { .init(origin: $0, size: size) }
    }
  }
}

private struct AxisSpace {
  let available: Int
  let start: Bool
  let end: Bool
  let margin: Int

  init(length: Int, start: Bool, end: Bool, inset: Int) {
    self.start = start
    self.end = end
    let freeEdges = (start ? 0 : 1) + (end ? 0 : 1)
    margin = freeEdges == 0 ? 0 : min(max(0, inset), (length - 1) / freeEdges)
    available = length - margin * freeEdges
  }

  func offset(_ spare: Int, aligned: @autoclosure () -> Int) -> Int {
    if start { return 0 }
    if end { return margin + spare }
    return margin + min(spare, max(0, aligned()))
  }
}

/// Shared with the specialized popover host. A nil preferred edge retains
/// the original automatic order for popovers.
func presentationSourceOrigin(
  for size: CellSize, source: (frame: CellRect, visible: CellRect)?,
  anchor: PopoverAttachmentAnchor,
  in bounds: CellRect, preferredEdge: Edge?, gap: Int, passive: Bool
) -> CellPoint? {
  let fallback: CellPoint? =
    passive
    ? nil
    : .init(
      x: bounds.origin.x + max(0, (bounds.size.width - size.width) / 2),
      y: bounds.origin.y + max(0, (bounds.size.height - size.height) / 2))
  guard let source else { return fallback }
  let visible = source.visible
  let target = anchor.attachmentRect(in: source.frame)
  let attachment: CellRect
  switch anchor {
  case .point:
    // Unit points include both far edges of the source.
    guard (visible.origin.x...visible.maxX).contains(target.origin.x),
      (visible.origin.y...visible.maxY).contains(target.origin.y)
    else { return fallback }
    attachment = target
  case .rect:
    guard let clipped = target.intersection(visible) else { return fallback }
    attachment = clipped
  }

  func centered(_ origin: Int, _ length: Int, _ extent: Int, _ available: Int) -> Int {
    // Round toward the leading edge even when the surface is wider than the source.
    let delta = length - extent
    let offset = origin + delta / 2 - (delta < 0 && delta % 2 != 0 ? 1 : 0)
    return max(0, min(available - extent, offset))
  }
  let x = attachment.origin.x - bounds.origin.x
  let y = attachment.origin.y - bounds.origin.y
  let w = attachment.size.width
  let h = attachment.size.height
  let roomX = bounds.size.width - size.width
  let roomY = bounds.size.height - size.height
  guard roomX >= 0, roomY >= 0 else { return fallback }
  let gap = max(0, gap)
  for edge in sourceEdges(preferredEdge) {
    var dx = centered(x, w, size.width, bounds.size.width)
    var dy = centered(y, h, size.height, bounds.size.height)
    switch edge {
    case .bottom:
      guard gap <= roomY - (y + h) else { continue }
      dy = y + h + gap
    case .top:
      guard gap <= y - size.height else { continue }
      dy = y - size.height - gap
    case .trailing:
      guard gap <= roomX - (x + w) else { continue }
      dx = x + w + gap
    case .leading:
      guard gap <= x - size.width else { continue }
      dx = x - size.width - gap
    }
    return .init(x: bounds.origin.x + dx, y: bounds.origin.y + dy)
  }
  return fallback
}

private func sourceEdges(_ preferred: Edge?) -> [Edge] {
  switch preferred {
  case .none: [.trailing, .bottom, .leading, .top]
  case .top: [.top, .bottom, .trailing, .leading]
  case .bottom: [.bottom, .top, .trailing, .leading]
  case .leading: [.leading, .trailing, .bottom, .top]
  case .trailing: [.trailing, .leading, .bottom, .top]
  }
}

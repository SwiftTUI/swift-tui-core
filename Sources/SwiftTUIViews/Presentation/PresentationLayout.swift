public import SwiftTUICore

/// Places a presentation relative to the scene viewport or the modified view.
///
/// The layout affects only the presented rectangle. It never reserves space
/// in the underlying scene. Changing it keeps the same presentation alive.
public enum PresentationLayout: Equatable, Sendable {
  /// A dimension of the outer surface, including its padding and border.
  public enum Length: Equatable, Sendable {
    /// Use the content's ideal length, optionally capped in cells.
    case fit(max: Int? = nil)
    /// Request a fixed number of cells. Oversize requests shrink to fit.
    case cells(Int)

    func resolve(available: Int, ideal: @autoclosure () -> Int) -> Int {
      let requested =
        switch self {
        case .fit(let limit): min(ideal(), limit ?? available)
        case .cells(let count): count
        }
      return min(available, max(1, requested))
    }
  }

  /// Fill the entire scene viewport.
  public static let fill = Self.container(pinned: .all)

  /// Place the surface inside a fractional region of the scene viewport.
  ///
  /// Each pin fixes an edge. Opposite pins force the full length on their axis,
  /// overriding any explicit length. An unpinned axis uses `alignment`. Centering
  /// leaves any odd spare cell on the trailing or bottom side. The inset applies
  /// only to free edges and shrinks to leave room for at least one cell. Width
  /// resolves before height so wrapping contributes to the measured height.
  ///
  /// A region outside the viewport hides passive feedback. Interactive content
  /// falls back to the viewport so the user can still reach its controls.
  case container(
    in: UnitRect = .bounds, pinned: Edge.Set = [], alignment: Alignment = .center,
    inset: Int = 1, width: Length = .fit(), height: Length = .fit()
  )

  /// Attach to the modified view's current rendered bounds, point or subrectangle.
  ///
  /// Put the modifier on the source itself, such as a row in a scrolling list.
  /// The default anchor follows the whole source. Pass `.point(.bottomTrailing)`
  /// to track one corner, or `.rect(...)` to target part of that row. Unit
  /// coordinates refer to the full source before viewport clipping. The layout
  /// cannot infer a caret position or a different view's frame.
  ///
  /// The edge names the side on which the surface appears. For example, `.bottom`
  /// puts it below the source. The surface slides along that edge, then tries
  /// the opposite edge, then the unused edges in trailing, bottom, leading, top
  /// order. A negative gap becomes zero. If no side fits or the anchor leaves
  /// the visible area, interactive content centers and passive hints disappear
  /// until the anchor is usable again. Neither fallback dismisses the binding.
  /// Removing the declaring view ends the presentation.
  case besideSource(
    Edge, anchor: PopoverAttachmentAnchor = .rect(.bounds), gap: Int = 1,
    width: Length = .fit(), height: Length = .fit()
  )

  @MainActor
  func diagnoseConflicts(in context: ResolveContext) {
    guard case .container(_, let pins, _, _, let width, let height) = self else { return }
    func diagnose(_ axis: String, _ length: Length) {
      guard length != .fit() else { return }
      let issue = RuntimeIssue(
        severity: .warning, code: .Argument.invalidValue, origin: .app,
        message: "Opposite presentation pins set the \(axis). The requested \(axis) is ignored.",
        reason: .init(rawValue: "presentation.\(axis)"), detail: "\(length)",
        identity: context.identity)
      if let graph = context.viewGraph {
        graph.recordFrameRuntimeIssue(issue)
      } else {
        RuntimeIssueMailbox.record(issue)
      }
    }
    if pins.contains(.horizontal) { diagnose("width", width) }
    if pins.contains(.vertical) { diagnose("height", height) }
  }
}

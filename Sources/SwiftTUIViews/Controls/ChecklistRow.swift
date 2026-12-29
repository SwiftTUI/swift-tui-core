public import SwiftTUICore

/// The state of a task, independent of its visual treatment.
public enum ChecklistStatus: String, CaseIterable, Sendable {
  case pending = "Pending"
  case running = "Running"
  case done = "Done"
  case failed = "Failed"
  case cancelled = "Cancelled"

  /// A text-presentation mark for a task. The running state uses a spinner in a live row.
  public func symbol(for tier: GlyphTier) -> Character {
    switch self {
    case .pending: tier >= .standard ? "☐" : "-"
    case .running: tier >= .standard ? "●" : "~"
    case .done: tier >= .standard ? "✓" : "+"
    case .failed: tier >= .standard ? "☒" : "x"
    case .cancelled: tier >= .standard ? "⊘" : "/"
    }
  }
}

/// A task with a one-cell status column followed by its label.
///
/// ```swift
/// ChecklistRow("Compile", status: .running)
/// OutlineGroup(jobs, children: \.children) { job in
///   Text(job.name).checklistStatus(job.status)
/// }
/// ```
///
/// The status is a separate accessible text label. Spinner ticks change
/// only the visible mark. The name and any actions on the label stay intact.
public struct ChecklistRow<Label: View>: View {
  public let status: ChecklistStatus
  private let label: Label
  @Environment(\.glyphTier) private var tier

  public init(status: ChecklistStatus, @ViewBuilder label: () -> Label) {
    self.status = status
    self.label = label()
  }

  public init(_ title: String, status: ChecklistStatus) where Label == Text {
    self.init(status: status) { Text(title) }
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 1) {
      Group {
        if status == .running {
          Spinner().spinnerStyle(
            GlyphSpinnerStyle(
              activeFrames: ChromeGlyphs.standard(for: tier).spinnerFrames,
              reducedMotionFrame: String(status.symbol(for: tier))))
        } else {
          Text(String(status.symbol(for: tier)))
        }
      }
      .frame(width: 1, height: 1)
      .accessibilityRepresentation { Text(status.rawValue) }
      label
    }
  }
}

extension View {
  /// Adds a fixed task status column to an outline, tree or ordinary row.
  public func checklistStatus(_ status: ChecklistStatus) -> some View {
    ChecklistRow(status: status) { self }
  }
}

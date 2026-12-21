import SwiftTUICore

/// Resolve-authored runtime issues collected at the committed root alongside
/// layout-authored issues.
package enum RuntimeIssuePreferenceKey: PreferenceKey {
  package static var defaultValue: [RuntimeIssue] { [] }

  package static func reduce(
    value: inout [RuntimeIssue],
    nextValue: () -> [RuntimeIssue]
  ) {
    for issue in nextValue() where !value.contains(issue) {
      value.append(issue)
    }
  }
}

extension PreferenceValues {
  /// Use the same reduction even for a first batch. Generic preference merging
  /// stores the first value as supplied, which may already contain duplicates.
  @discardableResult
  mutating func mergeRuntimeIssues(_ issues: [RuntimeIssue]) -> [RuntimeIssue] {
    guard !issues.isEmpty else { return [] }
    var accumulated = self[RuntimeIssuePreferenceKey.self]
    let start = accumulated.count
    RuntimeIssuePreferenceKey.reduce(value: &accumulated) { issues }
    guard accumulated.count > start else { return [] }
    self[RuntimeIssuePreferenceKey.self] = accumulated
    return Array(accumulated[start...])
  }
}

extension ResolvedNode {
  /// Only the initial additions are reported to the graph. A later layout
  /// rebuilds the preference without repeating that side effect.
  @MainActor @discardableResult
  mutating func mergeRuntimeIssues(_ issues: [RuntimeIssue]) -> [RuntimeIssue] {
    guard !issues.isEmpty else { return [] }
    let added = preferenceValues.mergeRuntimeIssues(issues)
    recordPreferenceOperation(producing: [ObjectIdentifier(RuntimeIssuePreferenceKey.self)]) {
      $0.preferenceValues.mergeRuntimeIssues(issues)
    }
    return added
  }
}

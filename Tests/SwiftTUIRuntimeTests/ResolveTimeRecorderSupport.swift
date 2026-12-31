@testable import SwiftTUIViews

/// Hands `value` to `record` while the view resolves, on the main actor, then
/// resolves `content`. Lets a nonisolated style body pass non-`Sendable`
/// values (its configuration, the evaluating node) to a main-actor test probe.
struct ResolveTimeRecorder<Content: View, Value>: PrimitiveView, @MainActor IterativeResolvableView
{
  let content: Content
  let value: Value
  let record: @MainActor @Sendable (Value) -> Void

  @MainActor
  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    record(value)
    return content.resolveElementsWork(in: context)
  }
}

extension View {
  /// Hands `value` to `record` on the main actor when this view resolves.
  func recordingOnResolve<Value>(
    _ value: Value,
    _ record: @escaping @MainActor @Sendable (Value) -> Void
  ) -> ResolveTimeRecorder<Self, Value> {
    ResolveTimeRecorder(content: self, value: value, record: record)
  }
}

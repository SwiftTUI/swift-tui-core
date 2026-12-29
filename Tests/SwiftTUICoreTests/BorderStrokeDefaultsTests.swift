import Testing

@testable import SwiftTUICore
@testable import SwiftTUIGraph

/// Anchors the framework's canonical border/stroke defaults so any
/// regression in the implicit `StrokeStyle()` defaults is caught
/// immediately.
///
/// An empty `StrokeStyle()` is a solid single line with square corners, as
/// SwiftUI's default stroke is. Placement belongs to the border modifier.
///
/// The default was `.rounded` until the border and stroke redesign (ruling 4,
/// 2026-09-19). The built-in controls ask for rounded corners themselves, so
/// they did not change with it.
@Test("StrokeStyle.init is a solid single line with square corners by default")
func strokeStyleInitDefaultIsSquareSingleLine() {
  let style = StrokeStyle()
  #expect(style.borderSet == .single)
  #expect(style.lineJoin == .miter)
  #expect(style.dash.isEmpty)
  #expect(style.dashPhase == 0)
}

import SwiftTUIRuntime
@_spi(Testing) import SwiftTUITestSupport
import Testing

/// A `@MainActor` view's action closures inherit the main actor: a `Button`
/// action (a plain, non-`Sendable` `() -> Void`) and a `withAnimation`
/// completion call a `@MainActor` model method synchronously, with no
/// `MainActor.assumeIsolated` hop and no `Task`.
///
/// The compile-time half of the contract is this file typechecking; the
/// runtime half is the press below reaching the model.
@MainActor
@Suite("Main-actor action isolation", .serialized)
struct MainActorActionIsolationTests {
  @Test("a @MainActor view's Button action calls a @MainActor model method synchronously")
  func buttonActionCallsMainActorModel() throws {
    let model = MainActorCounterModel()
    let harness = try RunLoopTestHarness(size: CellSize(width: 20, height: 2)) {
      MainActorCounterView(model: model)
    }
    defer { harness.shutdown() }

    #expect(harness.lines.first?.contains("count 0") == true)
    try harness.press(KeyPress(.return))
    #expect(model.count == 1)
    #expect(model.completions == 0 || model.completions == 1)
    _ = try harness.advance(by: .seconds(1))
    #expect(model.completions == 1)
    #expect(harness.lines.first?.contains("count 1") == true)
  }
}

@MainActor
private final class MainActorCounterModel {
  var count = 0
  var completions = 0

  func increment() {
    count += 1
  }

  func didComplete() {
    completions += 1
  }
}

@MainActor
private struct MainActorCounterView: @MainActor View {
  let model: MainActorCounterModel
  @State private var shown = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("count \(shown)")
      Button("Increment") {
        model.increment()
        withAnimation(.linear(duration: .milliseconds(100))) {
          shown = model.count
        } completion: {
          model.didComplete()
        }
      }
    }
  }
}

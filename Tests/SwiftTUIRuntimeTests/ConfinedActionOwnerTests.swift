import Testing

@testable import SwiftTUICore
@testable import SwiftTUIViews

/// An action that a session handed out works on the session's actor also
/// outside its task tree, and nowhere else.
@Suite struct ConfinedActionOwnerTests {
  private actor Session {
    private let registry = LiveViewGraphRegistry()
    private(set) var calls = 0

    func makeAction() -> DismissAction {
      registry.adopt(owner: self)
      return LiveViewGraphRegistry.withBound(registry) {
        DismissAction(presentation: "sheet") { self.assumeIsolated { $0.calls += 1 } }
      }
    }

    func call(_ action: DismissAction) { action() }
  }

  @Test func theOwningActorReachesAKeptAction() async {
    let session = Session()
    let action = await session.makeAction()
    await session.call(action)
    #expect(await session.calls == 1)
  }

  @Test func anotherActorDoesNot() async {
    let session = Session()
    let action = await session.makeAction()
    await Session().call(action)
    await MainActor.run { action() }
    action()
    #expect(await session.calls == 0)
  }
}

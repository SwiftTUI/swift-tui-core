import Testing

@testable import SwiftTUIGraph

@Suite("Runtime registration target identity")
struct RuntimeRegistrationTargetIdentityTests {
  @Test("a released registry cannot lend its token to a replacement")
  func releasedRegistryCannotLendTokenToReplacement() {
    var priorRegistry: ActionRegistry? = ActionRegistry()
    weak let releasedRegistry = priorRegistry
    let priorToken = priorRegistry!.registryIdentityToken
    priorRegistry = nil
    #expect(releasedRegistry == nil)

    let replacementRegistry = ActionRegistry()
    #expect(replacementRegistry.registryIdentityToken != priorToken)
  }

  private actor Minter {
    func mint(_ count: Int) -> [RuntimeRegistryIdentityToken] {
      (0..<count).map { _ in ActionRegistry().registryIdentityToken }
    }
  }

  @Test("registries created on two actors never share a token")
  func concurrentMintingIsUnique() async {
    async let first = Minter().mint(500)
    async let second = Minter().mint(500)
    let all = await (first + second).map(\.rawValue)
    #expect(Set(all).count == all.count)
  }
}

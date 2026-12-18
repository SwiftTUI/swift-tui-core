@_spi(Testing) @_spi(Launch) import SwiftTUIRuntime
@_spi(Launch) import SwiftTUITerminalHost
import Testing

struct CompanionPolicyTests {
  @Test("default companion is interactive-only and explicit policy wins")
  func companionPolicy() {
    CompanionRegistration.install { _, _ in .init(url: "test", stop: {}) }
    defer { CompanionRegistration.resetForTesting() }
    #expect(TerminalLaunch.shouldStartCompanion(configuration: .default, isInteractive: true))
    #expect(!TerminalLaunch.shouldStartCompanion(configuration: .default, isInteractive: false))
    var configuration = RuntimeConfiguration.default
    configuration.companion = .on
    #expect(TerminalLaunch.shouldStartCompanion(configuration: configuration, isInteractive: false))
    configuration.companion = .off
    #expect(!TerminalLaunch.shouldStartCompanion(configuration: configuration, isInteractive: true))
    configuration.companion = .on
    configuration.output = .json
    #expect(!TerminalLaunch.shouldStartCompanion(configuration: configuration, isInteractive: true))
    configuration.output = .tui
    configuration.web = .init()
    #expect(!TerminalLaunch.shouldStartCompanion(configuration: configuration, isInteractive: true))
  }

}

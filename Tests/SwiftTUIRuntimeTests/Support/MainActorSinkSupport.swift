@_spi(Testing) import SwiftTUITestSupport

@testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime

extension RuntimeIssueSink {
  /// A sink for a run loop that the test drives on the main actor. The sink
  /// type names no isolation, because a session can run on any actor; this one
  /// traps if an issue arrives from anywhere else.
  static func onMainActor(
    _ report: @escaping @MainActor (RuntimeIssue) -> Void
  ) -> RuntimeIssueSink {
    RuntimeIssueSink { issue in
      MainActor.assumeIsolated { report(issue) }
    }
  }
}

/// A diagnostic sink with main-actor state, for a run loop that the test
/// drives on the main actor. A frame recorded from anywhere else traps.
@MainActor
protocol MainActorFrameSink: FrameDiagnosticSink {
  func recordOnMainActor(_ sample: RuntimeFrameSample)
}

extension MainActorFrameSink {
  nonisolated func record(_ sample: RuntimeFrameSample) {
    MainActor.assumeIsolated { recordOnMainActor(sample) }
  }
}

extension StressRuntimeHarness {
  /// Runs a registered task as the run of the harness's session would.
  func run(_ registration: TaskRegistration) async {
    await LiveViewGraphRegistry.withSession(
      runLoop.renderer.viewGraph.liveGraphs,
      owner: MainActor.shared
    ) {
      await registration.run()
    }
  }
}

import Dispatch
@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Wake delivery into the run loop.
///
/// Input, signal, and scheduler callbacks fire on arbitrary threads. They only
/// enqueue into the event pump and yield into its bounded wake stream; the
/// run loop consumes the wake on its own isolation. These tests fire each
/// kind of wake from a Dispatch worker thread and check that the running
/// loop serves it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RunLoopWakeStreamTests {
  @Test("input sent from a non-main thread is processed by the running loop")
  func inputFromBackgroundThreadIsProcessed() async throws {
    let model = WakeStreamModel()
    let harness = WakeStreamHarness(model: model, name: "BackgroundInput")
    let task = Task { try await harness.runLoop.run() }
    await harness.surface.frameSignal.wait { harness.surface.frames.count >= 1 }

    let reader = harness.inputReader
    await sendOffMain {
      reader.send(.key(.init(.functionKey(8))))
    }
    await harness.surface.frameSignal.wait {
      harness.surface.frames.last?.contains("Value 1") == true
    }
    #expect(model.number == 1)

    await sendOffMain {
      reader.send(.key(.init(.character("c"), modifiers: .ctrl)))
    }
    let result = try await task.value
    #expect(result.exitReason == .userExit(.init(.character("c"), modifiers: .ctrl)))
  }

  @Test("a window-change signal sent from a non-main thread wakes the loop through the stream")
  func windowChangeSignalFromBackgroundThreadIsProcessed() async throws {
    let model = WakeStreamModel()
    let harness = WakeStreamHarness(model: model, name: "BackgroundSignal")
    let task = Task { try await harness.runLoop.run() }
    await harness.surface.frameSignal.wait { harness.surface.frames.count >= 1 }

    // SIGWINCH continues the session; a later terminating signal on the same
    // path ends it. Both arrive on a worker thread, through the signal
    // reader's stream and the pump's wake stream.
    let signals = harness.signalReader
    await sendOffMain {
      signals.send(.windowChange)
      signals.send(.terminate)
    }
    let result = try await task.value
    #expect(result.exitReason == .signal(.terminate))
  }

  @Test("a scheduler wake requested from a non-main thread is served by the loop")
  func schedulerWakeFromBackgroundThreadIsProcessed() async throws {
    let model = WakeStreamModel()
    let harness = WakeStreamHarness(model: model, name: "BackgroundSchedulerWake")
    let task = Task { try await harness.runLoop.run() }
    await harness.surface.frameSignal.wait { harness.surface.frames.count >= 1 }

    // An external wake (the shape of an Observation `onChange` or a
    // termination request from a worker) reaches the loop only through the
    // scheduler's wake handler, which yields into the pump's wake stream.
    harness.runLoop.hasPendingProgrammaticTermination = true
    let scheduler = harness.scheduler
    await sendOffMain {
      scheduler.requestExternalWake(reason: "background-wake-test")
    }
    let result = try await task.value
    #expect(result.exitReason == .programmatic)
  }
}

@MainActor
private final class WakeStreamModel {
  var number = 0
}

@MainActor
private struct WakeStreamHarness {
  let surface = FrameRecordingTerminalHost(surfaceSize: .init(width: 32, height: 4))
  let inputReader = InjectedTerminalInputReader(mouseFlushScheduling: .manual)
  let signalReader = InProcessSignalReader()
  let scheduler = FrameScheduler()
  let runLoop: RunLoop<Int, AnyView>

  init(model: WakeStreamModel, name: String) {
    let rootIdentity = testIdentity("RunLoopWakeStream.\(name)")
    let focusTracker = FocusTracker(invalidationIdentities: [rootIdentity])
    runLoop = RunLoop(
      rootIdentity: rootIdentity,
      renderer: DefaultRenderer(),
      host: surface,
      terminalInputReader: inputReader,
      signalReader: signalReader,
      scheduler: scheduler,
      sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [rootIdentity]),
      focusTracker: focusTracker,
      proposal: .init(width: 32, height: 4),
      viewBuilder: { _, _ in
        AnyView(
          Text("Value \(model.number)").focusable()
            .onKeyPress(.functionKey(8)) { _ in
              model.number += 1
              return .handled
            }
        )
      }
    )
  }
}

/// Runs `body` on a Dispatch worker thread and resumes once it has returned.
private func sendOffMain(_ body: @escaping @Sendable () -> Void) async {
  await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
    DispatchQueue.global().async {
      body()
      continuation.resume()
    }
  }
}

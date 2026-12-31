@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@_spi(Testing) @testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// A manual frame has no run task to inherit from. The test harness binds
/// the runtime's registration sinks around the frame so a mounted view's
/// `.task` can register both an animation and its completion.
@MainActor
struct ManualFrameRegistrationScopeTests {
  @Test("a task inherits announcements without owning the manual run loop", .timeLimit(.minutes(1)))
  func taskDoesNotRetainRunLoop() async throws {
    let started = AsyncEvent()
    let cancelled = AsyncEvent()
    let root = testIdentity("ManualAnnouncementTask")
    weak var observed: RunLoop<Int, ManualAnnouncementTask>?
    do {
      let loop = RunLoop(
        rootIdentity: root,
        host: NativeRasterHost(
          surfaceSize: .init(width: 20, height: 2), appearance: .fallback, onFrame: { _ in }),
        terminalInputReader: InjectedTerminalInputReader(),
        sceneStateStore: SceneStateStore(initialState: 0, invalidationIdentities: [root]),
        focusTracker: FocusTracker(invalidationIdentities: [root])
      ) { _, _ in ManualAnnouncementTask(started: started, cancelled: cancelled) }
      observed = loop
      var frames = 0
      loop.scheduler.requestInvalidation(of: [root])
      try loop.withRuntimeRegistrationScope {
        try loop.renderPendingFramesSync(acquiredFrames: &frames)
      }
      await started.wait()
      #expect(loop.drainPendingAccessibilityAnnouncements() == [.init(message: "Ready")])
    }
    // Only a failing test needs to break the cycle. On success, releasing
    // the driver cancels the task without an explicit lifecycle shutdown.
    defer { observed?.endManuallyDrivenSession() }
    try #require(observed == nil)
    await cancelled.wait()
  }

  @Test("a manually driven frame carries the run loop's registration sinks")
  func manualFrameInstallsRegistrationSinks() async throws {
    let probe = ManualFrameProbeLog()
    ManualFrameProbeLog.current = probe
    defer { ManualFrameProbeLog.current = nil }

    let rootIdentity = testIdentity("ManualFrameRegistrationScope")
    let surface = FrameRecordingTerminalHost(surfaceSize: .init(width: 32, height: 6))
    let scheduler = FrameScheduler()
    let sceneStateStore = SceneStateStore(
      initialState: 0,
      invalidationIdentities: [rootIdentity]
    )
    let focusTracker = FocusTracker(invalidationIdentities: [rootIdentity])
    let runLoop = RunLoop(
      rootIdentity: rootIdentity,
      renderer: DefaultRenderer(),
      host: surface,
      terminalInputReader: InjectedTerminalInputReader(),
      scheduler: scheduler,
      sceneStateStore: sceneStateStore,
      focusTracker: focusTracker,
      proposal: .init(width: 32, height: 6),
      viewBuilder: { value, _ in
        ManualFrameFixture(showsProbe: value == 1)
      }
    )
    focusTracker.invalidator = scheduler

    let clock = ManualFrameFrameClock()
    runLoop.frameClock = { clock.now }

    // Boot frame: the probe is not mounted yet.
    var acquiredFrames = 0
    scheduler.requestInvalidation(of: [rootIdentity])
    try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)

    // Mount the probe inside the same scope as a manual harness frame.
    sceneStateStore.replace(with: 1)
    scheduler.requestInvalidation(of: [rootIdentity])
    try runLoop.withRuntimeRegistrationScope {
      try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
    }

    // The `.task` body runs on its own turn and signals when it has registered.
    await probe.didRegister.wait()

    #expect(
      probe.sawCompletionSink,
      """
      the `.task` body saw no completion sink, so `withAnimation`'s completion \
      closure was dropped by optional chaining and can never fire.
      """
    )
    #expect(
      probe.sawRegistrationSink,
      """
      the `.task` body saw no animation-registration sink, so the authored \
      `Animation` never reached the controller and the default curve played.
      """
    )

    // End-to-end: the registered completion must actually fire. One frame
    // starts the animation and the next answers an instant well past its 1 ms
    // schedule, so this converges in two — the iteration bound only keeps a
    // regression from looping, it is not the mechanism under test.
    for _ in 0..<8 where probe.completionCount == 0 {
      clock.advance(by: .milliseconds(50))
      scheduler.requestDeadline(clock.now)
      try runLoop.withRuntimeRegistrationScope {
        try runLoop.renderPendingFramesSync(acquiredFrames: &acquiredFrames)
      }
    }

    #expect(
      probe.completionCount == 1,
      "the withAnimation completion registered under the manual frame must fire"
    )
  }
}

/// A hand-advanced ``RunLoop/frameClock`` source.
@MainActor
private final class ManualFrameFrameClock {
  private(set) var now = MonotonicInstant.now()

  func advance(by duration: Duration) {
    now = now.advanced(by: duration)
  }
}

@MainActor
private final class ManualFrameProbeLog {
  static var current: ManualFrameProbeLog?

  let didRegister = AsyncEvent()
  var sawCompletionSink = false
  var sawRegistrationSink = false
  var completionCount = 0
}

@MainActor
private struct ManualFrameFixture: @MainActor View {
  let showsProbe: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("root")
      if showsProbe {
        ManualFrameProbeView()
      }
    }
    .frame(width: 32, height: 6, alignment: .topLeading)
  }
}

/// The counter demo's ripple, reduced: state animated from a `.task` armed at
/// mount, whose completion is the only thing that reports the animation ended.
@MainActor
private struct ManualFrameProbeView: @MainActor View {
  @State private var progress: Double = 0

  var body: some View {
    Text("probe")
      .opacity(progress)
      .task {
        let log = ManualFrameProbeLog.current
        log?.sawCompletionSink = SessionSinkLookup.animationCompletion != nil
        log?.sawRegistrationSink = SessionSinkLookup.animationRegistration != nil
        withAnimation(.linear(duration: .milliseconds(1))) {
          progress = 1
        } completion: {
          ManualFrameProbeLog.current?.completionCount += 1
        }
        log?.didRegister.fire()
      }
  }
}

private struct ManualAnnouncementTask: View {
  let started: AsyncEvent
  let cancelled: AsyncEvent

  var body: some View {
    Text("Ready").task { @MainActor in
      AccessibilityAnnouncer.announce("Ready")
      started.fire()
      await suspendUntilCancelled()
      #expect(Task.isCancelled)
      cancelled.fire()
    }
  }
}

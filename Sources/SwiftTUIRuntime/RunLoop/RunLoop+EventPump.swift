import SwiftTUICore

extension RunLoop {
  package struct EventPump {
    var stream: AsyncStream<Void>
    var drainEvents: () -> [RuntimeEvent]
    var hasPendingEvents: () -> Bool
    var cancel: () -> Void
    /// Arms the deadline wake for an instant of the session clock, replacing
    /// the armed one.
    var scheduleDeadlineWake: @Sendable (MonotonicInstant) -> Void
    /// Synchronously reads, parses, and enqueues whatever a
    /// ``SynchronousInputPulling`` reader's source holds, returning the number
    /// of events delivered. A no-op returning `0` for stream-adapter readers.
    /// Called at the start of each outer-loop turn and before each frame
    /// acquisition in a drain pass (plan 2026-09-24-001 §4D, STUI-618).
    var pullInput: () -> Int = { 0 }
    /// Batches waiting in the pump buffer right now.
    var pendingBatchCount: () -> Int = { 0 }
    /// Enqueue instant of the oldest pending pump entry, if any.
    var oldestPendingArrival: () -> MonotonicInstant? = { nil }
    /// Puts a wake into `stream` now, so the run loop's next wait for an
    /// event returns at once. See ``RunLoop/requestNextWake(using:acquiredFrames:)``.
    var wakeNow: @Sendable () -> Void = {}
    /// The pump's own loops: the input and signal copy loops and the deadline
    /// sleeper. ``RunLoop/withEventPump(directDelivery:presentationDrain:_:)``
    /// runs each in a child task of its caller and cancels them when its body
    /// returns; nothing is delivered through a copy loop before that.
    var workers: [@Sendable () async -> Void] = []
  }

  /// Runs `body` with the session's event pump, its loops running as child
  /// tasks of the caller: the input and signal copy loops, the deadline
  /// sleeper, and the presentation surface's drain loop when one is given.
  /// When `body` returns or throws, the pump is cancelled and every loop is
  /// cancelled and awaited before this returns.
  ///
  /// - Parameters:
  ///   - directDelivery: See ``makeEventPump(directDelivery:)``.
  ///   - presentationDrain: The presentation surface's write loop, run for
  ///     the same extent.
  package func withEventPump<Result>(
    directDelivery: Bool? = nil,
    presentationDrain: PresentationDrain? = nil,
    _ body: (EventPump) async throws -> Result
  ) async throws -> Result {
    let eventPump = makeEventPump(directDelivery: directDelivery)
    var workers = eventPump.workers
    if let presentationDrain {
      workers.append {
        await presentationDrain.run()
      }
    }
    return try await withBackgroundWorkers(
      workers,
      onFinish: { eventPump.cancel() }
    ) {
      try await body(eventPump)
    }
  }

  /// Builds the session's event pump. Its copy loops and deadline sleeper are
  /// ``EventPump/workers``, not started here; use
  /// ``withEventPump(directDelivery:presentationDrain:_:)``.
  ///
  /// Every source feeding the pump (input, signals, scheduler wakes, deadline
  /// wakes) only enqueues into the locked pump buffer and yields into one
  /// wake stream that buffers a single wake. The run loop consumes that
  /// stream on its own isolation; no callback needs to run on it.
  ///
  /// - Parameter directDelivery: Whether injected readers
  ///   (``InjectedTerminalInputReader``, ``InProcessSignalReader``) deliver
  ///   straight into the pump buffer from the sender's call, instead of
  ///   through a copy task. `nil` uses the platform default: direct on
  ///   Android, whose main executor only runs when the host drains it.
  package func makeEventPump(
    directDelivery: Bool? = nil
  ) -> EventPump {
    makeEventPumpWithoutRegistrationSinks(directDelivery: directDelivery)
  }

  private func makeEventPumpWithoutRegistrationSinks(
    directDelivery: Bool? = nil
  ) -> EventPump {
    _ = directDelivery
    let wakeNotifyingScheduler = scheduler as? any WakeNotifyingFrameScheduling

    let completion = EventPumpCompletion(remainingStreams: 2)
    let buffer = EventPumpBuffer()
    let renderSuspensionDiagnostics = renderSuspensionDiagnostics
    let ingressDiagnostics = ingressDiagnostics
    var workers: [@Sendable () async -> Void] = []
    let sessionClock = sessionClock
    // A pulling reader (the WASI stdin ring) is drained synchronously by the
    // run loop and by the reader's own idle poll; the stream adapter stays
    // for blocking readers. Exactly one delivery path per reader (plan
    // 2026-09-24-001 §4D, STUI-618).
    let pullingReader = terminalInputReader as? any SynchronousInputPulling
    let deadlineState = DeadlineWakeState(
      polling: pullingReader?.pollsDeadlines == true
        && !(terminalInputReader is any ScopedInputReading))

    // The buffer and scheduler own the work; wake tokens carry no payload.
    // One pending wake suffices, including bursts during an in-flight frame.
    let stream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
      deadlineState.setContinuation(continuation)

      // Synchronous rendering holds MainActor. Copy input and signals into
      // the locked pump buffer independently so they are visible between
      // frame acquisitions. UI dispatch stays on MainActor. The copy loops
      // are child tasks of the run (`withEventPump`), cancelled when it ends;
      // their enqueues are marked as having crossed an executor.
      if let scopedReader = terminalInputReader as? any ScopedInputReading {
        let inputEvents = scopedReader.scopedInputEvents()
        workers.append {
          for await event in inputEvents {
            renderSuspensionDiagnostics.recordInputEventQueuedIfSuspended()
            if buffer.enqueue(event, crossedExecutor: true) { continuation.yield() }
            ingressDiagnostics.recordPumpEnqueue(depth: buffer.pendingBatchCount())
          }
          if buffer.enqueue(.inputEnded) { continuation.yield() }
          completion.streamFinished(continuation)
        }
      } else if let pullingReader {
        let receive: @Sendable (RuntimeEvent) -> Void = { event in
          renderSuspensionDiagnostics.recordInputEventQueuedIfSuspended()
          if buffer.enqueue(event) { continuation.yield() }
          ingressDiagnostics.recordPumpEnqueue(depth: buffer.pendingBatchCount())
        }
        pullingReader.installPullDelivery(
          InputPullDeliverySink(
            deliver: { event in receive(.input(event)) },
            deliverScoped: receive,
            nextPollDelay: { deadlineState.nextPollDelay(maximum: $0) },
            inputEnded: {
              if buffer.enqueue(.inputEnded) {
                continuation.yield()
              }
              completion.streamFinished(continuation)
            },
            recordSourceRead: { bytes, events in
              ingressDiagnostics.recordSourceRead(bytes: bytes, events: events)
            }
          )
        )
      } else {
        let inputEvents = terminalInputReader.inputEvents()
        workers.append {
          for await event in inputEvents {
            renderSuspensionDiagnostics.recordInputEventQueuedIfSuspended()
            if buffer.enqueue(.input(event), crossedExecutor: true) {
              continuation.yield()
            }
            ingressDiagnostics.recordPumpEnqueue(depth: buffer.pendingBatchCount())
          }
          if buffer.enqueue(.inputEnded) {
            continuation.yield()
          }
          completion.streamFinished(continuation)
        }
      }

      let signalEvents =
        signalReader?.runtimeSignals()
        ?? AsyncStream { continuation in
          continuation.finish()
        }
      workers.append {
        for await signalName in signalEvents {
          if buffer.enqueue(.signal(signalName)) {
            continuation.yield()
          }
        }
        completion.streamFinished(continuation)
      }

      wakeNotifyingScheduler?.setWakeHandler {
        continuation.yield()
      }
    }

    let scheduleDeadlineWake: @Sendable (MonotonicInstant) -> Void = { deadline in
      deadlineState.schedule(deadline: deadline)
    }
    workers.append {
      await deadlineState.run(clock: sessionClock)
    }

    return EventPump(
      stream: stream,
      drainEvents: {
        buffer.drain()
      },
      hasPendingEvents: {
        buffer.hasPendingEvents()
      },
      cancel: {
        pullingReader?.uninstallPullDelivery()
        deadlineState.cancel()
        wakeNotifyingScheduler?.setWakeHandler(nil)
      },
      scheduleDeadlineWake: scheduleDeadlineWake,
      pullInput: {
        guard let pullingReader else { return 0 }
        let delivered = pullingReader.pullPendingInput()
        ingressDiagnostics.recordPullDelivered(delivered)
        return delivered
      },
      pendingBatchCount: {
        buffer.pendingBatchCount()
      },
      oldestPendingArrival: {
        buffer.oldestPendingArrival()
      },
      wakeNow: {
        deadlineState.wakeNow()
      },
      workers: workers
    )
  }

  package func drainPendingEvents(
    from eventPump: EventPump
  ) async -> [RuntimeEvent] {
    // Turn-boundary pull: whatever a pulling reader's source holds is parsed
    // and enqueued here, synchronously, before this turn decides what to do.
    _ = eventPump.pullInput()
    var drainedEvents = eventPump.drainEvents()

    guard drainedEvents.allSatisfy(isCoalesciblePointerRuntimeEvent) else {
      return drainedEvents
    }

    for _ in 0..<EventPumpTiming.coalescedPointerDrainYieldCount {
      await Task.yield()
      let additionalEvents = eventPump.drainEvents()
      guard !additionalEvents.isEmpty else {
        break
      }
      guard additionalEvents.allSatisfy(isCoalesciblePointerRuntimeEvent) else {
        drainedEvents.append(contentsOf: additionalEvents)
        break
      }
      drainedEvents.append(contentsOf: additionalEvents)
    }

    return drainedEvents
  }

  package func drainPendingRenderEvents(
    from eventPump: EventPump,
    initialEvents: [RuntimeEvent]
  ) -> RenderEventDrain {
    var events = initialEvents
    var coalescedEventBatches = 0

    while true {
      let additionalEvents = eventPump.drainEvents()
      guard !additionalEvents.isEmpty else {
        break
      }
      coalescedEventBatches += 1
      events.append(contentsOf: additionalEvents)
    }

    return RenderEventDrain(
      events: events,
      coalescedEventBatches: coalescedEventBatches
    )
  }
  /// Drains and renders whatever the pump holds, synchronously.
  ///
  /// This is the run loop's only re-entry point from outside its own task (a
  /// host's ``SynchronousEventPumpDriver/pumpPendingEvents()`` call), so it
  /// re-establishes the ambient
  /// registration scope itself rather than inheriting one — see
  /// ``RunLoop/withRuntimeRegistrationScope(_:)`` for what silently breaks
  /// without it.
  package func processPendingEventsSynchronously(
    from eventPump: EventPump,
    acquiredFrames: inout Int
  ) throws -> RunLoopExitReason? {
    var frames = acquiredFrames
    defer { acquiredFrames = frames }
    return try withRuntimeRegistrationScope {
      try processPendingEventsSynchronouslyInScope(
        from: eventPump,
        acquiredFrames: &frames
      )
    }
  }

  private func processPendingEventsSynchronouslyInScope(
    from eventPump: EventPump,
    acquiredFrames: inout Int
  ) throws -> RunLoopExitReason? {
    if let exitReason = consumeProgrammaticTerminationRequest() {
      lifecycleCoordinator.cancelTasksForShutdown()
      try renderPendingFramesSync(
        acquiredFrames: &acquiredFrames, eventPump: eventPump,
        drainPolicy: FrameDrainPolicy(exitReason: exitReason))
      return consumeProgrammaticTerminationRequest() ?? exitReason
    }

    _ = eventPump.pullInput()
    let pendingEvents = eventPump.drainEvents()
    guard !pendingEvents.isEmpty else {
      try renderPendingFramesSync(acquiredFrames: &acquiredFrames, eventPump: eventPump)
      return consumeProgrammaticTerminationRequest()
    }

    let renderEventDrain = drainPendingRenderEvents(
      from: eventPump,
      initialEvents: pendingEvents
    )
    progressProbe?.record(
      .eventDrain,
      frameNumber: acquiredFrames + 1,
      eventCount: renderEventDrain.events.count,
      coalescedEventBatches: renderEventDrain.coalescedEventBatches
    )
    pendingCoalescedEventBatches += renderEventDrain.coalescedEventBatches

    var handledNonExitEvent = false
    for event in renderEventDrain.events {
      let owedPresent = handledNonExitEvent || hasUnpresentedInput
      let hadReadyFrameBeforeEvent = scheduler.hasPendingFrame(at: sessionClock.now())
      if let exitReason = handle(event) {
        let effectiveExit: RunLoopExitReason
        switch resolveExit(for: exitReason) {
        case .cancelled:
          handledNonExitEvent = true
          continue
        case .proceed(let reason):
          effectiveExit = reason
        }
        if shouldFlushOnExit(
          effectiveExit, owedPresent: owedPresent,
          hadReadyFrame: hadReadyFrameBeforeEvent)
        {
          try renderPendingFramesSync(
            acquiredFrames: &acquiredFrames,
            eventPump: eventPump,
            drainPolicy: FrameDrainPolicy(exitReason: effectiveExit))
        }
        // Flush callbacks can request termination after the original exit
        // disposition. Dispatch that request too; its veto leaves the already
        // accepted event exit in force.
        return consumeProgrammaticTerminationRequest() ?? effectiveExit
      }
      handledNonExitEvent = true
    }

    try renderPendingFramesSync(acquiredFrames: &acquiredFrames, eventPump: eventPump)
    return consumeProgrammaticTerminationRequest()
  }

}

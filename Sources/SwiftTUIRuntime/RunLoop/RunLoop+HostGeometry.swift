import SwiftTUICore

extension RunLoop {
  /// Both drivers capture the generation before rasterization. Only the physical
  /// sink defers during a resize, so a companion can present this frame now.
  func captureRenderingConfiguration() -> HostLayoutConfiguration {
    #if !canImport(WASILibc)
      let region = (host.attachedTerminal as? POSIXTerminalHost)?.bottomRegion
      if runtimeConfiguration.output == .tui { region?.resize.start(clock: frameClock) }
    #endif
    let configuration = host.hostLayoutConfiguration()
    reconcileHostGeometry(configuration.geometry)
    #if !canImport(WASILibc)
      region?.rendering = observedTerminalGeneration
    #endif
    return configuration
  }

  /// A settled physical move needs a write even when the common grid and all
  /// of its pixels compare equal. Treat it like a signal for frame elision.
  func elisionCauses(for frame: ScheduledFrame, configuration: HostLayoutConfiguration)
    -> Set<WakeCause>
  {
    #if !canImport(WASILibc)
      if let region = (host.attachedTerminal as? POSIXTerminalHost)?.bottomRegion,
        region.presented == nil, region.resize.canPresent
      {
        return frame.causes.union([.signal])
      }
    #endif
    return configuration.geometry != appliedHostGeometry
      ? frame.causes.union([.signal]) : frame.causes
  }

  #if !canImport(WASILibc)
    /// A measurement during rasterization or writing can supersede the frame.
    /// Re-read the pending deadline at the end of every pass, even a skipped
    /// one. The scheduler owns the wake and re-arms a sleep that ended early.
    func updateTerminalResizeDeadline() {
      guard let next = host.bottomRegionForInput?.resize.nextWake else {
        terminalResizeDeadline?.cancel()
        return
      }
      if terminalResizeDeadline == nil { terminalResizeDeadline = scheduler.makeDeadlineHandle() }
      terminalResizeDeadline?.request(next)
    }
  #endif

  /// Cancels a coordinate stream without synthesizing a release/activation.
  /// Called before dispatch and before rendering, including deadline renders.
  func reconcileHostGeometry(_ geometry: HostGeometryStamp?) {
    #if !canImport(WASILibc)
      let generation = host.bottomRegionForInput?.generation
      if generation != observedTerminalGeneration {
        observedTerminalGeneration = generation
        if pointerInputOrigin == .terminal { cancelPointerInteraction() }
      }
    #endif
    guard observedHostGeometry != geometry else { return }
    if observedHostGeometry?.session != geometry?.session {
      // A new host session (a reconnected WebHost page) numbers its
      // accessibility requests afresh; the previous session's acknowledgement
      // would read as an answer to the new session's requests.
      latestAccessibilityActionResponse = nil
    }
    observedHostGeometry = geometry
    if pointerInteraction.isRouting, cancelledHostGeometryGestureCount < .max {
      cancelledHostGeometryGestureCount += 1
    }
    cancelPointerInteraction()
  }

  /// Native cancellation and geometry replacement share the same teardown.
  /// Notify stateful primitive handlers, then cancel gesture recognizers;
  /// neither path synthesizes an `.up` or starts release momentum.
  package func cancelPointerInteraction() {
    if let route = pointerInteraction.activeRoute,
      let region = pairedInteractionRegion(for: route),
      let location = lastPointerLocation
    {
      _ = dispatchPointerEvent(
        preferredRoute: region.route, identity: region.identity,
        event: .init(kind: .cancelled, location: location, targetRect: region.rect)
      )
    }
    for (identity, recognizer) in liveGestureRegistry.activeRecognizers()
    where recognizer.isActive {
      recognizer.tearDown()
      liveGestureStateRegistry.resetAll(for: identity)
    }
    pointerInteraction.reset()
    setPressedIdentity(nil)
    pendingClickFocusRestore = nil
    scrollMomentum.cancelAll()
    momentumDeadline.cancel()
    scrollPanVelocitySampler = PointerVelocitySampler()
    clearPointerHover()
    lastPointerLocation = nil
  }

  /// The producer's current request AND the applied interaction map must
  /// match. Checking only arrival time or only one of these admits stale hits.
  func acceptsHostPointer(_ event: MouseEvent) -> Bool {
    let current = host.hostLayoutConfiguration().geometry
    reconcileHostGeometry(current)
    let accepted: Bool
    if currentInputOrigin == .terminal {
      // Terminal coordinates already name the authoritative terminal grid;
      // only the session and shared cell layout must have been committed.
      // A browser-only pixel pitch change does not move terminal hit regions.
      accepted =
        event.hostGeometryStamp == nil
        && (current?.viewportRevision == nil
          || (appliedHostGeometry?.session == current?.session
            && appliedHostGeometry?.viewportRevision == current?.viewportRevision))
    } else if let current, current.viewportRevision != nil {
      accepted = event.hostGeometryStamp == current && appliedHostGeometry == current
    } else if let current {
      accepted =
        current.revision == 0
        ? event.hostGeometryStamp == nil || event.hostGeometryStamp == current
        : event.hostGeometryStamp == current && appliedHostGeometry == current
    } else {
      accepted = event.hostGeometryStamp == nil
    }
    if !accepted {
      if rejectedHostGeometryPointerCount < .max { rejectedHostGeometryPointerCount += 1 }
      // One stable issue per scene keeps high-rate stale motion diagnostics bounded.
      reportRuntimeIssue(
        .init(
          severity: .warning, code: .Host.geometryStalePointer, origin: .host,
          message: "Pointer input from an obsolete host geometry was rejected."
        ))
    }
    return accepted
  }
}

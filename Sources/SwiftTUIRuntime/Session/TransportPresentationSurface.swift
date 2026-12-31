import SwiftTUICore
import Synchronization

/// Ordered output of one bridged run, between the run loop's synchronous
/// presentation and the single writer child task that awaits
/// ``TerminalTransport/write(_:)``.
///
/// Bounded the same way as `TerminalOutputWriter`: at most one content
/// frame waits. A frame submitted while another is still queued replaces it,
/// and ``reconcileBeforePlanning()`` drops a queued frame before the next one
/// is planned. A frame's sequence counts as committed when the writer
/// dequeues it, under the same lock that removes it, so a dequeued frame
/// reaches the transport before anything submitted later and a dropped frame
/// never does. ``TransportPresentationSurface`` uses that to keep its diff
/// baseline at the last frame actually handed to the transport.
///
/// Control output (setup, teardown, cursor and mouse-mode changes) is never
/// dropped and keeps its order relative to frames.
final class TransportOutputQueue: Sendable {
  private enum Item: Sendable {
    case control([UInt8])
    case frame(sequence: UInt64, bytes: [UInt8])
  }

  /// One transport write: everything queued when the writer woke up.
  struct Batch: Sendable {
    var bytes: [UInt8]
    /// Written during teardown; a failure is ignored instead of ending the
    /// run with a transport error.
    var isBestEffort: Bool
  }

  private struct State: Sendable {
    var items: [Item] = []
    var lastCommittedSequence: UInt64 = 0
    var failure: (any Error)?
    var isClosed = false
    var isTearingDown = false
    var waiter: CheckedContinuation<Batch?, Never>?
    var supersededFrames = 0
    var writtenBatches = 0
  }

  private let state = Mutex(State())
  private let onFailure: @Sendable () -> Void

  /// - Parameter onFailure: Called once when a non-teardown write fails, so
  ///   the run can stop waiting for input that no longer matters.
  init(onFailure: @escaping @Sendable () -> Void = {}) {
    self.onFailure = onFailure
  }

  // MARK: Producer side (the run loop's isolation)

  func enqueueControl(_ output: String) {
    guard !output.isEmpty else { return }
    enqueue(.control(Array(output.utf8)))
  }

  func submitFrame(sequence: UInt64, output: String) {
    enqueue(.frame(sequence: sequence, bytes: Array(output.utf8)))
  }

  /// Drops a still-queued content frame (the caller is about to supersede
  /// it, and once removed here it can never be written) and returns the
  /// sequence of the last frame handed to the transport.
  func reconcileBeforePlanning() -> UInt64 {
    state.withLock { state in
      Self.removeQueuedFrames(&state)
      return state.lastCommittedSequence
    }
  }

  /// Marks the output that follows as teardown: its write failures are
  /// ignored. Cleared when the terminal is set up again.
  func setTearingDown(_ isTearingDown: Bool) {
    state.withLock { $0.isTearingDown = isTearingDown }
  }

  /// The write error that ended output, if any.
  var failure: (any Error)? {
    state.withLock { $0.failure }
  }

  /// Ends the queue: the writer writes what is queued and returns.
  func close() {
    let waiter = state.withLock { state -> CheckedContinuation<Batch?, Never>? in
      state.isClosed = true
      let waiter = state.waiter
      state.waiter = nil
      return waiter
    }
    waiter?.resume(returning: nil)
  }

  /// Content frames replaced before the writer took them.
  var supersededFrameCount: Int {
    state.withLock { $0.supersededFrames }
  }

  /// Content frames waiting for the writer right now (0 or 1).
  var queuedFrameCount: Int {
    state.withLock { state in
      state.items.count(where: {
        if case .frame = $0 { return true }
        return false
      })
    }
  }

  /// Transport writes started so far.
  var writtenBatchCount: Int {
    state.withLock { $0.writtenBatches }
  }

  // MARK: Writer side (one child task of the run)

  /// Writes queued output to `transport` until the queue is closed and empty
  /// or a write fails. Not cancellation-driven: teardown bytes queued after
  /// the run ended still go out; a cancelled transport write is ignored.
  func drain(into transport: some TerminalTransport) async {
    while let batch = await nextBatch() {
      do {
        try await transport.write(batch.bytes)
      } catch {
        // recovery-ok: `TerminalSession.run(on:)` throws the recorded failure.
        recordFailure(error, isBestEffort: batch.isBestEffort)
      }
    }
  }

  private func nextBatch() async -> Batch? {
    await withCheckedContinuation { (continuation: CheckedContinuation<Batch?, Never>) in
      let ready = state.withLock { state -> Batch?? in
        if state.failure != nil { return .some(nil) }
        if let batch = Self.takeBatch(&state) { return .some(batch) }
        if state.isClosed { return .some(nil) }
        state.waiter = continuation
        return nil
      }
      if let ready {
        continuation.resume(returning: ready)
      }
    }
  }

  private func enqueue(_ item: Item) {
    let handoff = state.withLock { state -> (CheckedContinuation<Batch?, Never>, Batch)? in
      guard state.failure == nil, !state.isClosed else { return nil }
      if case .frame = item {
        Self.removeQueuedFrames(&state)
      }
      state.items.append(item)
      guard let waiter = state.waiter, let batch = Self.takeBatch(&state) else {
        return nil
      }
      state.waiter = nil
      return (waiter, batch)
    }
    if let (waiter, batch) = handoff {
      waiter.resume(returning: batch)
    }
  }

  private func recordFailure(_ error: any Error, isBestEffort: Bool) {
    // Teardown after the session ended, and writes refused because the run
    // was cancelled, are best effort: the run's outcome is already decided.
    guard !isBestEffort, !(error is CancellationError) else { return }
    let isFirstFailure = state.withLock { state -> Bool in
      guard state.failure == nil else { return false }
      state.failure = error
      Self.removeQueuedFrames(&state)
      state.items.removeAll()
      return true
    }
    if isFirstFailure {
      onFailure()
    }
  }

  private static func takeBatch(_ state: inout State) -> Batch? {
    guard !state.items.isEmpty else { return nil }
    var bytes: [UInt8] = []
    for item in state.items {
      switch item {
      case .control(let control):
        bytes.append(contentsOf: control)
      case .frame(let sequence, let frame):
        bytes.append(contentsOf: frame)
        state.lastCommittedSequence = sequence
      }
    }
    state.items.removeAll(keepingCapacity: true)
    state.writtenBatches += 1
    return Batch(bytes: bytes, isBestEffort: state.isTearingDown)
  }

  private static func removeQueuedFrames(_ state: inout State) {
    let before = state.items.count
    state.items.removeAll {
      if case .frame = $0 { return true }
      return false
    }
    state.supersededFrames += before - state.items.count
  }
}

/// The terminal host of a run on a generic ``TerminalTransport``.
///
/// Plans and emits frames exactly as `POSIXTerminalHost` does (the same
/// `TerminalOutputPlanner`, emission builder and synchronized-output
/// wrapping over a `TerminalOutputSession`), but hands the bytes to a
/// ``TransportOutputQueue`` instead of a file descriptor. Setup and teardown
/// (alternate screen, cursor, mouse reporting, bracketed paste) are written
/// through the same queue when the run loop enters and leaves its session.
///
/// Used only on the run loop's isolation; the size it reports is shared with
/// the input bridge through ``TransportSurfaceSize``.
final class TransportPresentationSurface: TerminalHost, LayoutConfigurationHost {
  let capabilityProfile: TerminalCapabilityProfile
  let appearance: TerminalAppearance
  let theme: Theme? = nil
  let cellPixelSize: PixelSize? = nil
  let pointerInputCapabilities: PointerInputCapabilities = .cellOnly
  let output: TransportOutputQueue
  private let size: TransportSurfaceSize
  private var pointerHoverEnabled = false
  private var isActive = false

  #if !canImport(WASILibc)
    private var outputSession = TerminalOutputSession()
    private let imageRenderer = TerminalImageRenderer(repository: sharedImageAssetRepository)
    private let scrollRegionEmissionEnabled =
      FeatureGate.scrollRegionEmission.initialIsEnabled()
  #endif

  init(
    size: TransportSurfaceSize,
    capabilityProfile: TerminalCapabilityProfile,
    appearance: TerminalAppearance,
    output: TransportOutputQueue
  ) {
    self.size = size
    self.capabilityProfile = capabilityProfile
    self.appearance = appearance
    self.output = output
  }

  var surfaceSize: CellSize { size.current }
  var supportsUserExit: Bool { true }

  func captureHostLayoutConfiguration() -> HostLayoutConfiguration {
    HostLayoutConfiguration(
      size: surfaceSize,
      appearance: appearance,
      theme: theme,
      cellPixelSize: cellPixelSize,
      pointer: pointerInputCapabilities,
      glyphTier: capabilityProfile.layoutGlyphTier,
      colorLevel: capabilityProfile.colorLevel,
      accessibilityPreferences: AccessibilityPreferences()
    )
  }

  func enterSession() throws {
    guard !isActive else { return }
    try throwPendingFailure()
    isActive = true
    output.setTearingDown(false)
    invalidateRetainedState()
    var setup = TerminalEscapeSequences.enterAlternateScreen
    setup += TerminalEscapeSequences.clearScreen
    setup += TerminalEscapeSequences.cursor(to: .zero)
    setup += TerminalEscapeSequences.hideCursor
    if capabilityProfile.supportsMouseReporting {
      setup += TerminalEscapeSequences.enableMouseReporting(
        mouseCoordinateMode: .cells,
        hoverEnabled: pointerHoverEnabled
      )
    }
    setup += TerminalEscapeSequences.enableBracketedPaste
    output.enqueueControl(setup)
  }

  func exitSession() throws {
    guard isActive else { return }
    isActive = false
    var teardown = ""
    if capabilityProfile.supportsMouseReporting {
      teardown += TerminalEscapeSequences.disableMouseReporting(
        mouseCoordinateMode: .cells,
        hoverEnabled: pointerHoverEnabled
      )
    }
    teardown += TerminalEscapeSequences.disableBracketedPaste
    teardown += TerminalEscapeSequences.resetScrollRegion
    teardown += TerminalEscapeSequences.showCursor
    teardown += TerminalEscapeSequences.resetStyle
    teardown += TerminalEscapeSequences.exitAlternateScreen
    output.setTearingDown(true)
    output.enqueueControl(teardown)
    invalidateRetainedState()
  }

  func writeInvalidatingBaseline(_ text: String) throws {
    try throwPendingFailure()
    // Arbitrary output can paint cells, so the diff baseline is unknown
    // afterwards, as in `POSIXTerminalHost.writeInvalidatingBaseline`.
    invalidateRetainedState()
    output.enqueueControl(text)
  }

  func clearScreen() throws {
    try writeInvalidatingBaseline(TerminalEscapeSequences.clearScreen)
  }

  func moveCursor(to point: CellPoint) throws {
    try throwPendingFailure()
    output.enqueueControl(TerminalEscapeSequences.cursor(to: point))
  }

  func setPointerHoverEnabled(_ enabled: Bool) throws {
    guard pointerHoverEnabled != enabled else { return }
    if isActive, capabilityProfile.supportsMouseReporting {
      let sequence =
        if enabled {
          TerminalEscapeSequences.enableMouseReporting(
            mouseCoordinateMode: .cells,
            hoverEnabled: true
          )
        } else {
          TerminalEscapeSequences.disableAllMouseMotion
            + TerminalEscapeSequences.enableMouseReporting(
              mouseCoordinateMode: .cells,
              hoverEnabled: false
            )
        }
      output.enqueueControl(sequence)
    }
    pointerHoverEnabled = enabled
  }

  private func throwPendingFailure() throws {
    if let failure = output.failure {
      invalidateRetainedState()
      throw failure
    }
  }

  private func invalidateRetainedState() {
    #if !canImport(WASILibc)
      outputSession.invalidateRetainedState()
    #endif
  }
}

#if !canImport(WASILibc)
  extension TransportPresentationSurface: DamageAwareHost {
    @discardableResult
    func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
      try present(surface, damage: nil)
    }

    /// Mirrors `POSIXTerminalHost.present(_:damage:)`, with the transport queue
    /// in place of the file-descriptor writer and no graphics probing (a
    /// byte transport cannot answer synchronous capability queries).
    @discardableResult
    func present(
      _ surface: RasterSurface,
      damage: HostDamage?
    ) throws -> HostOutputMetrics {
      outputSession.reconcile(lastCommittedSequence: output.reconcileBeforePlanning())
      try throwPendingFailure()

      let graphicsCapabilities = TerminalGraphicsCapabilities.none
      let preparedSurface = imageRenderer.preparedSurface(
        for: surface,
        capabilityProfile: capabilityProfile,
        graphicsCapabilities: graphicsCapabilities,
        fallbackBackground: appearance.backgroundColor
      )
      let translationCandidate = outputSession.outputTranslationCandidate(
        requested: PresentingScrollTranslation.current
      )
      let plan = TerminalOutputPlanner(
        capabilityProfile: capabilityProfile,
        graphicsCapabilities: graphicsCapabilities,
        terminalBackgroundColor: appearance.backgroundColor
      ).plan(
        previousSurface: outputSession.previousSurface,
        currentSurface: preparedSurface,
        damage: outputSession.hostDamage(requested: damage),
        translationCandidate: scrollRegionEmissionEnabled ? translationCandidate : nil
      )
      outputSession.requestedDamageTrustsBaseline = true

      let emissionBuilder = TerminalOutputEmissionBuilder(
        capabilityProfile: capabilityProfile,
        usesTerminalEditOperations: true,
        imageRenderer: imageRenderer,
        fallbackBackground: appearance.backgroundColor,
        terminalBackgroundColor: appearance.backgroundColor
      )
      let transmittedKittyImagesBeforeSubmission = outputSession.transmittedKittyImages
      let residentKittyImageDataBeforeSubmission = outputSession.residentKittyImageData
      var transmittedKittyImages = transmittedKittyImagesBeforeSubmission
      var residentKittyImageData = residentKittyImageDataBeforeSubmission
      let emission = emissionBuilder.build(
        for: preparedSurface,
        plan: plan,
        graphicsCapabilities: graphicsCapabilities,
        transmittedKittyImages: &transmittedKittyImages,
        residentKittyImageData: &residentKittyImageData
      )
      outputSession.transmittedKittyImages = transmittedKittyImages
      outputSession.residentKittyImageData = residentKittyImageData
      let (bufferedOutput, usedSynchronizedOutput) = TerminalEscapeSequences.frameOutput(
        emission.output,
        cursorOutput: "",
        plan: plan,
        capabilityProfile: capabilityProfile
      )

      if !bufferedOutput.isEmpty {
        let sequence = outputSession.nextFrameSequence
        outputSession.nextFrameSequence += 1
        outputSession.inFlightFrame = .init(
          sequence: sequence,
          surface: preparedSurface,
          transmittedKittyImagesBeforeSubmission: transmittedKittyImagesBeforeSubmission,
          residentKittyImageDataBeforeSubmission: residentKittyImageDataBeforeSubmission
        )
        output.submitFrame(sequence: sequence, output: bufferedOutput)
      } else {
        outputSession.lastWrittenSurface = preparedSurface
      }

      return emission.metrics(
        for: plan,
        output: bufferedOutput,
        usedSynchronizedOutput: usedSynchronizedOutput
      )
    }
  }
#endif

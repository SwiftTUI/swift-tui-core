import SwiftTUICore
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(WASILibc)
  import WASILibc
#elseif canImport(ucrt)
  import CRT
#endif

/// Errors thrown while configuring or writing to a terminal-backed host.
public enum TerminalHostError: Error, Equatable, Sendable, CustomStringConvertible {
  case notATTY(fileDescriptor: Int32)
  case failedToReadAttributes(errno: Int32)
  case failedToSetAttributes(errno: Int32)
  case failedToReadWindowSize(errno: Int32)
  case failedToReadFileStatusFlags(errno: Int32)
  case failedToSetFileStatusFlags(errno: Int32)
  case failedToWrite(errno: Int32)

  public var description: String {
    switch self {
    case .notATTY(let fileDescriptor):
      "file descriptor \(fileDescriptor) is not a TTY."
    case .failedToReadAttributes(let errno):
      "failed to read terminal attributes (errno \(errno))."
    case .failedToSetAttributes(let errno):
      "failed to set terminal attributes (errno \(errno))."
    case .failedToReadWindowSize(let errno):
      "failed to read terminal window size (errno \(errno))."
    case .failedToReadFileStatusFlags(let errno):
      "failed to read file status flags (errno \(errno))."
    case .failedToSetFileStatusFlags(let errno):
      "failed to set file status flags (errno \(errno))."
    case .failedToWrite(let errno):
      "failed to write to the terminal (errno \(errno))."
    }
  }
}

#if !canImport(WASILibc)
  /// Default terminal-backed host that owns the terminal session and writes the screen.
  public final class POSIXTerminalHost: TerminalHost, DamageAwareHost,
    LayoutConfigurationHost,
    ClipboardWritingHost, ClipboardReadingHost,
    TerminalInputCapabilityProviding,
    TerminalCursorFocusHost
  {
    private(set) var bottomRegion: BottomTerminalRegion?

    package func configurePlacement(_ placement: TerminalPlacement, window: WindowIdentifier) {
      bottomRegion?.reset()
      bottomRegion = placement.rows.map {
        BottomTerminalRegion(window: window, rows: $0, isInline: placement.isInline)
      }
    }

    public var surfaceSize: CellSize {
      if let region = bottomRegion {
        let geometry = region.measure(controller: controller, output: outputFileDescriptor)
        // A transient zero-size measurement suspends drawing and hit testing.
        // Keep the logical scene alive without granting the fallback any rows.
        return geometry?.offer ?? region.lastValidOffer
          ?? CellSize(
            width: fallbackSize.width, height: min(fallbackSize.height, region.requestedRows))
      }

      let size: CellSize
      do {
        size = try controller.windowSize(of: outputFileDescriptor)
      } catch {
        // recovery-reported: terminal.queryFailed
        // A pipe or a file has no size, and the fallback is meant for it.
        if controller.isATTY(outputFileDescriptor) { reportFailedTerminalQuery(error) }
        return fallbackSize
      }
      return Self.boundedSize(size) ?? fallbackSize
    }

    /// Keep the terminal's columns for wrapping, then fit as many rows as the
    /// native raster can hold. Never multiply unchecked host dimensions.
    static func boundedSize(_ size: CellSize) -> CellSize? {
      guard size.width > 0, size.height > 0 else { return nil }
      let maximumDimension = 1_024
      let maximumCells = 262_144
      let width = min(size.width, maximumDimension)
      return CellSize(
        width: width, height: min(size.height, maximumDimension, maximumCells / width))
    }

    /// Capabilities negotiated for this screen, or the launch profile between sessions.
    public var capabilityProfile: TerminalCapabilityProfile {
      sessionState.profile ?? initialCapabilityProfile
    }
    private let initialCapabilityProfile: TerminalCapabilityProfile
    private var probesSessionCapabilities: Bool
    public private(set) var appearance: TerminalAppearance
    public var theme: Theme? { nil }
    public var graphicsCapabilities: TerminalGraphicsCapabilities {
      resolvedGraphicsCapabilities(probingProtocols: false)
    }
    public var pointerInputCapabilities: PointerInputCapabilities {
      resolvedPointerInputCapabilities
    }
    package var resolvedInputCapabilities: ResolvedTerminalInputCapabilities {
      ResolvedTerminalInputCapabilities(
        mouseCoordinateMode: activeMouseCoordinateMode,
        pointerInputCapabilities: resolvedPointerInputCapabilities,
        keyboardProtocol: activeKeyboardProtocol,
        reportsRejectedPastes: true,
        terminalGeneration: bottomRegion?.presented
      )
    }

    let inputFileDescriptor: Int32
    let outputFileDescriptor: Int32
    private let fallbackSize: CellSize
    private let baseController: any TerminalControlling
    private var rawController: (any TerminalControlling)?
    var controller: any TerminalControlling {
      #if canImport(ucrt)
        if baseController is WindowsTerminalController,
          let reader = inputSuspensionGate as? InputReader
        {
          return reader.windowsController
        }
      #endif
      return rawController ?? baseController
    }
    let environment: [String: String]
    private let usesNativeAccessibilityPreferences: Bool
    package var acceptsDesktopPreferences: Bool {
      usesNativeAccessibilityPreferences && controller.isATTY(outputFileDescriptor)
        && environment["SSH_CONNECTION"] == nil && environment["SSH_CLIENT"] == nil
        && environment["REMOTEHOST"] == nil
    }
    package var accessibilityPreferences = AccessibilityPreferences()

    package func captureHostLayoutConfiguration() -> HostLayoutConfiguration {
      .init(
        size: surfaceSize, appearance: appearance, theme: theme,
        cellPixelSize: cellPixelSize, pointer: pointerInputCapabilities,
        glyphTier: capabilityProfile.layoutGlyphTier, colorLevel: capabilityProfile.colorLevel,
        accessibilityPreferences: accessibilityPreferences)
    }

    let mouseInputResolution: TerminalMouseInputResolution
    private let usesTerminalEditOperations: Bool
    private let imageRenderer: TerminalImageRenderer

    private var sessionState = TerminalSessionState()
    var clipboardChannel = TerminalClipboardChannel()
    var hasInteractiveSession: Bool {
      sessionState.isEnabled && !sessionState.outputAlreadyReset
        && controller.isATTY(inputFileDescriptor) && controller.isATTY(outputFileDescriptor)
    }
    /// The primary CLI scene mirrors the raw-mode plan into signal-safe storage.
    package var crashResetChanged: (([UInt8]) -> Void)? {
      get { sessionState.crashResetChanged }
      set { sessionState.crashResetChanged = newValue }
    }
    package var readerMode = false
    package var keyboardReporting: RuntimeConfiguration.KeyboardReporting = .automatic
    package var keyboardProtocolHint: TerminalKeyboardProtocol?
    package var keyboardFlags: Int? { sessionState.kittyKeyboardFlags }

    var activeKeyboardProtocol: TerminalKeyboardProtocol {
      if readerMode { return .classic }
      if keyboardFlags != nil { return .kitty }
      return keyboardProtocolHint ?? .classic
    }

    package func setReaderMode(_ enabled: Bool) throws {
      guard readerMode != enabled else { return }
      let active = sessionState.isEnabled
      if active { try exitSession() }
      readerMode = enabled
      if active { try enterSession() }
    }
    var activeMouseCoordinateMode: MouseCoordinateMode {
      // Keep the negotiated protocol fixed for the terminal session, but
      // refresh automatically detected pixel divisors after font/zoom changes.
      if sessionState.isEnabled, case .automatic = mouseInputResolution,
        case .pixels(_, let source) = sessionState.mouseCoordinateMode,
        let size = baselineGraphicsCapabilities().cellPixelSize
      {
        sessionState.mouseCoordinateMode = .pixels(
          metrics: .init(width: max(1, size.width), height: max(1, size.height), source: .reported),
          source: source)
      }
      return sessionState.mouseCoordinateMode
    }
    var capabilityProbe = TerminalCapabilityProbeState()
    private var outputSession = TerminalOutputSession()
    private var frameCursorOutput: String?
    /// Process-level kill switch for the verified scroll-region emission
    /// (`SWIFTTUI_SCROLL_REGION=0`, default on). Latched once per host: the
    /// per-present cost is a stored-Bool read, and the capability itself is
    /// still gated per-terminal by
    /// `capabilityProfile.supportsScrollRegions` inside the planner.
    private let scrollRegionEmissionEnabled =
      FeatureGate.scrollRegionEmission.initialIsEnabled()

    /// Suspends the live terminal input reader while the capability probes
    /// read the shared input descriptor, so the reader's dispatch source
    /// cannot race the probe for the terminal's reply (F42). `nil` — no
    /// reader wired (tests, non-tty runs) — probes unguarded as before.
    package var inputSuspensionGate: (any TerminalInputSuspending)?

    /// Creates a terminal host using the supplied descriptors and capability overrides.
    ///
    /// Keyboard reporting controls probing and session restoration. Use a protocol
    /// hint when a proxy already translates input into a known keyboard dialect.
    public convenience init(
      inputFileDescriptor: Int32 = 0,
      outputFileDescriptor: Int32 = 1,
      fallbackSize: CellSize = .init(width: 80, height: 24),
      capabilityProfile: TerminalCapabilityProfile? = nil,
      environment: [String: String]? = nil,
      usesTerminalEditOperations: Bool? = nil,
      mouseInputResolution: TerminalMouseInputResolution = .defaultAutomatic,
      keyboardReporting: RuntimeConfiguration.KeyboardReporting = .automatic,
      keyboardProtocolHint: TerminalKeyboardProtocol? = nil
    ) {
      self.init(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        fallbackSize: fallbackSize,
        controller: PlatformTerminalController.make(),
        usesNativeAccessibilityPreferences: true,
        capabilityProfile: capabilityProfile,
        environment: environment ?? currentProcessEnvironment(),
        usesTerminalEditOperations: usesTerminalEditOperations,
        mouseInputResolution: mouseInputResolution,
        keyboardReporting: keyboardReporting,
        keyboardProtocolHint: keyboardProtocolHint
      )
    }

    /// The launcher has already applied color and glyph preferences to its
    /// detected profile. It still needs the same live check as a default host.
    package convenience init(
      inputFileDescriptor: Int32 = 0,
      outputFileDescriptor: Int32 = 1,
      detectedCapabilityProfile: TerminalCapabilityProfile,
      environment: [String: String]? = nil
    ) {
      self.init(
        inputFileDescriptor: inputFileDescriptor, outputFileDescriptor: outputFileDescriptor,
        capabilityProfile: detectedCapabilityProfile, environment: environment)
      probesSessionCapabilities = true
    }

    package init(
      inputFileDescriptor: Int32,
      outputFileDescriptor: Int32,
      fallbackSize: CellSize,
      controller: any TerminalControlling,
      usesNativeAccessibilityPreferences: Bool = false,
      capabilityProfile: TerminalCapabilityProfile? = nil,
      environment: [String: String]? = nil,
      usesTerminalEditOperations: Bool? = nil,
      mouseInputResolution: TerminalMouseInputResolution = .defaultAutomatic,
      keyboardReporting: RuntimeConfiguration.KeyboardReporting = .automatic,
      keyboardProtocolHint: TerminalKeyboardProtocol? = nil
    ) {
      let environment = environment ?? currentProcessEnvironment()
      self.inputFileDescriptor = inputFileDescriptor
      self.outputFileDescriptor = outputFileDescriptor
      self.fallbackSize = Self.boundedSize(fallbackSize) ?? .init(width: 80, height: 24)
      self.baseController = controller
      self.usesNativeAccessibilityPreferences = usesNativeAccessibilityPreferences
      self.environment = environment
      self.mouseInputResolution = mouseInputResolution
      self.keyboardReporting = keyboardReporting
      self.keyboardProtocolHint = keyboardProtocolHint
      self.usesTerminalEditOperations =
        usesTerminalEditOperations ?? controller.isATTY(outputFileDescriptor)
      imageRenderer = .init(repository: sharedImageAssetRepository)
      self.probesSessionCapabilities = capabilityProfile == nil
      self.initialCapabilityProfile =
        capabilityProfile
        ?? TerminalCapabilityProfile.detect(
          environment: environment,
          isTTY: controller.isATTY(outputFileDescriptor)
        )
      self.appearance = TerminalAppearance.detect(
        environment: environment,
        capabilityProfile: initialCapabilityProfile
      )
    }

    public convenience init(
      inputFileDescriptor: Int32 = 0,
      outputFileDescriptor: Int32 = 1,
      fallbackSize: CellSize = .init(width: 80, height: 24),
      capabilityProfile: TerminalCapabilityProfile? = nil,
      environment: [String: String]? = nil,
      usesTerminalEditOperations: Bool? = nil,
      pointerPrecisionPolicy: PointerPrecisionPolicy
    ) {
      self.init(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        fallbackSize: fallbackSize,
        capabilityProfile: capabilityProfile,
        environment: environment,
        usesTerminalEditOperations: usesTerminalEditOperations,
        mouseInputResolution: pointerPrecisionPolicy.terminalMouseInputResolution
      )
    }

    package convenience init(
      inputFileDescriptor: Int32,
      outputFileDescriptor: Int32,
      fallbackSize: CellSize,
      controller: any TerminalControlling,
      capabilityProfile: TerminalCapabilityProfile? = nil,
      environment: [String: String]? = nil,
      usesTerminalEditOperations: Bool? = nil,
      pointerPrecisionPolicy: PointerPrecisionPolicy
    ) {
      self.init(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        fallbackSize: fallbackSize,
        controller: controller,
        capabilityProfile: capabilityProfile,
        environment: environment,
        usesTerminalEditOperations: usesTerminalEditOperations,
        mouseInputResolution: pointerPrecisionPolicy.terminalMouseInputResolution
      )
    }

    public func enterSession() throws {
      guard !sessionState.isEnabled else {
        return
      }
      guard controller.isATTY(inputFileDescriptor) else {
        throw TerminalHostError.notATTY(fileDescriptor: inputFileDescriptor)
      }

      if let region = bottomRegion {
        region.reset()
        if !readerMode {
          try region.validate(
            controller: controller, input: inputFileDescriptor, output: outputFileDescriptor,
            environment: environment)
        }
      }

      // What "raw mode" means — cfmakeraw, VMIN/VTIME, O_NONBLOCK on POSIX —
      // is owned by the platform controller; this caller only holds the
      // opaque snapshot to restore (Stage 3.2 of the Windows plan).
      DiagnosticScreenOwnership.protectTerminal(of: outputFileDescriptor)
      let snapshot = try controller.enterRawMode(
        input: inputFileDescriptor,
        output: outputFileDescriptor
      )
      rawController = baseController.forRawSession(output: outputFileDescriptor)
      clipboardChannel.supported = nil
      sessionState.readerMode = readerMode
      sessionState.bounded = bottomRegion != nil
      sessionState.canSynchronizeBoundedOutput =
        !probesSessionCapabilities && initialCapabilityProfile.supportsSynchronizedOutput
      sessionState.bracketedPaste = bottomRegion == nil || readerMode
      // A detected profile can gain or lose mouse support in the exchange
      // below. Do not arm one coordinate system and then decode another.
      let checkOutput =
        !readerMode && probesSessionCapabilities && environment["TERM"]?.lowercased() != "dumb"
        && controller.isATTY(outputFileDescriptor)
      sessionState.activate(
        snapshot: snapshot,
        mouseCoordinateMode: readerMode || checkOutput || bottomRegion != nil
          ? .disabled : resolvedMouseCoordinateMode(),
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor
      )
      outputSession.reset()
      synchronizeReader()

      var shouldRestoreOnFailure = true
      defer {
        if shouldRestoreOnFailure {
          if sessionState.ownsScreen {
            DiagnosticScreenOwnership.release(outputFileDescriptor)
            sessionState.ownsScreen = false
          }
          let restorePlan = sessionState.restorePlan
          let release =
            bottomRegion?.release(controller: controller, output: outputFileDescriptor) ?? ""
          outputSession.reset()
          var restoredOutput = false
          do {
            try controller.write(
              release + restorePlan.resetOutput, to: outputFileDescriptor,
              budget: TerminalWriteBudget(deadline: ContinuousClock.now + .milliseconds(250)))
            restoredOutput = true
            recordOutputReset()
          } catch {
            // recovery-reported: terminal.restoreFailed
            // Retain the process-exit fallback if escape cleanup also fails.
            reportFailedRestore(error)
          }
          var restoredMode = restorePlan.savedSnapshot == nil
          if let savedSnapshot = restorePlan.savedSnapshot {
            do {
              try controller.restore(
                savedSnapshot,
                input: inputFileDescriptor, output: outputFileDescriptor)
              restoredMode = true
            } catch {
              // recovery-reported: terminal.restoreFailed
              // The process-exit fallback and the next entry keep the snapshot.
              reportFailedRestore(error)
            }
          }
          // A failed entry never leaves the session enabled, so a retry or a
          // later session performs a fresh entry. The entry's own error is
          // what throws; a rollback that could not finish stays owed apart
          // from the session, in the process-exit fallback.
          sessionState.abandonFailedEntry(
            restoredOutput: restoredOutput, restoredMode: restoredMode)
          if checkOutput { capabilityProbe = .init() }
          rawController = nil
        }
      }

      if readerMode {
        try writeInvalidatingBaseline(TerminalEscapeSequences.showCursor)
        try writeInvalidatingBaseline(TerminalEscapeSequences.enableBracketedPaste)
        shouldRestoreOnFailure = false
        return
      }
      refreshAppearanceIfNeeded()
      if bottomRegion == nil {
        try writeInvalidatingBaseline(TerminalEscapeSequences.enterAlternateScreen)
      }
      DiagnosticScreenOwnership.acquire(outputFileDescriptor)
      sessionState.ownsScreen = true
      if bottomRegion == nil {
        try writeInvalidatingBaseline(TerminalEscapeSequences.clearScreen)
        try writeInvalidatingBaseline(TerminalEscapeSequences.cursor(to: .zero))
      }
      try writeInvalidatingBaseline(TerminalEscapeSequences.hideCursor)
      if !checkOutput {
        if bottomRegion != nil {
          sessionState.mouseCoordinateMode = resolvedMouseCoordinateMode()
          synchronizeReader()
          refreshProcessExitCleanupRegistration()
        }
        try enableSessionMouse()
      }
      if !sessionState.bracketedPaste {
        sessionState.bracketedPaste = true
        refreshProcessExitCleanupRegistration()
      }
      try writeInvalidatingBaseline(TerminalEscapeSequences.enableBracketedPaste)
      try negotiateSessionCapabilities(checkOutput: checkOutput)
      if let region = bottomRegion, region.isInline,
        let measured = region.measure(controller: controller, output: outputFileDescriptor),
        measured.physical.height > 2
      {
        region.beginInsertionProbe()
        let position = try queryInlineCursor()
        region.measure(controller: controller, output: outputFileDescriptor)
        region.locateInsertion(at: position, measured: measured)
      }
      shouldRestoreOnFailure = false
    }

    private func enableSessionMouse() throws {
      guard sessionState.mouseCoordinateMode.reportsMouseInput else { return }
      try writeInvalidatingBaseline(
        TerminalEscapeSequences.enableMouseReporting(
          mouseCoordinateMode: sessionState.mouseCoordinateMode,
          hoverEnabled: sessionState.pointerHoverEnabled && capabilityProfile.supportsMouseMotion))
    }

    private func applySessionMouse(_ reports: TerminalInputParser?, size: CellSize) throws {
      // Silence is inconclusive. The policy can still use its documented
      // fallback without starting a second query on the suspended reader.
      capabilityProbe.hasProbedSGRPixelsMode = true
      capabilityProbe.cachedSGRPixelsModeSupport = reports?.modeReplies[1016]?.canEnable
      if let metrics = reports?.reportedCellSize(in: size) {
        var graphics = capabilityProbe.cachedGraphicsCapabilities ?? .none
        graphics.cellPixelSize = metrics
        capabilityProbe.cachedGraphicsCapabilities = graphics
      }
      sessionState.mouseCoordinateMode = resolvedMouseCoordinateMode()
      refreshProcessExitCleanupRegistration()
      synchronizeReader()
      try enableSessionMouse()
    }

    /// Scope the complete exchange to this terminal session and one
    /// suspension of the descriptor's regular reader. Each push changes the
    /// rollback plan before its write, which itself may fail partway through.
    private func negotiateSessionCapabilities(checkOutput: Bool) throws {
      let checkKeyboard = mayNegotiateKeyboard
      guard checkKeyboard || checkOutput else { return }
      try withInputSuspensionGate {
        // A fresh scanner cannot distinguish a real reply from bytes
        // inside a paste or OSC that began during an earlier query.
        guard inputSuspensionGate?.hasIncompleteEnvelope != true else {
          if checkOutput { try applySessionMouse(nil, size: .zero) }
          return
        }
        // Avoid wrapping (or generating row-1 reports indistinguishable from F3)
        // when the terminal is too small for the width samples.
        let size = checkOutput ? capabilityGrid : .zero
        let measureWidths = bottomRegion == nil && size.height >= 4 && size.width >= 6
        let queryMouse = if case .automatic = mouseInputResolution { true } else { false }
        let query: TerminalInputCapabilityQuery =
          checkOutput
          ? .session(
            includingKeyboardFlags: checkKeyboard, measureWidths: measureWidths,
            includingMouse: queryMouse)
          : .kittyKeyboardFlags
        let reports = readSessionReports(query)
        if checkOutput, let reports {
          sessionState.profile = initialCapabilityProfile.negotiated(
            reports, measuredWidths: measureWidths, environment: environment)
          // A supported mode can already belong to the shell. Only acquire
          // and release a mutable mode reported off on this screen.
          sessionState.canSynchronizeBoundedOutput = reports.modeReplies[2026] == .reset
          // Only change modes reported as mutable and currently off. Record
          // each inverse before writing so failed entry and crash cleanup agree.
          for mode in [2027, 2031, 1004] where reports.modeReplies[mode] == .reset {
            sessionState.modeResets += "\u{1B}[?\(mode)l"
            refreshProcessExitCleanupRegistration()
            try writeInvalidatingBaseline("\u{1B}[?\(mode)h")
          }
        }
        if checkOutput { try applySessionMouse(reports, size: size) }
        guard checkKeyboard, reports?.keyboardFlagsReply != nil else { return }
        for push in [
          TerminalEscapeSequences.pushKittyKeyboardEnhancements,
          TerminalEscapeSequences.pushKittyKeyboardDisambiguation,
        ] {
          guard inputSuspensionGate?.hasIncompleteEnvelope != true else { return }
          sessionState.kittyKeyboardPushed = true
          refreshProcessExitCleanupRegistration()
          try writeInvalidatingBaseline(push)
          let active = readSessionReports(.kittyKeyboardFlags, confirmingPush: true)?
            .keyboardFlagsReply
          if let active, active & 1 != 0 {
            sessionState.kittyKeyboardFlags = active
            // The next live read can race the run loop's first refresh.
            // Publish the new dialect before resuming descriptor reads.
            synchronizeReader()
            return
          }
          try writeInvalidatingBaseline(TerminalEscapeSequences.popKittyKeyboardEnhancements)
          sessionState.kittyKeyboardPushed = false
          refreshProcessExitCleanupRegistration()
          // Retry a valid but insufficient report once. Silence cannot
          // distinguish a slow connection from an unsupported readback.
          if active == nil { return }
        }
      }
    }

    private func synchronizeReader() {
      (inputSuspensionGate as? any TerminalInputCapabilityConfiguring)?
        .updateInputCapabilities(resolvedInputCapabilities)
    }

    private func readSessionReports(
      _ query: TerminalInputCapabilityQuery, confirmingPush: Bool = false
    ) -> TerminalInputParser? {
      do {
        let response = try performInputCapabilityQueryOnUncontendedDescriptor(
          query, confirmingKeyboardPush: confirmingPush)
        return parseSessionReports(from: response)
      } catch {
        // recovery-reported: terminal.queryFailed
        reportFailedTerminalQuery(error)
        return nil
      }
    }

    /// An attribute restore can fail after the alternate screen was left.
    /// A retry or crash cleanup must never pop the parent shell's stack.
    private func recordOutputReset() {
      sessionState.outputAlreadyReset = true
      sessionState.kittyKeyboardPushed = false
      sessionState.kittyKeyboardFlags = nil
      refreshProcessExitCleanupRegistration()
    }

    public func exitSession() throws {
      guard sessionState.isEnabled else {
        return
      }
      let outputWriter = outputSession.writer
      let restorePlan = sessionState.restorePlan
      outputSession.reset()
      // A single deadline covers the active frame, pending frame, and reset
      // bytes. No writer survives this call to emit into the restored shell.
      let deadline = ContinuousClock.now + .milliseconds(250)
      outputWriter?.finishWithin(.milliseconds(250))
      var outputError: (any Error)?
      do {
        try outputWriter?.consumePendingError()
      } catch {
        // recovery-ok: thrown below, after the terminal is restored.
        outputError = error
      }
      do {
        if !restorePlan.outputAlreadyReset {
          let clear: String
          if restorePlan.readerMode {
            bottomRegion?.reset()
            clear = ""
          } else if let region = bottomRegion {
            clear = region.release(controller: controller, output: outputFileDescriptor)
          } else {
            clear = TerminalEscapeSequences.clearScreen + TerminalEscapeSequences.cursor(to: .zero)
          }
          let reset = restorePlan.resetOutput(
            endingSynchronizedOutput: outputWriter?.needsSynchronizedOutputReset == true)
          try controller.write(
            clear + reset, to: outputFileDescriptor,
            budget: TerminalWriteBudget(deadline: deadline))
          recordOutputReset()
        }
      } catch {
        // recovery-ok: thrown below, unless an earlier failure is.
        if outputError == nil { outputError = error }
      }

      // All writes have joined. A partial restore can already have cleared
      // O_NONBLOCK, so a later teardown retry must use the borrowed write policy.
      rawController = nil
      if let savedSnapshot = restorePlan.savedSnapshot {
        // Keep the fallback registered if restore fails. A caller can retry;
        // process exit still has the original snapshot in the meantime.
        try controller.restore(
          savedSnapshot,
          input: inputFileDescriptor, output: outputFileDescriptor)
      }
      if sessionState.ownsScreen { DiagnosticScreenOwnership.release(outputFileDescriptor) }
      _ = sessionState.deactivate()
      // A reattached session may be talking to a different terminal. Never
      // reuse its predecessor's pixel divisors, graphics or theme answers.
      if probesSessionCapabilities { capabilityProbe = .init() }
      if let outputError { throw outputError }
    }

    /// The failed entry throws its own error, which says nothing about a
    /// terminal that keeps the modes of the attempt.
    private func reportFailedRestore(_ error: any Error) {
      if let issue = RuntimeIssue.terminalRestoreFailed(error) { RuntimeIssueMailbox.record(issue) }
    }

    public func writeInvalidatingBaseline(_ output: String) throws {
      let deadline = ContinuousClock.now + .seconds(1)
      try drainPendingOutput(deadline: deadline)
      // Even a throwing controller may already have written a prefix.
      invalidateOutputState()
      if let region = bottomRegion, region.ownsRows || region.geometry?.insertion != nil {
        region.forgetFrame()
      }
      try controller.write(
        output, to: outputFileDescriptor, budget: TerminalWriteBudget(deadline: deadline))
    }

    /// Known nonpainting commands preserve the cell baseline only when the
    /// complete command reaches the terminal. A partial escape sequence makes
    /// subsequent output, and therefore the retained screen, unknowable.
    func writeControl(
      _ output: String, deadline: ContinuousClock.Instant = .now + .seconds(1)
    ) throws {
      try drainPendingOutput(deadline: deadline)
      do {
        try controller.write(
          output, to: outputFileDescriptor, budget: TerminalWriteBudget(deadline: deadline))
      } catch {
        invalidateOutputState()
        bottomRegion?.forgetFrame()
        throw error
      }
    }

    @discardableResult
    @MainActor
    public func writeClipboard(_ text: String) throws -> Bool {
      guard text.utf8.count <= TerminalClipboardTransfer.maximumBytes else {
        throw ClipboardFailure(.overWireBudget)
      }
      try writeControl(terminalClipboardSequence(for: text))
      return true
    }

    public func clearScreen() throws {
      if let region = bottomRegion {
        try region.apply(.clear, controller: controller, output: outputFileDescriptor)
        return
      }
      try writeInvalidatingBaseline(TerminalEscapeSequences.clearScreen)
    }

    public func moveCursor(to point: CellPoint) throws {
      if let region = bottomRegion {
        try region.apply(.move(point), controller: controller, output: outputFileDescriptor)
        return
      }
      try writeControl(TerminalEscapeSequences.cursor(to: point))
    }

    package func withCursorFocus(
      at point: CellPoint?, presenting frame: () throws -> HostOutputMetrics
    ) throws -> HostOutputMetrics {
      if let region = bottomRegion {
        let previous = region.frameCursor
        region.frameCursor = point
        defer { region.frameCursor = previous }
        return try frame()
      }
      let previous = frameCursorOutput
      frameCursorOutput = TerminalEscapeSequences.cursorFocus(to: point)
      defer { frameCursorOutput = previous }
      return try frame()
    }

    package func presentAccessibilityCursorFocus(at point: CellPoint?) throws {
      if let region = bottomRegion {
        try region.apply(.focus(point), controller: controller, output: outputFileDescriptor)
        return
      }
      let outputWriter = outputWriterIfNeeded()
      try consumePendingErrorInvalidatingOnFailure(outputWriter)
      outputWriter.submitSupplementalOutput(
        TerminalEscapeSequences.cursorFocus(to: point)
      )
    }

    public func setPointerHoverEnabled(_ enabled: Bool) throws {
      guard sessionState.pointerHoverEnabled != enabled else {
        return
      }

      if sessionState.isEnabled, sessionState.mouseCoordinateMode.reportsMouseInput,
        capabilityProfile.supportsMouseMotion
      {
        let sequence =
          if enabled {
            TerminalEscapeSequences.enableMouseReporting(
              mouseCoordinateMode: sessionState.mouseCoordinateMode,
              hoverEnabled: true
            )
          } else {
            TerminalEscapeSequences.disableAllMouseMotion
              + TerminalEscapeSequences.enableMouseReporting(
                mouseCoordinateMode: sessionState.mouseCoordinateMode,
                hoverEnabled: false
              )
          }
        try writeControl(sequence)
      }
      sessionState.pointerHoverEnabled = enabled
      refreshProcessExitCleanupRegistration()
    }

    @discardableResult
    public func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
      try present(
        surface,
        damage: nil
      )
    }

    @discardableResult
    package func present(
      _ surface: RasterSurface,
      damage: HostDamage?
    ) throws -> HostOutputMetrics {
      if let region = bottomRegion {
        guard hasInteractiveSession, !readerMode else { return .init() }
        let prepared = imageRenderer.preparedSurface(
          for: surface, capabilityProfile: capabilityProfile, graphicsCapabilities: .none,
          fallbackBackground: appearance.backgroundColor)
        let renderer = TerminalSurfaceRenderer(
          capabilityProfile: capabilityProfile, terminalBackgroundColor: appearance.backgroundColor)
        let metrics = try region.present(
          prepared, renderer: renderer, controller: controller, output: outputFileDescriptor,
          canSynchronize: sessionState.canSynchronizeBoundedOutput
        ) { pending in
          sessionState.boundedSyncPending = pending
          refreshProcessExitCleanupRegistration()
        }
        synchronizeReader()
        return metrics
      }
      try synchronizeOutputState()
      if !surface.imageAttachments.isEmpty, !capabilityProbe.hasProbedGraphicsCapabilities {
        try drainPendingOutput()
      }

      let graphicsCapabilities = resolvedGraphicsCapabilities(
        probingProtocols: !surface.imageAttachments.isEmpty
      )
      let preparedSurface = imageRenderer.preparedSurface(
        for: surface,
        capabilityProfile: capabilityProfile,
        graphicsCapabilities: graphicsCapabilities,
        fallbackBackground: appearance.backgroundColor
      )
      // The frame's scroll-translation candidate (R2.2), resolved through the
      // same one-shot trust latch as the damage hint and at the same point —
      // before the latch re-arms below. The planner verifies it cell-for-cell
      // against the written baseline before any scroll-region bytes exist
      // (R2.3); the latch alone already discards it on the recovery frame
      // after a writer drop.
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
      let cursorOutput = outputSession.cursorOutput(requested: frameCursorOutput)
      outputSession.requestedDamageTrustsBaseline = true

      let emissionBuilder = TerminalOutputEmissionBuilder(
        capabilityProfile: capabilityProfile,
        usesTerminalEditOperations: usesTerminalEditOperations,
        imageRenderer: imageRenderer,
        fallbackBackground: appearance.backgroundColor,
        terminalBackgroundColor: appearance.backgroundColor
      )
      // Bind to locals: passing two `inout` arguments both derived from
      // `outputSession` would overlap and trap on exclusive access.
      // The pre-submission values also feed the in-flight snapshot, restored
      // if this frame is later dropped without reaching the terminal.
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
        cursorOutput: cursorOutput,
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
        outputWriterIfNeeded().submit(
          .init(
            sequence: sequence,
            output: bufferedOutput,
            frameOrdinal: PresentingFrameOrdinal.current,
            submittedAt: .now()
          )
        )
      } else {
        // Nothing was emitted, so this surface is cell-identical to the
        // written baseline — adopt it as the baseline directly.
        outputSession.lastWrittenSurface = preparedSurface
      }

      return emission.metrics(
        for: plan,
        output: bufferedOutput,
        usedSynchronizedOutput: usedSynchronizedOutput
      )
    }

    package func drainPendingOutput(deadline: ContinuousClock.Instant = .now + .seconds(1))
      throws
    {
      guard let outputWriter = outputSession.writer else {
        return
      }

      outputWriter.finishWithin(ContinuousClock.now.duration(to: deadline))
      outputSession.reconcile(
        lastCommittedSequence: outputWriter.lastCommittedSequence()
      )
      try consumePendingErrorInvalidatingOnFailure(outputWriter)
    }

    private func synchronizeOutputState() throws {
      guard let outputWriter = outputSession.writer else {
        return
      }

      outputSession.reconcile(
        lastCommittedSequence: outputWriter.reconcileBeforePlanning()
      )
      try consumePendingErrorInvalidatingOnFailure(outputWriter)
    }

    private func consumePendingErrorInvalidatingOnFailure(
      _ outputWriter: TerminalOutputWriter
    ) throws {
      do {
        try outputWriter.consumePendingError()
      } catch {
        // A failed write leaves the terminal contents unknowable; the next
        // present must rebuild from scratch.
        outputSession.invalidateRetainedState()
        throw error
      }
    }

    private func outputWriterIfNeeded() -> TerminalOutputWriter {
      if let outputWriter = outputSession.writer {
        return outputWriter
      }

      let outputWriter = TerminalOutputWriter(
        controller: controller,
        outputFileDescriptor: outputFileDescriptor,
        writeSink: ProfilingRegistry.shared.outputWriteSink
      )
      outputSession.writer = outputWriter
      return outputWriter
    }

    private func invalidateOutputState() {
      outputSession.invalidateRetainedState()
    }

    var hasProgress: Bool { sessionState.progress != nil }

    func setProgress(_ sequence: String?) throws {
      guard sessionState.progress != sequence, hasInteractiveSession, !readerMode else { return }
      if let sequence {
        let first = sessionState.progress == nil
        sessionState.progress = sequence
        if first { refreshProcessExitCleanupRegistration() }
        try writeControl(sequence)
      } else {
        try writeControl(TerminalEscapeSequences.clearProgress)
        sessionState.progress = nil
        refreshProcessExitCleanupRegistration()
      }
    }

    func refreshProgress() throws {
      guard let sequence = sessionState.progress, hasInteractiveSession, !readerMode else { return }
      try writeControl(sequence)
    }

    var windowIsFocused: Bool { sessionState.windowIsFocused }

    /// Only the device that negotiated these notifications may act on them.
    /// Read colours through the existing suspended reader, preserving any
    /// keystrokes interleaved with the OSC replies.
    func acceptTerminalNotice(_ event: InputEvent) -> Bool {
      guard hasInteractiveSession, !readerMode else { return false }
      switch event {
      case .terminalFocusChanged(let focused) where capabilityProfile.reportsWindowFocus:
        guard focused != sessionState.windowIsFocused else { return false }
        sessionState.windowIsFocused = focused
        return true
      case .terminalThemeChanged where capabilityProfile.reportsThemeChanges:
        let previous = appearance
        capabilityProbe.hasProbedAppearance = false
        refreshAppearanceIfNeeded()
        if appearance != previous {
          invalidateOutputState()
          return true
        }
        return false
      default: return false
      }
    }

    private func refreshAppearanceIfNeeded() {
      guard !capabilityProbe.hasProbedAppearance, hasInteractiveSession,
        environment["TERM"]?.lowercased() != "dumb"
      else {
        return
      }
      capabilityProbe.hasProbedAppearance = true

      appearance = TerminalAppearance.detect(
        environment: environment,
        capabilityProfile: capabilityProfile,
        queryColor: { [weak self] query in
          guard let self else {
            return nil
          }
          return try self.performAppearanceQuery(query)
        }
      )
    }

    private func performAppearanceQuery(
      _ query: TerminalAppearanceQuery
    ) throws -> Color? {
      try withInputSuspensionGate {
        try performAppearanceQueryOnUncontendedDescriptor(query)
      }
    }

    private func performAppearanceQueryOnUncontendedDescriptor(
      _ query: TerminalAppearanceQuery
    ) throws -> Color? {
      guard inputSuspensionGate?.hasIncompleteEnvelope != true else { return nil }
      try writeControl(query.request)
      var scanner = TerminalInputParser()
      scanner.appearanceQuery = query
      var buffer: [UInt8] = []
      // Preserve the old four-poll byte and time limits across split reads.
      let deadline = ContinuousClock.now + .milliseconds(160)
      while buffer.count < 1_024 {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { break }
        let milliseconds = Int(remaining.components.attoseconds / 1_000_000_000_000_000)
        let bytes = try controller.read(
          from: inputFileDescriptor,
          maxBytes: min(256, 1_024 - buffer.count),
          timeoutMilliseconds: min(40, max(1, milliseconds))
        )
        guard !bytes.isEmpty else { break }
        inputSuspensionGate?.replayProbeInput(bytes)
        buffer.append(contentsOf: bytes)
        _ = scanner.feed(bytes)
        if scanner.appearanceReply != nil { break }
      }

      if let response = scanner.appearanceReply {
        if let color = query.parseColor(from: response) { return color }
        RuntimeIssueMailbox.record(
          RuntimeIssue(
            severity: .warning, code: .Terminal.unreadableReply, origin: .terminal,
            message: "The terminal answered a color query with a value that is not a color.",
            detail: response))
      }
      noteUnansweredQuery(query, reply: buffer)
      return nil
    }

    private func refreshProcessExitCleanupRegistration() {
      sessionState.refreshProcessExitCleanupRegistration(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor
      )
    }

  }
#endif

func fullRepaintWriteSteps(
  for surface: RasterSurface,
  capabilityProfile: TerminalCapabilityProfile,
  terminalBackgroundColor: Color? = nil
) -> [String] {
  let renderer = TerminalSurfaceRenderer(
    capabilityProfile: capabilityProfile,
    terminalBackgroundColor: terminalBackgroundColor
  )
  var writeSteps: [String] = []

  for rowIndex in 0..<max(0, surface.size.height) {
    let row = rowIndex < surface.cells.count ? surface.cells[rowIndex] : []
    let renderedRow = renderer.renderRow(
      Array(row.prefix(max(0, surface.size.width))), terminalRow: rowIndex)
    guard !renderedRow.isEmpty else {
      continue
    }

    if rowIndex > 0 {
      writeSteps.append(
        "\u{001B}[\(max(1, rowIndex + 1));1H"
      )
    }
    writeSteps.append(renderedRow)
  }

  return writeSteps
}

func fullRepaintBytesWritten(
  writeSteps: [String],
  origin: CellPoint
) -> Int {
  let cursorSequence = TerminalEscapeSequences.cursor(to: origin)
  return TerminalEscapeSequences.clearScreen.utf8.count
    + cursorSequence.utf8.count
    + writeSteps.reduce(0) { partial, writeStep in
      partial + writeStep.utf8.count
    }
}

package func currentProcessEnvironment() -> [String: String] {
  #if canImport(WASILibc)
    var environment: [String: String] = [:]

    for key in [
      "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "COLORTERM", "LANG", "LC_ALL", "LC_CTYPE",
      "COLORFGBG", SwiftTUIEnvironmentVariable.canvasGlyphs.rawValue,
    ] {
      if let value = environmentValue(named: key) {
        environment[key] = value
      }
    }

    return environment
  #elseif canImport(ucrt)
    // Screen capabilities come from the console API. Keep connection
    // identity for probe policy and remote clipboard isolation.
    var environment: [String: String] = [:]
    for key in [
      "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TMUX", "STY", "SSH_CLIENT", "SSH_CONNECTION",
      "SSH_TTY", "REMOTEHOST", SwiftTUIEnvironmentVariable.canvasGlyphs.rawValue,
      SwiftTUIEnvironmentVariable.kittyKeyboard.rawValue,
    ] {
      environment[key] = FeatureFlags.environmentValue(named: key)
    }
    return environment
  #else
    var environment: [String: String] = [:]
    let processEnvironment = unsafe environ
    var index = 0

    while let entry = unsafe processEnvironment[index] {
      defer { index += 1 }

      guard let assignment = unsafe String(validatingCString: entry),
        let separator = assignment.firstIndex(of: "=")
      else {
        continue
      }

      let key = String(assignment[..<separator])
      let value = String(assignment[assignment.index(after: separator)...])
      environment[key] = value
    }

    return environment
  #endif
}

#if canImport(WASILibc)
  private func environmentValue(
    named key: String
  ) -> String? {
    key.withCString { cKey in
      guard let rawValue = unsafe getenv(cKey) else {
        return nil
      }
      return unsafe String(cString: rawValue)
    }
  }
#endif

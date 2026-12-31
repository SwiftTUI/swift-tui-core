@_spi(Launch) import SwiftTUIRuntime

#if os(Linux)
  import FoundationEssentials
#else
  import Foundation
#endif

// The sigaction-based vendor module carries CrashSignalHandler; its edge is
// platform-conditional (it can never build on Windows).
#if os(macOS) || os(iOS) || os(Linux)
  import SwiftTUIVendorUnixSignals
#elseif os(Windows)
  import SwiftTUITerminalCrashSupport
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(ucrt)
  import CRT
#endif

/// Acquires only the process terminal. The run loop owns balanced session entry and exit.
@MainActor
enum PrimaryTerminal {
  static func makeResources(
    configuration: RuntimeConfiguration, selection: SelectedWindowScene
  ) -> SceneSessionResources {
    // Keep diagnostics off the terminal even before the first frame is presented.
    DiagnosticScreenOwnership.protectTerminal(of: STDOUT_FILENO)
    DebugBundle.prepareIfNeeded(configuration: configuration)
    let frameSink = frameDiagnosticsPath(configuration: configuration).flatMap {
      FrameDiagnosticsFileSink(path: $0)
    }
    let environment = ProcessInfo.processInfo.environment
    #if os(Windows)
      let isTTY = _isatty(STDOUT_FILENO) != 0
    #else
      let isTTY = isatty(STDOUT_FILENO) != 0
    #endif
    let capabilityProfile = TerminalCapabilityProfile.detect(
      environment: environment,
      isTTY: isTTY
    )
    .applying(configuration)
    let terminalHost = POSIXTerminalHost(detectedCapabilityProfile: capabilityProfile)
    if configuration.output == .tui {
      terminalHost.configurePlacement(selection.placement, window: selection.identifier)
    }
    RunLog.current.noteForDebugRun(
      "terminal: size=\(terminalHost.surfaceSize) capabilities=\(capabilityProfile)")
    #if os(Windows)
      terminalHost.crashResetChanged = { bytes in
        bytes.withUnsafeBufferPointer { unsafe stui_crash_update_reset($0.baseAddress, $0.count) }
      }
    #elseif os(macOS) || os(iOS) || os(Linux)
      terminalHost.crashResetChanged = CrashSignalHandler.updateResetBytes
    #endif
    let inputReader = InputReader()
    // The capability probes read the same input descriptor the reader's
    // dispatch source owns; the gate suspends the reader for each probe's
    // write→read cycle so the reply cannot be consumed by the reader (F42).
    terminalHost.inputSuspensionGate = inputReader
    #if canImport(ucrt)
      // Windows has no SIGWINCH: resize arrives as records in the console
      // input queue, which the reader's pump owns. Route it through the
      // injectable signal reader so the run loop's existing "SIGWINCH"
      // dispatch serves both platforms.
      let windowsSignalReader = InProcessSignalReader()
      inputReader.setWindowsResizeObserver { [windowsSignalReader] in
        windowsSignalReader.send(.windowChange)
      }
      let sessionSignalReader: (any SignalReading)? = windowsSignalReader
    #elseif os(macOS) || os(Linux)
      let sessionSignalReader =
        isTTY && isatty(STDIN_FILENO) != 0
        ? SignalReader.interactiveTerminal() : defaultSignalReader()
    #else
      let sessionSignalReader = defaultSignalReader()
    #endif
    let resources = SceneSessionResources(
      host: terminalHost,
      terminalInputReader: inputReader,
      signalReader: sessionSignalReader,
      frameSink: frameSink,
      runtimeConfiguration: configuration
    )
    // Windows plan Stage 6 item 9: a below-floor main-thread stack reserve
    // silently degrades the engine — debug builds must say so, loudly,
    // with the /STACK remedy. Nil everywhere else.
    if let stackFloorIssue = WindowsStackFloorDiagnostic.sessionIssue() {
      RuntimeIssueSink.runLog.report(stackFloorIssue)
    }
    return resources
  }

  static func run(
    signalReader: (any SignalReading)?,
    session: @MainActor () async throws -> RunLoopResult<SceneSessionState>
  ) async throws -> RunLoopResult<SceneSessionState> {
    try Task.checkCancellation()
    installCrashGuard()
    defer {
      #if os(macOS) || os(iOS) || os(Linux)
        CrashSignalHandler.uninstall()
      #elseif os(Windows)
        stui_windows_crash_uninstall()
      #endif
    }
    // Arm the OS signal sources before the session renders its first
    // frame: when registration instead rides the run loop's lazy startup
    // path it races the initial render, and a SIGTERM/SIGINT landing in
    // that window is discarded by the kernel.
    if let armableSignalReader = signalReader as? any SignalSourceArming {
      await armableSignalReader.armSignalSources()
    }
    try Task.checkCancellation()
    return try await session()
  }

  /// Installs the crash signal handler so that fatal signals (SIGABRT, SIGSEGV,
  /// etc.) reset the terminal before the process dies.
  ///
  /// Only meaningful for the primary scene, which owns the real tty via stdio.
  private static func installCrashGuard() {
    #if os(macOS) || os(iOS) || os(Linux)
      installPOSIXCrashGuard()
    #elseif os(Windows)
      stui_windows_crash_install()
    #endif
  }

  #if os(macOS) || os(iOS) || os(Linux)
    private static func installPOSIXCrashGuard() {
      // Read the current terminal attributes before the session enters raw mode.
      // These are the attributes we want to restore on crash.
      var savedTermios = termios()
      let hasTermios = unsafe tcgetattr(STDIN_FILENO, &savedTermios) == 0

      let resetAction = CrashSignalHandler.ResetAction(
        outputFileDescriptor: STDOUT_FILENO,
        resetBytes: [],
        termiosFileDescriptor: hasTermios ? STDIN_FILENO : nil,
        savedTermios: hasTermios ? savedTermios : nil
      )
      CrashSignalHandler.install(
        for: CrashSignalHandler.fatalSignals,
        reset: resetAction
      )
    }
  #endif

  /// Where the frame diagnostics table goes: `frame-diagnostics.tsv` in the
  /// debug bundle or in the run's directory. `nil` unless `SWIFTTUI_TRACE`
  /// arms the `frame-diagnostics` trace, or `--debug` does.
  static func frameDiagnosticsPath(
    configuration: RuntimeConfiguration,
    selection: DebugTraceSelection = .current
  ) -> String? {
    guard configuration.debug || selection.isArmed(.frameDiagnostics) else { return nil }
    return DebugLogRouter.traceFilePath(fileName: "frame-diagnostics.tsv")
  }
}

#if !canImport(WASILibc)
  public import SwiftTUICore

  /// The process's own terminal: standard input and standard output.
  ///
  /// Raw mode and the alternate screen are scoped to one
  /// ``TerminalSession/run(on:)``: they are entered when the run starts and
  /// restored before it returns, including when it throws or is cancelled.
  ///
  /// A session runs this transport on the native terminal host, which keeps
  /// the capability probes, clipboard and pixel mouse coordinates. Resize
  /// comes from the host's signal source: `App.main` installs the process
  /// signal handlers (`SIGWINCH`, `SIGINT`, `SIGTERM`); a transport created
  /// with ``init(capabilities:)`` elsewhere polls the window size instead,
  /// and leaves `SIGINT`/`SIGTERM` at their default dispositions (Ctrl-C
  /// still reaches the session as input while raw mode is on). On Windows,
  /// resize always arrives through the console input queue.
  ///
  /// The byte-level requirements work on their own too: ``events()`` reads
  /// standard input and reports window-size changes, and ``write(_:)``
  /// writes standard output. They do not change the terminal mode.
  ///
  /// Unavailable on WASI, which has no local terminal device.
  public struct StandardIOTransport: TerminalTransport {
    /// Builds the run's signal reader. `nil` selects the transport's own
    /// resize source.
    package typealias SignalReaderFactory = @Sendable () -> (any SignalReading)?

    /// The terminal capabilities, detected from the process environment when
    /// not given explicitly.
    public let capabilities: TerminalCapabilityProfile

    let inputFileDescriptor: Int32
    let outputFileDescriptor: Int32
    let fallbackSize: CellSize
    let controller: any TerminalControlling
    let signalReaderFactory: SignalReaderFactory?

    /// Creates a transport for the process's standard input and output.
    ///
    /// - Parameter capabilities: Overrides capability detection.
    public init(capabilities: TerminalCapabilityProfile? = nil) {
      self.init(capabilities: capabilities, signalReaderFactory: nil)
    }

    /// Creates a standard-I/O transport whose native runs take their signal
    /// reader from `signalReaderFactory`, called once per run. The CLI host
    /// passes its POSIX signal reader here (it lives in a module the runtime
    /// cannot import).
    package init(
      capabilities: TerminalCapabilityProfile? = nil,
      signalReaderFactory: SignalReaderFactory?
    ) {
      self.init(
        capabilities: capabilities,
        inputFileDescriptor: 0,
        outputFileDescriptor: 1,
        fallbackSize: CellSize(width: 80, height: 24),
        controller: PlatformTerminalController.make(),
        signalReaderFactory: signalReaderFactory
      )
    }

    /// Creates a transport over arbitrary descriptors and controller, for
    /// tests.
    package init(
      capabilities: TerminalCapabilityProfile? = nil,
      inputFileDescriptor: Int32,
      outputFileDescriptor: Int32,
      fallbackSize: CellSize = CellSize(width: 80, height: 24),
      controller: any TerminalControlling,
      signalReaderFactory: SignalReaderFactory? = nil
    ) {
      self.capabilities =
        capabilities
        ?? TerminalCapabilityProfile.detect(
          environment: currentProcessEnvironment(),
          isTTY: controller.isATTY(outputFileDescriptor)
        )
      self.inputFileDescriptor = inputFileDescriptor
      self.outputFileDescriptor = outputFileDescriptor
      self.fallbackSize = fallbackSize
      self.controller = controller
      self.signalReaderFactory = signalReaderFactory
    }

    /// The output terminal's current size, or 80×24 when standard output is
    /// not a terminal.
    public var initialSize: CellSize {
      currentWindowSize(controller, outputFileDescriptor) ?? fallbackSize
    }

    /// Standard input as `.input` chunks and window-size changes as
    /// `.resize`, until end of input or cancellation of the iterating task.
    ///
    /// The sequence polls without blocking a thread: 1 ms between polls while
    /// input arrives, backing off to 8 ms while idle. The first `.resize` is
    /// the first size that differs from the size when `events()` was called.
    public func events() -> some AsyncSequence<TerminalEvent, Never> {
      StandardIOEventSequence(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        controller: controller,
        baselineSize: currentWindowSize(controller, outputFileDescriptor)
      )
    }

    /// Writes `bytes` to standard output, in full, before returning. A
    /// closed terminal (`EIO`/`EPIPE`) is not an error: the run ends through
    /// end of input instead.
    public func write(_ bytes: [UInt8]) async throws {
      try controller.write(bytes: bytes, to: outputFileDescriptor)
    }

    /// Enters raw mode on the transport's descriptors for the duration of
    /// `body` and restores the previous mode afterwards, including when
    /// `body` throws or its task is cancelled. Native runs do not need this:
    /// the terminal host scopes raw mode itself.
    package func withRawMode<Result>(
      _ body: () async throws -> Result
    ) async throws -> Result {
      let snapshot = try controller.enterRawMode(
        input: inputFileDescriptor,
        output: outputFileDescriptor
      )
      do {
        let result = try await body()
        try controller.restore(
          snapshot,
          input: inputFileDescriptor,
          output: outputFileDescriptor
        )
        return result
      } catch {
        // recovery-ok: the error of `body` is thrown, and it came first.
        try? controller.restore(
          snapshot,
          input: inputFileDescriptor,
          output: outputFileDescriptor
        )
        throw error
      }
    }
  }

  extension StandardIOTransport: NativeTerminalTransport {
    /// Builds the CLI primary-scene resources: a `TerminalHost` on the
    /// transport's descriptors (raw mode, alternate screen and capability
    /// probes scoped to the run loop), an `InputReader` that the host
    /// suspends around its probes, and the run's signal reader.
    ///
    /// The capability profile has `runtimeConfiguration` applied. An empty
    /// `environment` means the process environment.
    package func makeNativeSessionResources(
      runtimeConfiguration: RuntimeConfiguration,
      environment: [String: String]
    ) throws -> SceneSessionResources {
      let terminalHost = POSIXTerminalHost(
        inputFileDescriptor: inputFileDescriptor,
        outputFileDescriptor: outputFileDescriptor,
        fallbackSize: fallbackSize,
        controller: controller,
        usesNativeAccessibilityPreferences: true,
        capabilityProfile: capabilities.applying(runtimeConfiguration),
        environment: environment.isEmpty ? nil : environment
      )
      let inputReader = InputReader(fileDescriptor: inputFileDescriptor)
      // The capability probes read the same input descriptor as the reader;
      // the gate suspends the reader for each probe's write→read cycle (F42).
      terminalHost.inputSuspensionGate = inputReader
      let resources = SceneSessionResources(
        host: terminalHost,
        terminalInputReader: inputReader,
        signalReader: makeSignalReader(inputReader: inputReader),
        runtimeConfiguration: runtimeConfiguration
      )
      resources.runtimeIssueSink = .runLog
      return resources
    }

    private func makeSignalReader(inputReader: InputReader) -> any SignalReading {
      #if canImport(ucrt)
        // Windows has no SIGWINCH: resize arrives as records in the console
        // input queue, which the reader's pump owns.
        let signalReader = InProcessSignalReader()
        inputReader.setWindowsResizeObserver { [signalReader] in
          signalReader.send(.windowChange)
        }
        return signalReader
      #else
        if let signalReader = signalReaderFactory?() {
          return signalReader
        }
        return WindowSizePollingSignalReader(
          controller: controller,
          outputFileDescriptor: outputFileDescriptor
        )
      #endif
    }
  }
#endif

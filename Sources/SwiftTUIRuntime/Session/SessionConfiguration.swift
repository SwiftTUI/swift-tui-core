/// Settings for one ``TerminalSession``.
///
/// Frame-tail placement, runtime options, the connected terminal's
/// environment, and the session's frame clock.
public struct SessionConfiguration: Sendable, Equatable {
  /// Where the session runs each frame's tail (layout through raster):
  /// inline on the session's isolation, or on a shared task executor.
  /// See ``FrameTailPolicy``.
  public var frameTail: FrameTailPolicy

  /// Runtime options (debug overlays, output mode, diagnostics). The same
  /// value the command-line runner resolves from arguments and environment.
  public var runtime: RuntimeConfiguration

  /// Environment variables of the connected terminal, used for capability
  /// and appearance detection and exposed to views through the session's
  /// environment snapshot. For a remote client these are the variables the
  /// client sent (for example SSH `env` requests), not the server's.
  public var environment: [String: String]

  /// A stable name for diagnostics and frame traces. `nil` derives one from
  /// the scene.
  public var name: String?

  public init(
    frameTail: FrameTailPolicy = .default,
    runtime: RuntimeConfiguration = .default,
    environment: [String: String] = [:],
    name: String? = nil,
    clock: any Clock<Duration> & Sendable = ContinuousClock(),
    frameInterval: Duration = .milliseconds(33)
  ) {
    self.frameTail = frameTail
    self.runtime = runtime
    self.environment = environment
    self.name = name
    self.clock = clock
    self.frameInterval = frameInterval
  }

  /// The default configuration.
  public static var `default`: Self { Self() }

  /// The clock the session's frames run on: the frame instant that
  /// animations and scroll momentum read, their deadlines, the run loop's
  /// deadline wakes, and its between-frame readiness probes.
  ///
  /// The default is a `ContinuousClock`. A test can pass a manually stepped
  /// clock to drive animations deterministically. Input timestamps and
  /// terminal I/O timeouts stay on the wall clock: they describe the real
  /// world, not the frame. Equality compares the clock's type only.
  public var clock: any Clock<Duration> & Sendable

  /// The cadence of frame-driven work: one animation or scroll-momentum
  /// step per interval while it is active. Default 33 ms (about 30 frames
  /// per second). A session replaces an interval of 0 or less with the default
  /// and reports a ``RuntimeIssue``.
  public var frameInterval: Duration

  /// The interval a session uses: ``frameInterval``, or the default when it is
  /// not above 0.
  var usableFrameInterval: Duration {
    frameInterval > .zero ? frameInterval : .milliseconds(33)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.frameTail == rhs.frameTail && lhs.runtime == rhs.runtime
      && lhs.environment == rhs.environment && lhs.name == rhs.name
      && type(of: lhs.clock) == type(of: rhs.clock) && lhs.frameInterval == rhs.frameInterval
  }
}

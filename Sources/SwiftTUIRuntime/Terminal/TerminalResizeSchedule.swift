#if !canImport(WASILibc)
  import SwiftTUICore

  /// Only the device write waits. The scene and its companion keep consuming input
  /// and producing frames while the old terminal coordinates are inadmissible.
  final class TerminalResizeSchedule {
    // A quiet window spans both 25 ms and 50 ms drag events. The ceiling gives
    // feedback during a continuous drag, at most once per burst of that length.
    static let quiet: Duration = .milliseconds(75)
    static let maximumWait: Duration = .milliseconds(275)

    private struct Sample: Equatable {
      let physical: CellSize?
      let revision: UInt64
    }

    private var sample: Sample?
    private var clock: (() -> MonotonicInstant)?
    private var burstStart: MonotonicInstant?
    private(set) var nextWake: MonotonicInstant?

    /// A direct raster sink without a frame driver has no way to service a timer.
    /// Enable deferral only while an interactive run loop owns the terminal.
    func start(clock: @escaping () -> MonotonicInstant) {
      self.clock = clock
    }

    func observe(physical: CellSize?, revision: UInt64) {
      guard let clock else { return }
      let size = physical.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
      let current = Sample(physical: size, revision: revision)
      defer { sample = current }
      if size == nil {
        // A zero or failed ioctl need not be followed by another SIGWINCH.
        let now = clock()
        if burstStart == nil { burstStart = now }
        if nextWake.map({ $0 <= now }) ?? true {
          nextWake = now.advanced(by: Self.quiet)
        }
      } else if let sample, sample != current {
        // Even a same-size round trip can have reflowed the normal buffer.
        let now = clock()
        let start = burstStart ?? now
        burstStart = start
        nextWake = min(now.advanced(by: Self.quiet), start.advanced(by: Self.maximumWait))
      } else if burstStart == nil, let nextWake, nextWake <= clock() {
        // The verification sample matched. Ordinary redraws must not extend it.
        self.nextWake = nil
      }
    }

    var canPresent: Bool {
      guard let clock, burstStart != nil, let nextWake else { return true }
      return sample?.physical != nil && clock() >= nextWake
    }

    /// A resize can race the write after the old burst has reached its ceiling.
    /// Count even an unconfirmed reservation against the next burst's budget.
    func willWrite() {
      if burstStart != nil { burstStart = clock?() }
    }

    func didPresent() {
      guard let clock, burstStart != nil else { return }
      burstStart = nil
      // Remeasure once for a late ioctl change, even if no more input arrives.
      nextWake = clock().advanced(by: Self.quiet)
    }

    func cancel() {
      sample = nil
      clock = nil
      burstStart = nil
      nextWake = nil
    }
  }
#endif

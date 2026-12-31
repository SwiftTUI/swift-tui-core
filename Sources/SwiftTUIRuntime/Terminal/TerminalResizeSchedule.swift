#if !canImport(WASILibc)
  import SwiftTUICore

  /// Only the device write waits. The scene and its companion keep consuming input
  /// and producing frames while the old terminal coordinates are inadmissible.
  final class TerminalResizeSchedule {
    // Every intermediate reservation can leave another copy in the normal
    // buffer. Wait for the last change, even during a prolonged drag.
    static let quiet: Duration = .milliseconds(200)
    private static let recheck: Duration = .milliseconds(75)

    private struct Sample: Equatable {
      let physical: CellSize?
      let revision: UInt64
    }

    private var sample: Sample?
    private var clock: (() -> MonotonicInstant)?
    private var awaitingPresentation = false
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
        awaitingPresentation = true
        if sample?.physical != nil || (nextWake ?? now) <= now {
          nextWake = now.advanced(by: Self.recheck)
        }
      } else if let sample, sample != current {
        // Even a same-size round trip can have reflowed the normal buffer.
        awaitingPresentation = true
        nextWake = clock().advanced(by: Self.quiet)
      } else if !awaitingPresentation, let nextWake, nextWake <= clock() {
        // The verification sample matched. Ordinary redraws must not extend it.
        self.nextWake = nil
      }
    }

    var canPresent: Bool {
      guard let clock, awaitingPresentation, let nextWake else { return true }
      return sample?.physical != nil && clock() >= nextWake
    }

    func didPresent() {
      guard let clock, awaitingPresentation else { return }
      awaitingPresentation = false
      // Remeasure once for a late ioctl change, even if no more input arrives.
      nextWake = clock().advanced(by: Self.recheck)
    }

    func cancel() {
      sample = nil
      clock = nil
      awaitingPresentation = false
      nextWake = nil
    }
  }
#endif

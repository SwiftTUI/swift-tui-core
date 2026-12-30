/// A host's synchronous entry into the event pump of the session it runs.
///
/// Input and signal callbacks can fire on any thread. They only put the event
/// into the pump buffer and yield a wake into the pump's bounded wake stream;
/// they never render. A host that must see the frame for its input before its
/// own call returns (the Android host, whose main executor only runs when the
/// Kotlin render poll drains it) calls ``pumpPendingEvents()`` from its own
/// main-actor entry point after it hands the input over. The run loop then
/// drains the pump and renders on the caller's turn, with no isolation bridge.
///
/// ``RunLoop/run()`` installs the pump while a session with
/// `renderMode == .sync` runs and removes it when the session ends. Without an
/// installed pump the call does nothing, and the run loop serves the wake on
/// its next turn.
package final class SynchronousEventPumpDriver {
  private var pump: (() -> Void)?
  private var generation: UInt64 = 0

  package init() {}

  /// Whether a running session has installed its pump.
  package var isInstalled: Bool { pump != nil }

  /// Drains and renders whatever the running session's pump holds, now.
  package func pumpPendingEvents() {
    pump?()
  }

  /// Installs `pump` and returns a token that ``uninstall(_:)`` must present,
  /// so a session that ends after the next one started cannot remove the
  /// newer session's pump.
  func install(_ pump: @escaping () -> Void) -> UInt64 {
    generation &+= 1
    self.pump = pump
    return generation
  }

  func uninstall(_ token: UInt64) {
    guard generation == token else { return }
    pump = nil
  }
}

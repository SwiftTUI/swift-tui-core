@_spi(Testing) package import SwiftTUIRuntime
import Synchronization

/// The profiling product's run-loop progress event log. This is the perf half
/// of the old probe: it conforms to the runtime's ``RunLoopProgressObserver``
/// and retains every forwarded event. Install it into
/// `ProfilingRegistry.shared.progressObserver` to begin capturing; the runtime
/// keeps its own quiescence/await mechanism independently.
package final class RunLoopProgressLog: RunLoopProgressObserver {
  private let recorded = Mutex<[RunLoopProgressEvent]>([])

  package init() {}

  package var events: [RunLoopProgressEvent] {
    recorded.withLock { $0 }
  }

  package func record(_ event: RunLoopProgressEvent) {
    recorded.withLock { $0.append(event) }
  }

  package func clear() {
    recorded.withLock { $0.removeAll(keepingCapacity: true) }
  }

  /// Installs this log as the active progress observer and returns it for
  /// convenience.
  @discardableResult
  package static func install() -> RunLoopProgressLog {
    let log = RunLoopProgressLog()
    ProfilingRegistry.shared.progressObserver = log
    return log
  }
}

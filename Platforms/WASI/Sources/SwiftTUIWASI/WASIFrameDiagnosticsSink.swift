@_spi(Launch) import SwiftTUIRuntime

/// Forwards per-frame diagnostics over the host wire to the browser.
/// It derives the rich record from the runtime's neutral ``RuntimeFrameSample``
/// so the runtime carries no diagnostics logger of its own.
final class WASIFrameDiagnosticsSink: FrameDiagnosticSink {
  private let notify: @Sendable (FrameDiagnosticRecord) -> Void

  init(notify: @escaping @Sendable (FrameDiagnosticRecord) -> Void) {
    self.notify = notify
  }

  func record(_ sample: RuntimeFrameSample) {
    notify(FrameRecordDerivation.record(from: sample))
  }
}

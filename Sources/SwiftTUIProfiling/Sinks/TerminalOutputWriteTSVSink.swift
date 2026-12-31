@_spi(Launch) public import SwiftTUIRuntime
import Synchronization

/// Appends one tab-separated row per terminal write submission to a file, the
/// `presents.tsv` sibling of `frame-diagnostics.tsv`.
///
/// The frame row is emitted at commit, but the `write(2)` that puts its bytes
/// on the wire completes later on the output writer's queue. Rather than
/// delay the frame row, write completion lands here and joins back on `frame`.
///
/// Unlike ``TSVFileSink`` this is not main-actor-isolated: submission and
/// supersession are recorded on the main actor, completion on the writer
/// queue. A mutex guards the descriptor and the lazy header so rows from both
/// never interleave mid-line.
@_spi(Launch) public final class TerminalOutputWriteTSVSink: TerminalOutputWriteSink {
  @_spi(Launch) public static let headerFields = [
    "frame",
    "submitted_ms",
    "written_ms",
    "write_ms",
    "bytes",
    "outcome",
    "executor_hops",
  ]

  private struct State {
    var headerWritten = false
  }

  private let file: ProfileOutputFile
  private let state = Mutex(State())

  @_spi(Launch) public init?(path: String) {
    guard let file = ProfileOutputFile(path: path) else { return nil }
    self.file = file
  }

  @_spi(Launch) public func record(_ sample: TerminalOutputWriteSample) {
    let writeDuration = sample.writtenAt.map { sample.submittedAt.duration(to: $0) }
    let row = [
      String(sample.frame),
      formatMs(sample.submittedAt.offset),
      sample.writtenAt.map { formatMs($0.offset) } ?? "-",
      formatMs(writeDuration),
      String(sample.bytes),
      sample.outcome.rawValue,
      sample.executorHops.map(String.init) ?? "-",
    ].joined(separator: "\t")

    state.withLock { state in
      if !state.headerWritten {
        file.writeLine(Self.headerFields.joined(separator: "\t"))
        state.headerWritten = true
      }
      file.writeLine(row)
    }
  }

  /// Milliseconds with two fractional digits, matching `frame-diagnostics.tsv`'s duration
  /// columns so the two files reduce with one parser.
  private func formatMs(_ duration: Duration?) -> String {
    FrameDiagnosticsTSVFormatting.formatMs(duration)
  }
}

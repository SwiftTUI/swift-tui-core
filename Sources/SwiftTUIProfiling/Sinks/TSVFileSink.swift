@_spi(Launch) public import SwiftTUIRuntime

/// Frame sink that appends one tab-separated record per frame to a file,
/// reincarnating the legacy `FrameDiagnosticsLogger`'s output on the neutral
/// ``FrameDiagnosticSink`` contract.
/// The sink writes the header row before the first record.
/// It flushes each line immediately.
/// Thus, the file stays current if the process stops.
///
/// File I/O is unavailable on WASI, where `init(path:)` fails just as the
/// legacy logger did.
@MainActor
@_spi(Launch) public final class TSVFileSink: FrameDiagnosticSink {
  private let file: ProfileOutputFile
  private var headerWritten = false

  @_spi(Launch) public init?(path: String) {
    guard let file = ProfileOutputFile(path: path) else { return nil }
    self.file = file
  }

  @_spi(Launch) public func record(_ sample: RuntimeFrameSample) {
    let record = FrameRecordDerivation.record(from: sample)
    if !headerWritten {
      file.writeLine(FrameDiagnosticsTSVFormatting.headerFields.joined(separator: "\t"))
      headerWritten = true
    }
    file.writeLine(FrameDiagnosticsTSVFormatting.fields(for: record).joined(separator: "\t"))
  }
}

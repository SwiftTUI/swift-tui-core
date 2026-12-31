import SwiftTUIRuntime
import Synchronization

/// File-backed sink. `tsv` writes the frame signal as the legacy
/// tab-separated columns (memory/cpu are not column-shaped and are skipped).
/// `jsonl` writes one JSON object per record for every signal.
package final class FileProfileSink: ProfileSink {
  package enum Format: Sendable {
    case tsv
    case jsonl
  }

  private let file: ProfileOutputFile
  private let format: Format
  /// Also serializes the writes to `file`.
  private let headerWritten = Mutex(false)

  package init?(path: String, format: Format) {
    self.format = format
    guard let file = ProfileOutputFile(path: path) else { return nil }
    self.file = file
  }

  package func emit(_ record: ProfileRecord) {
    switch format {
    case .tsv:
      emitTSV(record)
    case .jsonl:
      let line = jsonLine(for: record)
      headerWritten.withLock { _ in file.writeLine(line) }
    }
  }

  private func emitTSV(_ record: ProfileRecord) {
    guard case .frame(let frame) = record else {
      return
    }
    headerWritten.withLock { written in
      if !written {
        file.writeLine(FrameDiagnosticsTSVFormatting.headerFields.joined(separator: "\t"))
        written = true
      }
      file.writeLine(FrameDiagnosticsTSVFormatting.fields(for: frame).joined(separator: "\t"))
    }
  }

  private func jsonLine(for record: ProfileRecord) -> String {
    switch record {
    case .frame(let frame):
      let columns = zip(
        FrameDiagnosticsTSVFormatting.headerFields,
        FrameDiagnosticsTSVFormatting.recordFields(for: frame)
      ).map { "\(quoted($0)):\(quoted($1))" }.joined(separator: ",")
      return """
        {"signal":"frame","frameNumber":\(frame.frameNumber),\
        "causeSummary":\(quoted(frame.causeSummary)),\
        "resolvedNodes":\(frame.resolvedNodeCount),"measuredNodes":\(frame.measuredNodeCount),\
        "placedNodes":\(frame.placedNodeCount),"drawNodes":\(frame.drawNodeCount),\
        "presentStrategy":\(quoted(frame.presentStrategy)),\
        "presentBytesWritten":\(frame.presentBytesWritten),\
        "kind":\(quoted(frame.kind.rawValue)),"columns":{\(columns)}}
        """
    case .memory(let snapshots):
      let entries = snapshots.map { snapshot -> String in
        let bytes = snapshot.approxBytes.map { ",\"approxBytes\":\($0)" } ?? ""
        return "{\"name\":\(quoted(snapshot.name)),\"count\":\(snapshot.count)\(bytes)}"
      }
      return "{\"signal\":\"memory\",\"providers\":[\(entries.joined(separator: ","))]}"
    case .cpu(let sample):
      return """
        {"signal":"cpu","estimatedCPUPercent":\(sample.estimatedCPUPercent),\
        "totalCPUSeconds":\(sample.totalCPUSeconds),\
        "maxResidentBytes":\(sample.maxResidentBytes)}
        """
    }
  }

  private func quoted(_ string: String) -> String {
    JSONStringEncoding.quoted(string)
  }
}

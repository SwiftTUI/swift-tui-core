import SwiftTUIRuntime
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(ucrt)
  import CRT
#endif

/// Buffers per-signal observations and writes a reduced report to standard
/// error on ``finish()``: frame count and worst frame time, per-provider last
/// and max occupancy (the growth tell), and peak CPU/RSS.
package final class SummarySink: ProfileSink {
  private struct MemoryEntry: Sendable {
    var last: Int
    var max: Int
    var lastBytes: Int?
  }

  private struct State: Sendable {
    var frameCount = 0
    var committedFrameCount = 0
    var elidedFrameCount = 0
    var maxFrameDurationSeconds = 0.0
    var memoryByName: [String: MemoryEntry] = [:]
    var cpuPeakPercent = 0.0
    var cpuPeakResidentBytes = 0
  }

  private let state = Mutex(State())

  package init() {}

  package func emit(_ record: ProfileRecord) {
    state.withLock { state in
      switch record {
      case .frame(let frame):
        state.frameCount += 1
        if frame.kind == .committed && !frame.elided { state.committedFrameCount += 1 }
        if frame.elided { state.elidedFrameCount += 1 }
        state.maxFrameDurationSeconds = max(
          state.maxFrameDurationSeconds,
          seconds(frame.totalFrameDuration)
        )
      case .memory(let snapshots):
        for snapshot in snapshots {
          var entry =
            state.memoryByName[snapshot.name] ?? MemoryEntry(last: 0, max: 0, lastBytes: nil)
          entry.last = snapshot.count
          entry.max = max(entry.max, snapshot.count)
          entry.lastBytes = snapshot.approxBytes
          state.memoryByName[snapshot.name] = entry
        }
      case .cpu(let sample):
        if sample.estimatedCPUPercent.isFinite {
          state.cpuPeakPercent = max(state.cpuPeakPercent, sample.estimatedCPUPercent)
        }
        state.cpuPeakResidentBytes = max(state.cpuPeakResidentBytes, sample.maxResidentBytes)
      }
    }
  }

  package func finish() {
    writeStandardError(report())
  }

  /// The reduced report text, exposed for testing.
  package func report() -> String {
    let snapshot = state.withLock { $0 }
    var lines = ["=== SwiftTUI profiling summary ==="]
    if snapshot.frameCount > 0 {
      lines.append(
        "frames: \(snapshot.committedFrameCount) committed, \(snapshot.elidedFrameCount) elided, worst total \(milliseconds(snapshot.maxFrameDurationSeconds))"
      )
    }
    if !snapshot.memoryByName.isEmpty {
      lines.append("memory occupancy (last / max):")
      for name in snapshot.memoryByName.keys.sorted() {
        let entry = snapshot.memoryByName[name] ?? MemoryEntry(last: 0, max: 0, lastBytes: nil)
        let bytes = entry.lastBytes.map { " (~\(humanBytes($0)))" } ?? ""
        let grew = entry.max > entry.last ? "" : (entry.max > 0 ? " [at peak]" : "")
        lines.append("  \(name): \(entry.last) / \(entry.max)\(bytes)\(grew)")
      }
    }
    if snapshot.cpuPeakPercent > 0 || snapshot.cpuPeakResidentBytes > 0 {
      let peak = SaturatingConversion.int(
        snapshot.cpuPeakPercent,
        rounding: .toNearestOrAwayFromZero
      )
      lines.append("cpu: peak \(peak)%, rss peak \(humanBytes(snapshot.cpuPeakResidentBytes))")
    }
    return lines.joined(separator: "\n") + "\n"
  }

  private func seconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000
  }

  private func milliseconds(_ seconds: Double) -> String {
    "\(SaturatingConversion.int(seconds * 1000, rounding: .toNearestOrAwayFromZero))ms"
  }

  private func humanBytes(_ bytes: Int) -> String {
    if bytes >= 1_048_576 {
      return "\(Int((Double(bytes) / 1_048_576).rounded()))MB"
    }
    if bytes >= 1024 {
      return "\(Int((Double(bytes) / 1024).rounded()))KB"
    }
    return "\(bytes)B"
  }

  private func writeStandardError(_ text: String) {
    #if !canImport(WASILibc)
      var text = text
      text.withUTF8 { buffer in
        guard let base = buffer.baseAddress, buffer.count > 0 else {
          return
        }
        #if canImport(ucrt)
          _ = unsafe _write(STDERR_FILENO, base, UInt32(buffer.count))
        #else
          _ = unsafe write(STDERR_FILENO, base, buffer.count)
        #endif
      }
    #endif
  }
}

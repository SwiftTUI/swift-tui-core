import Foundation
import Synchronization
import Testing

@testable import SwiftTUICore
@_spi(Launch) @testable import SwiftTUIProfiling
@_spi(Launch) @testable import SwiftTUIRuntime

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

@MainActor
@Suite
struct ProfileActivationTests {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test("profile outputs reject symlinks and nonregular files before truncating")
    func regularFilesOnly() throws {
      let files = FileManager.default
      let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try files.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? files.removeItem(at: root) }
      let target = root.appendingPathComponent("original")
      let link = root.appendingPathComponent("link")
      try "original".write(to: target, atomically: true, encoding: .utf8)
      try files.createSymbolicLink(at: link, withDestinationURL: target)
      for path in [link.path, "/dev/null", target.path + "\0suffix"] {
        #expect(FileProfileSink(path: path, format: .jsonl) == nil)
        #expect(TSVFileSink(path: path) == nil)
        #expect(TerminalOutputWriteTSVSink(path: path) == nil)
      }
      #expect(try String(contentsOf: target, encoding: .utf8) == "original")
    }

    @Test("a readerless FIFO cannot block activation of the frames sink or its sidecar")
    func readerlessFIFO() throws {
      let files = FileManager.default
      let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try files.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? files.removeItem(at: root) }
      let frames = root.appendingPathComponent("frames.tsv")
      let fifo = root.appendingPathComponent("presents.tsv").path
      try #require(fifo.withCString { unsafe mkfifo($0, 0o600) } == 0)
      let previousFrame = ProfilingRegistry.shared.frameSink
      let previousOutput = ProfilingRegistry.shared.outputWriteSink
      defer {
        ProfilingRegistry.shared.frameSink = previousFrame
        ProfilingRegistry.shared.outputWriteSink = previousOutput
      }
      ProfilingRegistry.shared.outputWriteSink = nil
      // Release a regressed blocking open so the test can fail without hanging the suite.
      let rescue = DispatchWorkItem {
        let fd = unsafe open(fifo, O_RDONLY | O_NONBLOCK)
        if fd >= 0 { close(fd) }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: rescue)
      defer { rescue.cancel() }
      let mailbox = RuntimeIssueMailbox.Contents()
      RuntimeIssueMailbox.$substitute.withValue(mailbox) {
        let activation = ProfileActivation()
        activation.activateIfNeeded(
          config: .init(signals: [.frames], sinks: [.tsv(path: frames.path)]))
        activation.finish()
      }
      #expect(files.fileExists(atPath: frames.path))
      #expect(ProfilingRegistry.shared.outputWriteSink == nil)
      #expect(mailbox.drain().map(\.reason) == [.init(ProfileActivation.Gap.sinkFile)])

      // An existing reader lets a nonblocking writer open. The descriptor
      // type must still be checked before giving the sink a way to write.
      let reader = unsafe open(fifo, O_RDONLY | O_NONBLOCK)
      try #require(reader >= 0)
      defer { close(reader) }
      #expect(FileProfileSink(path: fifo, format: .tsv) == nil)
      #expect(TSVFileSink(path: fifo) == nil)
      #expect(TerminalOutputWriteTSVSink(path: fifo) == nil)
    }
  #endif

  #if os(Linux)
    @Test("relative and symlinked sinks share one sidecar and protect authored files")
    func aliasedSinks() throws {
      let files = FileManager.default
      let name = "profile-\(UUID().uuidString)"
      let root = URL(fileURLWithPath: name, isDirectory: true)
      try files.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? files.removeItem(at: root) }
      let alias = root.appendingPathComponent("alias")
      try files.createSymbolicLink(at: alias, withDestinationURL: root)
      let previousFrame = ProfilingRegistry.shared.frameSink
      let previousOutput = ProfilingRegistry.shared.outputWriteSink
      defer {
        ProfilingRegistry.shared.frameSink = previousFrame
        ProfilingRegistry.shared.outputWriteSink = previousOutput
      }
      let activation = ProfileActivation()
      activation.activateIfNeeded(
        config: ProfileConfig(
          signals: [.frames],
          sinks: [
            .tsv(path: "\(name)/frames.tsv"), .tsv(path: alias.path + "/other.tsv"),
            .jsonl(path: alias.path + "/presents.tsv"),
          ]))
      let writer = try #require(ProfilingRegistry.shared.outputWriteSink)
      let time = MonotonicInstant(offset: .seconds(1))
      writer.record(
        TerminalOutputWriteSample(
          frame: 7, submittedAt: time, writtenAt: time, bytes: 42, outcome: .written))
      activation.finish()
      let sidecar = root.appendingPathComponent("presents.tsv.presents.tsv")
      let data = try String(contentsOf: sidecar, encoding: .utf8)
      #expect(data.split(separator: "\n").count == 2)
      #expect(data.hasPrefix(TerminalOutputWriteTSVSink.headerFields.joined(separator: "\t")))
    }
  #endif

  @Test("Activating the frames signal installs a registry frame sink")
  func framesInstallsBridge() {
    ProfilingRegistry.shared.frameSink = nil
    let activation = ProfileActivation()
    activation.activate(signals: [.frames], sinks: [HandlerSink { _ in }])
    #expect(ProfilingRegistry.shared.frameSink != nil)
    ProfilingRegistry.shared.frameSink = nil
  }

  @Test("a profile that cannot be written as asked says what is missing")
  func gaps() {
    struct Unavailable: Error {}
    let mailbox = RuntimeIssueMailbox.Contents()
    RuntimeIssueMailbox.$substitute.withValue(mailbox) {
      let activation = ProfileActivation(readCPU: { throw Unavailable() })
      for _ in 0..<3 { #expect(activation.cpuReading() == nil) }
      activation.activateIfNeeded(
        config: ProfileConfig(signals: [.memory(interval: .seconds(60))], sinks: [.tsv(path: "/")]))
      activation.finish()
    }
    let issues = mailbox.drain()
    #expect(issues.map(\.typedCode) == [.Profile.notRecorded, .Profile.notRecorded])
    #expect(
      issues.map(\.reason) == [
        .init(ProfileActivation.Gap.cpuReading), .init(ProfileActivation.Gap.sinkFile),
      ])
    #expect(mailbox.takeRepeats().map(\.repeatCount) == [2])
  }

  @Test("a profile setting that does not parse is reported once, and profiles nothing")
  func unrecognizedSetting() {
    let mailbox = RuntimeIssueMailbox.Contents()
    RuntimeIssueMailbox.$substitute.withValue(mailbox) {
      let activation = ProfileActivation(environmentValue: { _ in "framez;tsv" })
      for _ in 0..<3 { activation.activateIfNeeded(config: nil) }
      ProfileActivation(environmentValue: { _ in nil }).activateIfNeeded(config: nil)
    }
    let issues = mailbox.drain()
    #expect(issues.map(\.typedCode) == [.Configuration.unrecognizedValue])
    #expect(issues.map(\.reason) == [.init(SwiftTUIEnvironmentVariable.profile)])
    #expect(mailbox.takeRepeats().isEmpty)
  }

  @Test("explicit configs skip unsupported memory and CPU timers")
  func invalidIntervals() {
    for interval in [Duration.zero, .seconds(-1), .seconds(Int.max)] {
      for signal in [ProfileConfig.Signal.memory(interval: interval), .cpu(interval: interval)] {
        let mailbox = RuntimeIssueMailbox.Contents()
        RuntimeIssueMailbox.$substitute.withValue(mailbox) {
          let activation = ProfileActivation()
          activation.activateIfNeeded(config: .init(signals: [signal], sinks: [.summary]))
          activation.finish()
        }
        #expect(mailbox.drain().map(\.reason) == [.init(ProfileActivation.Gap.interval)])
      }
    }
  }

  @Test("collectMemory emits a memory record to the sinks")
  func collectMemoryEmits() {
    _ = TextLayoutCache.shared
    let captured = CapturedRecords()
    let activation = ProfileActivation()
    activation.activate(signals: [], sinks: [HandlerSink { captured.append($0) }])
    activation.collectMemory()
    #expect(
      captured.records.contains {
        if case .memory = $0 { true } else { false }
      })
  }

  @Test("The frame bridge derives a record and fans it to every sink")
  func frameBridgeFansOut() {
    let captured = CapturedRecords()
    let bridge = ProfileFrameBridge(sinks: [HandlerSink { captured.append($0) }])
    bridge.record(Self.zeroArtifactSample())
    #expect(
      captured.records.contains {
        if case .frame = $0 { true } else { false }
      })
  }

  @Test("FileProfileSink jsonl writes a memory line")
  func jsonlMemory() throws {
    let path = Self.temporaryPath()
    let sink = FileProfileSink(path: path, format: .jsonl)
    #expect(sink != nil)
    sink?.emit(.memory([MemoryMetricSnapshot(name: "Cache", count: 7, approxBytes: 100)]))
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text.contains("\"signal\":\"memory\""))
    #expect(text.contains("\"name\":\"Cache\""))
    #expect(text.contains("\"count\":7"))
    try? FileManager.default.removeItem(atPath: path)
  }

  @Test("FileProfileSink tsv writes a frame header and row")
  func tsvFrame() throws {
    let path = Self.temporaryPath()
    let sink = FileProfileSink(path: path, format: .tsv)
    sink?.emit(.frame(FrameDiagnosticRecord(frameNumber: 1, causeSummary: "test")))
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text.split(separator: "\n").count == 2)
    try? FileManager.default.removeItem(atPath: path)
  }

  private static func temporaryPath() -> String {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("profile-\(UUID().uuidString)").path
  }

  private static func zeroArtifactSample() -> RuntimeFrameSample {
    .zeroArtifact(
      ZeroArtifactFrameSample(
        frameNumber: 1,
        scheduledFrame: ScheduledFrame(
          causes: [],
          invalidatedIdentities: [],
          signalNames: [],
          externalReasons: [],
          triggeredDeadline: nil,
          nextDeadline: nil
        ),
        desiredGeneration: 1,
        coalescedEventBatches: 0,
        coalescedWakeCauses: [],
        intentRequestCount: 0,
        renderGeneration: RenderGeneration(1),
        runtimeIssues: [],
        staleFramePolicy: "drop_completed_visual_only",
        ending: .droppedCompleted,
        newestDesiredAtTailResult: 1,
        animationControllerActiveAnimationCount: 0,
        animationControllerHasPendingWork: false,
        cancelledRenderCount: 0,
        inputEventsQueuedDuringRenderSuspension: 0,
        dropEligibilityBlockers: [],
        dropDecision: "-",
        dropGeneration: nil,
        newestDesiredAtDrop: nil,
        dropReconciliationMode: "-",
        dropReconciliationEffects: "-"
      )
    )
  }
}

private final class CapturedRecords: Sendable {
  private let storage = Mutex<[ProfileRecord]>([])

  var records: [ProfileRecord] { storage.withLock { $0 } }

  func append(_ record: ProfileRecord) {
    storage.withLock { $0.append(record) }
  }
}

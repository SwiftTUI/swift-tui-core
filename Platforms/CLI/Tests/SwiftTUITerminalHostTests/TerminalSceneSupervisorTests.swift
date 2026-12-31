// Excluded from Windows builds (Windows plan, Stage 6 item 3): exercises a
// POSIX-only subsystem whose modules build empty (or not at all) on Windows.
#if !os(Windows)

  import Foundation
  @_spi(Host) @_spi(Launch) import SwiftTUIRuntime
  import SwiftTUIPlatformIO
  @_spi(Testing) import SwiftTUITestSupport
  import Synchronization
  import Testing

  @testable import SwiftTUICLIAttach
  @_spi(Launch) @testable import SwiftTUITerminalHost

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #endif

  @Suite(.serialized)
  @MainActor
  struct TerminalSceneSupervisorTests {
    @Test(
      "Placement survives command wrapping and both exit modifier orders without changing identity")
    func windowPlacement() throws {
      let base = WindowGroup("Prompt", id: "prompt") { Text("Prompt") }
      let original = try #require(collectWindowSceneSelections(from: base).first)
      #expect(original.placement == .fullScreen)
      for placement in [TerminalPlacement.bottom(rows: 6), .inline(rows: 6)] {
        let first = base.terminalPlacement(placement).exitOnKey(.escape)
        let second = base.exitOnKey(.escape).terminalPlacement(placement)
        for scene in [first, second] {
          let group = SceneBuilder.buildArray([
            AnyScene(EmptyScene()),
            AnyScene(
              scene.keyCommands {
                KeyCommand("Run", key: .character("r"), modifiers: .ctrl) {}
              }),
            AnyScene(WindowGroup(id: "other") { Text("Other") }),
          ])
          let selections = collectWindowSceneSelections(from: group)
          #expect(selections.map(\.placement) == [placement, .fullScreen])
          let selected = try #require(selections.first)
          #expect(selected.descriptor == original.descriptor)
          #expect(selected.rootIdentity == original.rootIdentity)
          #expect(
            scene.windowSceneConfiguration().exitKeyBindings == ExitKeyBindings([.init(.escape)]))
        }
        #expect(
          first.terminalPlacement(.fullScreen).windowSceneConfiguration().placement == .fullScreen)
      }
      let maximum = base.terminalPlacement(.bottom(rows: 0)).terminalPlacement(.inline(rows: .max))
      #expect(maximum.windowSceneConfiguration().placement == .inline(rows: .max))
      try maximum.windowSceneConfiguration().placement.validate(
        window: "prompt", primary: true, reader: true)
      #expect(TerminalPlacement.inline(rows: 6) != .bottom(rows: 6))
    }

    @Test("Invalid placement fails before the first terminal, PTY or companion is created")
    func placementPreflight() async throws {
      let services = TerminalLaunchServices(
        terminalAttachments: true, companion: nil,
        makeTerminal: { _, _ in
          Issue.record("Acquired a terminal before validating the windows")
          throw LaunchFailure.acquire
        })
      let first = WindowGroup(id: "first") { Text("First") }
      let second = WindowGroup(id: "second") { Text("Second") }
      for (scene, name) in [
        (AnyScene(first.terminalPlacement(.inline(rows: 0))), "first"),
        (AnyScene(first.terminalPlacement(.inline(rows: .min))), "first"),
        (
          AnyScene(
            SceneBuilder.buildArray([
              AnyScene(first), AnyScene(second.terminalPlacement(.inline(rows: 3))),
            ])), "second"
        ),
        (AnyScene(first.terminalPlacement(.bottom(rows: 0))), "first"),
        (AnyScene(first.terminalPlacement(.bottom(rows: .min))), "first"),
        (
          AnyScene(
            SceneBuilder.buildArray([
              AnyScene(first), AnyScene(second.terminalPlacement(.bottom(rows: 1))),
            ])), "second"
        ),
      ] {
        var configuration = RuntimeConfiguration.default
        configuration.companion = .on
        let error = await #expect(throws: TerminalPlacementError.self) {
          try await TerminalLaunch.launchApp(
            selections: collectWindowSceneSelections(from: scene), sessionName: "Placement",
            appName: "Placement", instanceName: nil, configuration: configuration,
            services: services)
        }
        #expect(error?.description.contains(name) == true)
      }
    }

    @Test("the CLI diagnostics table is private and refuses a symlink")
    func privateFrameDiagnostics() throws {
      let fm = FileManager.default
      let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: directory, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: directory) }
      let file = directory.appendingPathComponent("frame-diagnostics.tsv")
      let target = directory.appendingPathComponent("target")
      try Data("saved".utf8).write(to: target)
      try fm.createSymbolicLink(at: file, withDestinationURL: target)
      #expect(FrameDiagnosticsFileSink(path: file.path) == nil)
      #expect(try Data(contentsOf: target) == Data("saved".utf8))
      try fm.removeItem(at: file)
      try #require(FrameDiagnosticsFileSink(path: file.path) != nil)
      let attributes = try fm.attributesOfItem(atPath: file.path)
      #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test(
      "secondary graph starts dormant and survives PTY reattachment",
      .timeLimit(.minutes(1)))
    func secondaryRetainsItsRunLoop() async throws {
      let selection = collectWindowSceneSelections(
        from: WindowGroup("Secondary", id: "secondary") { Text("Retained") })[0]
      let changed = MainActorConditionSignal()
      var invocations = 0
      let supervisor = try TerminalSceneSupervisor(
        selection: selection, isPrimary: false,
        sessionRunner: { _, _ in
          invocations += 1
          changed.notify()
          await AsyncEvent().wait()
          return .init(finalState: SceneSessionState(), acquiredFrames: 1, exitReason: .inputEnded)
        })
      let endpoint = try #require(supervisor.endpoint)
      let task = Task {
        try await supervisor.run(
          sessionName: "Retained",
          onAttachmentChanged: { _ in
            MainActor.assumeIsolated { changed.notify() }
          })
      }
      defer {
        task.cancel()
        supervisor.stop()
      }
      await changed.wait { invocations == 1 }
      #expect(!endpoint.host.terminalIsAttached)
      let path = try #require(supervisor.attachPtyPath)
      for _ in 0..<2 {
        let fd = sceneOpen(path, O_RDWR | O_NOCTTY)
        #expect(fd >= 0)
        await changed.wait { endpoint.host.terminalIsAttached }
        sceneClose(fd)
        await changed.wait { !endpoint.host.terminalIsAttached }
      }
      #expect(invocations == 1)
      task.cancel()
      _ = try await task.value
      supervisor.stop()
      await supervisor.close()
    }

    @Test("--debug and SWIFTTUI_TRACE=frame-diagnostics arm the frame diagnostics table")
    func frameDiagnosticsPath() throws {
      func fileName(debug: Bool, trace: String?) -> String? {
        PrimaryTerminal.frameDiagnosticsPath(
          configuration: .init(debug: debug), selection: .parse(trace)
        )?.split(separator: "/").last.map(String.init)
      }
      #expect(fileName(debug: true, trace: nil) == "frame-diagnostics.tsv")
      #expect(fileName(debug: false, trace: "frame-diagnostics") == "frame-diagnostics.tsv")
      #expect(fileName(debug: false, trace: "frames") == nil)
      #expect(fileName(debug: false, trace: nil) == nil)
    }

    @Test(
      "A cancelled launch relinquishes its live read source before returning",
      .timeLimit(.minutes(1)))
    func cancelWithPendingInput() async throws {
      var pipeFD: [Int32] = [-1, -1]
      try #require(unsafe pipe(&pipeFD) == 0)
      let readFD = pipeFD[0]
      let writeFD = pipeFD[1]
      defer {
        sceneClose(readFD)
        sceneClose(writeFD)
      }
      let flags = fcntl(readFD, F_GETFL)
      try #require(fcntl(readFD, F_SETFL, flags | O_NONBLOCK) == 0)
      let input = InputReader(fileDescriptor: readFD)
      for _ in 0..<2 {
        let device = LaunchDevice()
        let services = TerminalLaunchServices(
          terminalAttachments: false, companion: nil,
          makeTerminal: { scene, attachments in
            try TerminalSceneSupervisor(
              scene: scene, terminalAttachments: attachments,
              resources: SceneSessionResources(host: device, terminalInputReader: input))
          })
        let task = Task {
          try await TerminalLaunch.launchApp(
            selections: windows(["status"]), sessionName: "Pipe", appName: "Pipe",
            instanceName: nil, configuration: .default, services: services)
        }
        defer { task.cancel() }
        let f12 = Array("\u{1b}[24~".utf8)
        try #require(unsafe write(writeFD, f12, f12.count) == f12.count)
        await device.changed.wait { device.output.contains("Command: ") }
        #expect(input.liveReadSourceCount == 1)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(input.liveReadSourceCount == 0)
        #expect(device.operations == ["enter", "exit"])
      }
    }

    @Test("Starting with the reader and exiting in reader mode balances each device entry")
    func initiallyReading() throws {
      let device = LaunchDevice()
      let reader = TerminalReaderHost(terminal: device, enabled: true)
      try reader.enterSession()
      try reader.setReading(false)
      #expect(device.operations == ["enter", "exit", "enter"])
      try reader.setReading(true)
      try reader.exitSession()
      #expect(device.operations == ["enter", "exit", "enter", "exit"])
    }

    @Test("The reader never takes over another terminal's session")
    func readerOwnsOnlyItsDevice() throws {
      let primary = LaunchDevice()
      let secondary = LaunchDevice()
      let reader = TerminalReaderHost(terminal: secondary, enabled: true)
      reader.externalReaderOutput = primary
      try reader.enterSession()
      try reader.exitSession()
      #expect(primary.operations.isEmpty)
      #expect(primary.output.contains("Sequential terminal reader"))
      #expect(secondary.operations == ["enter", "exit"])

      primary.refuseOutput = true
      #expect(throws: LaunchFailure.output) { try reader.enterSession() }
      #expect(primary.operations.isEmpty)
      #expect(secondary.operations == ["enter", "exit", "enter", "exit"])
    }

    @Test("Invalid services and a later device failure never enter a terminal")
    func invalidServiceAndPartialAcquisition() async throws {
      let selected = windows(["status", "log", "events"])
      var devices: [TerminalSceneSupervisor] = []
      var configuration = RuntimeConfiguration.default
      configuration.companion = .on
      let services = TerminalLaunchServices(
        terminalAttachments: true, companion: nil,
        makeTerminal: { scene, attachments in
          if scene.selection.identifier == "events" { throw LaunchFailure.acquire }
          let device = try TerminalSceneSupervisor(
            scene: scene, terminalAttachments: attachments,
            sessionRunner: { _, _ in
              Issue.record("A scene started before preparation finished")
              throw LaunchFailure.unexpectedRun
            })
          devices.append(device)
          return device
        })
      await #expect(throws: TerminalRunnerError.webHostNotLinked) {
        try await TerminalLaunch.launchApp(
          selections: selected, sessionName: "Missing", appName: "Missing", instanceName: nil,
          configuration: configuration, services: services)
      }
      #expect(devices.isEmpty)
      configuration.companion = .off
      await #expect(throws: LaunchFailure.acquire) {
        try await TerminalLaunch.launchApp(
          selections: selected, sessionName: "Partial", appName: "Partial", instanceName: nil,
          configuration: configuration, services: services)
      }
      #expect(devices.map(\.scene.selection.identifier) == ["status", "log"])
      let path = try #require(devices.last?.attachPtyPath)
      // Retain the adapters to prove launch cleanup closed the PTY independently of deinit.
      let fd = sceneOpen(path, O_RDWR | O_NOCTTY)
      if fd >= 0 { sceneClose(fd) }
      #expect(fd < 0)
    }

    @Test("A failed discovery registration stops only the new companion and closes its PTY")
    func occupiedName() async throws {
      let name = "launch-" + UUID().uuidString
      let owner = SceneDiscoveryServer(
        appName: name, identifier: "live", sceneProvider: { [] },
        attachHandler: { _ in .error("unused") })
      let listener = try owner.listen()
      defer {
        listener.close()
        _ = unsafe rmdir("/tmp/swifttui/" + name)
      }
      let stops = Mutex(0)
      var secondary: TerminalSceneSupervisor?
      let services = TerminalLaunchServices(
        terminalAttachments: true,
        companion: { endpoints, _ in
          #expect(endpoints.map(\.descriptor.id) == ["status", "log"])
          return .init(url: "http://127.0.0.1:4321/?token=fixture") {
            stops.withLock { $0 += 1 }
          }
        },
        makeTerminal: { scene, attachments in
          let device = try TerminalSceneSupervisor(
            scene: scene, terminalAttachments: attachments,
            sessionRunner: { _, _ in
              Issue.record("The discovery conflict must precede terminal entry")
              throw LaunchFailure.unexpectedRun
            })
          if !scene.isFirst { secondary = device }
          return device
        })
      var configuration = RuntimeConfiguration.default
      configuration.companion = .on
      do {
        try await TerminalLaunch.launchApp(
          selections: windows(["status", "log"]), sessionName: "Collision", appName: name,
          instanceName: "live", configuration: configuration, services: services)
        Issue.record("Expected a name collision")
      } catch SceneDiscoveryServerError.identifierAlreadyInUse(let path) {
        #expect(path == owner.socketPath)
      }
      #expect(stops.withLock { $0 } == 1)
      #expect(FileManager.default.fileExists(atPath: owner.socketPath))
      let path = try #require(secondary?.attachPtyPath)
      let fd = sceneOpen(path, O_RDWR | O_NOCTTY)
      if fd >= 0 { sceneClose(fd) }
      #expect(fd < 0)
    }

    @Test(
      "Cancellation before the first frame leaves the next reader usable",
      .timeLimit(.minutes(1)), arguments: [false, true])
    func cancelAndUseReader(withBrowser: Bool) async throws {
      let name = "reader-" + UUID().uuidString
      defer { _ = unsafe rmdir("/tmp/swifttui/" + name) }
      let path = "/tmp/swifttui/\(name)/reader.sock"
      let selected = windows(["status", "log"])
      let device = LaunchDevice()
      let input = LaunchInput()
      let preparing = AsyncEvent()
      let stops = Mutex(0)
      var configuration = RuntimeConfiguration.default
      configuration.companion = .on
      let first = TerminalLaunchServices(
        terminalAttachments: false,
        companion: { _, _ in
          preparing.fire()
          await AsyncEvent().wait()
          return .init(url: "http://127.0.0.1:4321/?token=first") {
            stops.withLock { $0 += 1 }
          }
        },
        makeTerminal: { scene, attachments in
          try TerminalSceneSupervisor(
            scene: scene, terminalAttachments: attachments,
            resources: SceneSessionResources(host: device, terminalInputReader: input))
        })
      let initial = configuration
      let cancelled = Task {
        try await TerminalLaunch.launchApp(
          selections: selected, sessionName: name, appName: name, instanceName: "reader",
          configuration: initial, services: first)
      }
      await preparing.wait()
      cancelled.cancel()
      await #expect(throws: CancellationError.self) { try await cancelled.value }
      #expect(stops.withLock { $0 } == 1)
      #expect(device.operations.isEmpty)
      #expect(!FileManager.default.fileExists(atPath: path))

      configuration.companion = withBrowser ? .on : .off
      let next = TerminalLaunchServices(
        terminalAttachments: false,
        companion: { endpoints, _ in
          #expect(withBrowser)
          #expect(endpoints.map(\.descriptor.id) == ["status", "log"])
          return .init(url: "http://127.0.0.1:4321/?token=second") {
            stops.withLock { $0 += 1 }
          }
        },
        makeTerminal: { scene, attachments in
          let terminal = try TerminalSceneSupervisor(
            scene: scene, terminalAttachments: attachments,
            resources: scene.isFirst
              ? SceneSessionResources(host: device, terminalInputReader: input) : nil)
          #expect(terminal.attachPtyPath == nil)
          return terminal
        })
      let task = Task {
        try await TerminalLaunch.launchApp(
          selections: selected, sessionName: name, appName: name, instanceName: "reader",
          configuration: configuration, services: next)
      }
      defer { task.cancel() }
      await device.changed.wait { device.output.contains("status") }
      #expect(FileManager.default.fileExists(atPath: path) == withBrowser)
      input.send(.functionKey(12))
      await device.changed.wait { device.output.contains("Command: ") }
      input.command("scenes")
      await device.changed.wait { device.output.contains("Current: status") }
      input.command("scene log")
      await device.changed.wait { device.output.contains("Scene log.") }
      input.send(.functionKey(12))
      input.finish()
      try await task.value
      #expect(device.operations == ["enter", "exit", "enter", "exit"])
      #expect(stops.withLock { $0 } == (withBrowser ? 2 : 1))
      #expect(!FileManager.default.fileExists(atPath: path))
    }

    private func windows(_ ids: [WindowIdentifier]) -> [SelectedWindowScene] {
      ids.flatMap { id in
        collectWindowSceneSelections(from: WindowGroup(id: id) { Text(id.rawValue) })
      }
    }
  }

  private enum LaunchFailure: Error, Equatable {
    case acquire
    case output
    case unexpectedRun
  }

  private final class LaunchDevice: TerminalHost {
    let surfaceSize = CellSize(width: 40, height: 12)
    let appearance = TerminalAppearance.fallback
    let capabilityProfile = TerminalCapabilityProfile.previewUnicode
    let changed = MainActorConditionSignal()
    var operations: [String] = []
    var output = ""
    var refuseOutput = false

    func enterSession() throws { operations.append("enter") }
    func exitSession() throws { operations.append("exit") }
    func clearScreen() throws {}
    func moveCursor(to point: CellPoint) throws {}
    func writeInvalidatingBaseline(_ text: String) throws {
      if refuseOutput { throw LaunchFailure.output }
      output += text
      let signal = changed
      MainActor.assumeIsolated { signal.notify() }
    }
    func present(_ surface: RasterSurface) throws -> HostOutputMetrics {
      try writeInvalidatingBaseline(surface.lines.joined(separator: "\n"))
      return .rasterHostMetrics(for: surface, damage: nil)
    }
  }

  private final class LaunchInput: TerminalInputReading {
    private let pair = AsyncStream<InputEvent>.makeStream()
    func inputEvents() -> AsyncStream<InputEvent> { pair.stream }
    func send(_ key: Key) { pair.continuation.yield(.key(KeyPress(key))) }
    func command(_ text: String) {
      for character in text { send(.character(character)) }
      send(.return)
    }
    func finish() { pair.continuation.finish() }
  }
#endif

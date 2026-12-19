import Foundation
import SwiftTUIWebHost
import Testing

struct PackageGraphIsolationTests {
  @Test("SwiftTUIRuntime stays below host and terminal runner products")
  func swiftTUIRuntimeStaysBelowHostAndTerminalRunnerProducts() throws {
    let rootManifest = try String(
      contentsOf: repoRoot().appendingPathComponent("Package.swift"),
      encoding: .utf8
    )
    let runtimeTargetBlock = try #require(targetBlock(named: "SwiftTUIRuntime", in: rootManifest))

    #expect(!runtimeTargetBlock.contains("\"SwiftTUICLI\""))
    #expect(!runtimeTargetBlock.contains("SwiftTUI" + "WebHost"))
    #expect(!runtimeTargetBlock.contains("Flying" + "Fox"))
    #expect(!runtimeTargetBlock.contains("Unix" + "Signals"))
    #expect(!runtimeTargetBlock.contains("Swift" + "Term"))
  }

  @Test("host products depend on runtime instead of terminal convenience")
  func hostProductsDependOnRuntimeInsteadOfTerminalConvenience() throws {
    let rootManifest = try String(
      contentsOf: repoRoot().appendingPathComponent("Package.swift"),
      encoding: .utf8
    )

    for targetName in [
      "SwiftTUIWebHost",
      "SwiftTUIWASI",
      "SwiftTUIWASIHostWireBridge",
    ] {
      let block = try #require(targetBlock(named: targetName, in: rootManifest))
      #expect(block.contains("\"SwiftTUIRuntime\""))
      #expect(!block.contains("\"SwiftTUI\""))
      #expect(!block.contains("\"SwiftTUICLI\""))
    }
  }

  @Test("WebHost product ownership")
  func rootPackageContainsWebHostAndCombinedCLIProducts() throws {
    let rootManifest = try String(
      contentsOf: repoRoot().appendingPathComponent("Package.swift"),
      encoding: .utf8
    )
    #expect(rootManifest.contains(".library(name: \"SwiftTUIWebHost\""))
    // The third-party server dependency was internalized on 2026-08-03: the
    // loopback HTTP + WebSocket host is in-tree, and no external networking
    // dependency may return.
    #expect(!rootManifest.contains("Flying" + "Fox"))
    let host = try #require(targetBlock(named: "SwiftTUIWebHost", in: rootManifest))
    #expect(host.contains("SwiftTUIWebHostEmbedded"))
    #expect(host.contains("SwiftTUIWebHostBundle"))
    let source = repoRoot().appendingPathComponent(
      "Platforms/WebHost/Sources/SwiftTUIWebHost/Resources/browser")
    let shipped = WebHostBrowserBundle.bundled
    let expected = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
    #expect(try shipped.assetPaths() == expected)
    for path in expected {
      let asset = try shipped.resource(for: "/" + path)
      #expect(try asset.data == Data(contentsOf: source.appendingPathComponent(path)))
    }
  }

  #if !os(Windows)
    // The manifest/source assertions above run on Windows too. This additional
    // check invokes the POSIX shell policy script on its native platforms.
    @Test("package-boundary shell guard passes")
    func packageBoundaryShellGuardPasses() throws {
      let root = repoRoot()
      let process = Process()
      process.executableURL = root.appendingPathComponent(
        "Scripts/check_webhost_package_boundary.sh")
      process.currentDirectoryURL = root

      try process.run()
      process.waitUntilExit()

      #expect(process.terminationStatus == 0)
    }
  #endif

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func targetBlock(named targetName: String, in manifest: String) -> String? {
    let targetStart = ".target("
    var searchRange = manifest.startIndex..<manifest.endIndex

    while let markerRange = manifest.range(of: targetStart, range: searchRange) {
      let suffix = manifest[markerRange.lowerBound...]
      let searchStart = suffix.index(markerRange.lowerBound, offsetBy: targetStart.count)
      // Only declaration-level entries (4-space indent) end a block:
      // platform-conditional DEPENDENCY entries also spell `.target(`, at
      // deeper indentation inside the dependencies array, and treating them
      // as block ends truncates every conditional-dep target's block.
      let endCandidates = [
        suffix[searchStart...].range(of: "\n    .target(")?.lowerBound,
        suffix[searchStart...].range(of: "\n    .testTarget(")?.lowerBound,
      ].compactMap { $0 }

      let blockEnd = endCandidates.min() ?? suffix.endIndex
      let block = String(suffix[..<blockEnd])
      if block.contains("name: \"\(targetName)\"") {
        return block
      }

      searchRange = blockEnd..<manifest.endIndex
    }

    return nil
  }

  private func swiftSources(in directory: URL) throws -> String {
    let fileManager = FileManager.default
    guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil)
    else {
      return ""
    }

    var contents = ""
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
      contents += try String(contentsOf: fileURL, encoding: .utf8)
      contents += "\n"
    }
    return contents
  }
}

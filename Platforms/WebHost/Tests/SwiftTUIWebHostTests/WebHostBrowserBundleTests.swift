import Foundation
import Testing

@testable import SwiftTUIWebHost

struct WebHostBrowserBundleTests {
  #if os(Linux)
    @Test("only visible regular files with exact relative paths are served")
    func customDirectory() throws {
      let files = FileManager.default
      let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let base = root.appendingPathComponent("assets")
      let nested = base.appendingPathComponent("Nested")
      try files.createDirectory(at: nested, withIntermediateDirectories: true)
      defer { try? files.removeItem(at: root) }
      let bundle = WebHostBrowserBundle(directory: base.path)
      try Data([42]).write(to: nested.appendingPathComponent("A.js"))
      try Data([43]).write(to: nested.appendingPathComponent(".hidden"))
      try Data([44]).write(to: root.appendingPathComponent("outside"))
      try files.createSymbolicLink(
        at: base.appendingPathComponent("escape"), withDestinationURL: root)
      try files.createSymbolicLink(
        at: base.appendingPathComponent("other"),
        withDestinationURL: root.appendingPathComponent("outside"))
      #expect(try bundle.assetPaths() == ["Nested/A.js"])
      #expect(try bundle.resource(for: "/Nested/A.js").data == Data([42]))
      for path in [
        "Nested/a.js", "Nested/.hidden", "escape/outside", "other", "../outside", "Nested",
      ] {
        #expect(throws: WebHostBrowserBundleError.self) { try bundle.resource(for: path) }
      }
    }
  #endif

  @Test("browser bundle contains index and JavaScript assets")
  func browserBundleContainsIndexAndJavaScriptAssets() throws {
    let paths = try WebHostBrowserBundle.bundled.assetPaths()

    #expect(paths.contains("index.html"))
    #expect(paths.contains { $0.hasSuffix(".js") })
  }

  @Test("browser bundle resource lookup returns stable content types")
  func browserBundleResourceLookupReturnsStableContentTypes() throws {
    let index = try WebHostBrowserBundle.bundled.resource(for: "/")
    let scriptPath = try #require(
      try WebHostBrowserBundle.bundled.assetPaths().first { $0.hasSuffix(".js") })
    let script = try WebHostBrowserBundle.bundled.resource(for: "/\(scriptPath)")

    #expect(index.contentType.hasPrefix("text/html"))
    #expect(script.contentType.hasPrefix("application/javascript"))
    #expect(try WebHostBrowserBundle.bundled.resource(for: "/static/webhost.js") == script)
    #expect(try WebHostBrowserBundle.bundled.resource(for: "/static/\(scriptPath)") == script)

    if let cssPath = try WebHostBrowserBundle.bundled.assetPaths().first(where: {
      $0.hasSuffix(".css")
    }) {
      let css = try WebHostBrowserBundle.bundled.resource(for: "/\(cssPath)")
      #expect(css.contentType.hasPrefix("text/css"))
    }
  }

  @Test("browser bundle includes the Canvas painter")
  func browserBundleIncludesCanvasPainter() throws {
    let paths = try WebHostBrowserBundle.bundled.assetPaths()
    let scripts = try paths.filter { $0.hasSuffix(".js") }.map {
      String(decoding: try WebHostBrowserBundle.bundled.resource(for: "/\($0)").data, as: UTF8.self)
    }.joined()
    #expect(scripts.contains("CanvasSurfacePainter"))
  }

  @Test("browser bundle records the swift-tui-web revision it was built from")
  func browserBundleRecordsBuildProvenance() throws {
    // Scripts/update_webhost_bundle.sh writes this stamp; the coordination
    // gate validates the selected source and resource digests independently
    // of the current swift-tui-web development checkout.
    let provenance = try WebHostBrowserBundle.bundled.resource(for: "/bundle-provenance.json")
    let decoded = try JSONSerialization.jsonObject(with: provenance.data)
    let record = try #require(decoded as? [String: Any])
    #expect(record["formatVersion"] as? Int == 2)
    let selection = try #require(record["selection"] as? String)
    #expect(selection == "candidate" || selection == "release")
    let resources = try #require(record["resources"] as? [String: String])
    #expect(resources["index.html"] != nil)
    #expect(resources.keys.contains { $0.hasSuffix(".js") })

    let revision = try #require(record["webRevision"] as? String)
    #expect(revision.count == 40)
    #expect(revision.allSatisfy { $0.isHexDigit })
    let describe = try #require(record["webDescribe"] as? String)
    #expect(!describe.isEmpty)
    let builtAt = try #require(record["builtAt"] as? String)
    #expect(!builtAt.isEmpty)
  }
}

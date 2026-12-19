#if os(Linux)
  package import FoundationEssentials
  import SwiftTUIWebHostEmbedded
#else
  package import Foundation
  import SwiftTUIWebHostBundle
#endif

package struct WebHostBrowserResource: Equatable, Sendable {
  package var path: String
  package var data: Data
  package var contentType: String

  package init(
    path: String,
    data: Data,
    contentType: String
  ) {
    self.path = path
    self.data = data
    self.contentType = contentType
  }
}

package struct WebHostBrowserBundle: Sendable {
  package static let bundled = WebHostBrowserBundle()
  private let directory: String?

  package init(directory: String? = nil) {
    self.directory = directory
  }

  package func resource(
    for requestPath: String
  ) throws -> WebHostBrowserResource {
    let path = try normalizedResourcePath(for: requestPath)
    // The inventory is the route authority, including exact spelling on a
    // case-insensitive file system. Containment is checked again below.
    guard try assetPaths().contains(where: { $0.utf8.elementsEqual(path.utf8) }) else {
      throw WebHostBrowserBundleError.notFound(path)
    }
    #if os(Linux)
      if directory == nil {
        guard let bytes = EmbeddedBrowser.assets[path] else {
          throw WebHostBrowserBundleError.notFound(path)
        }
        return WebHostBrowserResource(
          path: path, data: Data(bytes), contentType: contentType(for: path))
      }
    #endif
    let url = try resourceURL(for: path)
    return WebHostBrowserResource(
      path: path,
      data: try Data(contentsOf: url),
      contentType: contentType(for: path)
    )
  }

  package func contentType(
    for path: String
  ) -> String {
    switch URL(fileURLWithPath: path).pathExtension.lowercased() {
    case "html":
      return "text/html; charset=utf-8"
    case "js", "mjs":
      return "application/javascript; charset=utf-8"
    case "css":
      return "text/css; charset=utf-8"
    case "json":
      return "application/json; charset=utf-8"
    case "wasm":
      return "application/wasm"
    case "txt":
      return "text/plain; charset=utf-8"
    case "woff":
      return "font/woff"
    case "ttf":
      return "font/ttf"
    case "otf":
      return "font/otf"
    case "webp":
      return "image/webp"
    case "avif":
      return "image/avif"
    case "ico":
      return "image/vnd.microsoft.icon"
    case "woff2":
      return "font/woff2"
    case "svg":
      return "image/svg+xml"
    case "png":
      return "image/png"
    case "jpg", "jpeg":
      return "image/jpeg"
    case "gif":
      return "image/gif"
    default:
      return "application/octet-stream"
    }
  }

  package func assetPaths() throws -> [String] {
    #if os(Linux)
      if directory == nil { return EmbeddedBrowser.assets.keys.sorted() }
      let base = try browserResourceDirectory()
      var paths: [String] = []
      var pending = [""]
      while let prefix = pending.popLast() {
        let dir = base.appendingPathComponent(prefix, isDirectory: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
          guard !name.hasPrefix(".") else { continue }
          let path = prefix + name
          // attributesOfItem uses lstat. Never follow a symlink into a different tree.
          switch try Self.fileType(dir.appendingPathComponent(name)) {
          case .typeDirectory: pending.append(path + "/")
          case .typeRegular: paths.append(path)
          default: continue
          }
        }
      }
      return paths.sorted()
    #else
      let baseURL = try browserResourceDirectory()
      guard let enumerator = FileManager.default.enumerator(atPath: baseURL.path) else {
        return []
      }

      var paths: [String] = []
      for case let relativePath as String in enumerator {
        guard !relativePath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
          continue
        }
        let fileURL = baseURL.appendingPathComponent(relativePath, isDirectory: false)
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
          continue
        }
        // FileManager emits native separators on Windows; this inventory is
        // consumed as HTTP resource paths on every platform.
        paths.append(relativePath.replacingOccurrences(of: "\\", with: "/"))
      }
      return paths.sorted()
    #endif
  }

  #if os(Linux)
    private static func fileType(_ url: URL) throws -> FileAttributeType? {
      try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }
  #endif

  private func normalizedResourcePath(
    for requestPath: String
  ) throws -> String {
    let pathWithoutQuery =
      requestPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
    var path = pathWithoutQuery
    while path.hasPrefix("/") {
      path.removeFirst()
    }
    if path.isEmpty {
      return "index.html"
    }
    if directory == nil {
      if path == "static/webhost.js" {
        return try primaryJavaScriptAssetPath()
      }
      if path.hasPrefix("static/") {
        path.removeFirst("static/".count)
      }
    }
    guard !path.utf8.contains(92), !path.utf8.contains(0),
      !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
    else {
      throw WebHostBrowserBundleError.notFound(requestPath)
    }
    return path
  }

  private func primaryJavaScriptAssetPath() throws -> String {
    guard let path = try assetPaths().first(where: { $0.hasSuffix(".js") }) else {
      throw WebHostBrowserBundleError.notFound("static/webhost.js")
    }
    return path
  }

  private func resourceURL(
    for path: String
  ) throws -> URL {
    let baseURL = try browserResourceDirectory()
    let url = baseURL.appendingPathComponent(path, isDirectory: false)
      .standardizedFileURL.resolvingSymlinksInPath()
    let basePath = baseURL.standardizedFileURL.resolvingSymlinksInPath().path
    guard url.path.hasPrefix(basePath + "/") else {
      throw WebHostBrowserBundleError.notFound(path)
    }
    #if os(Linux)
      // recovery-ok: an asset removed since enumeration is no longer available.
      let regular = (try? Self.fileType(url)) == .typeRegular
    #else
      // recovery-ok: an asset removed since enumeration is no longer available.
      let regular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    #endif
    guard regular else { throw WebHostBrowserBundleError.notFound(path) }
    return url
  }

  private func browserResourceDirectory() throws -> URL {
    if let directory {
      let url = URL(fileURLWithPath: directory, isDirectory: true)
        .standardizedFileURL.resolvingSymlinksInPath()
      #if os(Linux)
        // recovery-ok: mapped to missingDirectory below.
        let exists = (try? Self.fileType(url)) == .typeDirectory
      #else
        // recovery-ok: mapped to missingDirectory below.
        let exists = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
      #endif
      guard exists else {
        throw WebHostBrowserBundleError.missingDirectory(directory)
      }
      return url
    }
    #if os(Linux)
      throw WebHostBrowserBundleError.missingBundle
    #else
      let browserURL = BrowserBundle.directory
      guard let browserURL else {
        throw WebHostBrowserBundleError.missingBundle
      }
      guard
        // recovery-ok: thrown below.
        let values = try? browserURL.resourceValues(forKeys: [.isDirectoryKey]),
        values.isDirectory == true
      else {
        throw WebHostBrowserBundleError.missingBundle
      }
      return browserURL
    #endif
  }
}

package enum WebHostBrowserBundleError: Error, Equatable, Sendable, CustomStringConvertible {
  case missingDirectory(String)
  case missingBundle
  case notFound(String)

  package var description: String {
    switch self {
    case .missingDirectory(let path):
      return "The custom WebHost browser bundle directory is missing: \(path)."
    case .missingBundle:
      return "The WebHost browser bundle is missing."
    case .notFound(let path):
      return "WebHost browser resource not found: \(path)."
    }
  }
}

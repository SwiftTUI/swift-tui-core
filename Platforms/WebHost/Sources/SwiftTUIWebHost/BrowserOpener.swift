#if os(Linux)
  package import FoundationEssentials
  import SwiftTUIRuntime
#else
  package import Foundation
#endif

#if os(Windows)
  import WinSDK
#endif

package protocol BrowserOpening: Sendable {
  func open(_ url: URL) throws
}

package struct SystemBrowserOpener: BrowserOpening {
  package init() {}

  package func open(
    _ url: URL
  ) throws {
    #if os(macOS)
      try launchBrowserCommand("/usr/bin/open", arguments: [url.absoluteString])
    #elseif os(Linux)
      let command = "/usr/bin/xdg-open"
      try spawnDetachedProcess(
        command: command, arguments: [command, url.absoluteString],
        searchPath: false, inheritStandardStreams: true)
    #elseif os(Windows)
      let address = Array(url.absoluteString.utf16) + [0]
      let result = address.withUnsafeBufferPointer { buffer in
        unsafe ShellExecuteW(nil, nil, buffer.baseAddress, nil, nil, SW_SHOWNORMAL)
      }
      let code = Int(bitPattern: result)
      guard code > 32 else { throw BrowserOpenerError.launchFailed(code) }
    #else
      throw BrowserOpenerError.unsupportedPlatform
    #endif
  }
}

// periphery:ignore - thrown only in the Windows and unsupported-platform branches
package enum BrowserOpenerError: Error, Equatable, Sendable, CustomStringConvertible {
  case unsupportedPlatform
  case launchFailed(Int)

  package var description: String {
    switch self {
    case .unsupportedPlatform:
      return "Opening a browser is not supported on this platform."
    case .launchFailed(let code):
      return
        "The default browser could not be opened (Windows error \(code)). Open the printed URL manually."
    }
  }
}

#if os(macOS)
  private func launchBrowserCommand(
    _ executablePath: String,
    arguments: [String]
  ) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath)
    process.arguments = arguments
    try process.run()
  }
#endif

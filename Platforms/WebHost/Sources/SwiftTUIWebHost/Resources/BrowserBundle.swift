package import Foundation

package enum BrowserBundle {
  package static var directory: URL? {
    Bundle.module.resourceURL?.appendingPathComponent("browser", isDirectory: true)
  }
}

#if os(Linux)
  import FoundationEssentials
#else
  import Foundation
#endif

package struct WebHostToken: RawRepresentable, Equatable, Sendable, CustomStringConvertible {
  package var rawValue: String

  package init(rawValue: String) {
    self.rawValue = rawValue
  }

  package init() {
    rawValue = UUID().uuidString.filter { $0 != "-" }.lowercased()
  }

  package var description: String {
    rawValue
  }
}

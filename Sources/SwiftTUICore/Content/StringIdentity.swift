extension String {
  /// A fast positive check. Different representations can still have equal bytes.
  @inlinable
  package func hasIdenticalStorage(to other: String) -> Bool {
    #if canImport(Darwin)
      // Swift.org 6.4.3 strongly links the macOS 27 String entry point even
      // inside an availability check. This older spelling emits into the client.
      _isIdentical(to: other)
    #else
      isTriviallyIdentical(to: other)
    #endif
  }

  /// A binding can return a copy sharing the editor's storage. Swift's
  /// ordinary equality also accepts canonically equivalent spellings, but
  /// those can have different UTF-8 and UTF-16 offsets in this source.
  package func hasSameEditingBytes(as other: String) -> Bool {
    hasIdenticalStorage(to: other)
      || (utf8.count == other.utf8.count && utf8.elementsEqual(other.utf8))
  }
}

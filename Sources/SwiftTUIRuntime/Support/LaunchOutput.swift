#if !canImport(WASILibc)
  import SwiftTUIPlatformIO

  /// Writes UTF-8 text to standard output without Foundation, keeping the
  /// batteries-included layer free of `import Foundation`. Routed through the
  /// SwiftTUIPlatformIO facade (Stage 5.4 of the Windows plan) so this layer
  /// carries no libc import ladder of its own.
  @_spi(Launch) public func writeLaunchOutput(_ text: String) {
    let standardOutputFileDescriptor: Int32 = 1
    var text = text
    text.withUTF8 { buffer in
      guard let base = buffer.baseAddress, buffer.count > 0 else {
        return
      }
      _ = unsafe sceneWrite(standardOutputFileDescriptor, base, buffer.count)
    }
  }
#endif

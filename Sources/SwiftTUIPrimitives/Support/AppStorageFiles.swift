#if canImport(WASILibc)
  import WASILibc
#else
  import SwiftTUIPlatformIO
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #elseif canImport(ucrt)
    import CRT
    import WinSDK
  #endif
#endif

/// Native stores replace one file per key. Browser hosts can instead offer a
/// synchronous key-value service. Resolving a store or reading creates nothing.
package struct AppStorageFiles: Sendable {
  package let directory: String
  package let isBrowserStorage: Bool
  private static let maximumBytes = 65_536

  package init(directory: String) {
    isBrowserStorage = false
    #if os(Windows)
      self.directory = String(directory.map { $0 == "\\" ? "/" : $0 })
    #else
      self.directory = directory
    #endif
  }

  package static var standard: Self? {
    #if canImport(WASILibc)
      FeatureFlags.environmentValue(.appStorage) == "1" ? Self() : nil
    #else
      standardDirectory(
        executable: CommandLine.arguments.first ?? "",
        environment: FeatureFlags.environmentValue(named:)
      ).map(Self.init(directory:))
    #endif
  }

  /// Use the same executable basename convention as RunFiles. Settings live
  /// outside the temporary run directories and survive log cleanup.
  package static func standardDirectory(
    executable: String, environment: (String) -> String?
  ) -> String? {
    #if canImport(WASILibc)
      return nil
    #else
      #if os(Windows)
        let name = executable.split { $0 == "/" || $0 == "\\" }.last
        guard var root = environment("LOCALAPPDATA"), !root.isEmpty else { return nil }
        root = String(root.map { $0 == "\\" ? "/" : $0 })
        guard root.hasPrefix("//") || root.dropFirst().hasPrefix(":/") else { return nil }
      #else
        let name = executable.split(separator: "/").last
        var root: String
        #if canImport(Darwin)
          guard let home = environment("HOME"), home.hasPrefix("/") else { return nil }
          root = home + "/Library/Application Support"
        #else
          if let config = environment("XDG_CONFIG_HOME"), config.hasPrefix("/") {
            root = config
          } else {
            guard let home = environment("HOME"), home.hasPrefix("/") else { return nil }
            root = home + "/.config"
          }
        #endif
      #endif
      guard let name, name != ".", name != "..", !name.utf8.contains(0),
        let escaped = escape(String(name)), !root.utf8.contains(0)
      else { return nil }
      while root.hasSuffix("/") { root.removeLast() }
      return root + "/swifttui/app-" + escaped
    #endif
  }

  /// Only lowercase ASCII letters, digits, '-' and '_' appear literally. Escaping
  /// the other UTF-8 bytes keeps names distinct even on case-insensitive volumes.
  /// The fixed prefixes also avoid reserved Windows device names like "con".
  private static func escape(_ value: String) -> String? {
    let hex = Array("0123456789abcdef".utf8)
    var bytes: [UInt8] = []
    for byte in value.utf8 {
      switch byte {
      case 97...122, 48...57, 45, 95:
        bytes.append(byte)
      default:
        bytes.append(126)
        bytes.append(hex[Int(byte >> 4)])
        bytes.append(hex[Int(byte & 15)])
      }
      guard bytes.count <= 240 else { return nil }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private func path(for key: String) -> String? {
    guard !directory.isEmpty, !directory.utf8.contains(0), let escaped = Self.escape(key) else {
      return nil
    }
    return directory + "/key-" + escaped
  }

  /// Outside a get transaction, the host offers one byte when a peer changed
  /// the store. Reading consumes that notification for this scene.
  package func takeBrowserChanges() -> Bool {
    #if canImport(WASILibc)
      guard isBrowserStorage else { return false }
      var changed: UInt8 = 0
      return unsafe WASILibc.read(Self.browserDescriptor, &changed, 1) == 1 && changed == 1
    #else
      return false
    #endif
  }

  /// A failed browser request leaves the last known value intact. A successful
  /// empty response means that a peer removed the setting.
  package func read(key: String, preserving previous: String? = nil) -> String? {
    #if canImport(WASILibc)
      guard isBrowserStorage, let escaped = Self.escape(key),
        Self.browserRequest("get " + escaped)
      else { return previous }
      var bytes = [UInt8](repeating: 0, count: Self.maximumBytes)
      let count = bytes.withUnsafeMutableBytes { buffer in
        Int(unsafe WASILibc.read(Self.browserDescriptor, buffer.baseAddress, buffer.count))
      }
      guard count > 0, count <= bytes.count else { return count == 0 ? nil : previous }
      return String(validating: bytes.prefix(count), as: UTF8.self) ?? previous
    #else
      guard let path = path(for: key) else { return nil }
      let descriptor = Self.openFile(path, creating: false)
      guard descriptor >= 0 else { return nil }
      defer { sceneClose(descriptor) }
      #if os(Windows)
        let size = _filelengthi64(descriptor)
      #else
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0,
          (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid == geteuid()
        else { return nil }
        let size = info.st_size
      #endif
      guard size >= 0, size <= Self.maximumBytes else { return nil }
      var bytes = [UInt8](repeating: 0, count: Int(size))
      let complete = bytes.withUnsafeMutableBytes { buffer in
        guard let base = buffer.baseAddress else { return buffer.count == 0 }
        var offset = 0
        while offset < buffer.count {
          let count = unsafe sceneRead(descriptor, base.advanced(by: offset), buffer.count - offset)
          if count < 0, errno == EINTR { continue }
          guard count > 0 else { return false }
          offset += count
        }
        return true
      }
      return complete ? String(validating: bytes, as: UTF8.self) : nil
    #endif
  }

  package func write(_ value: String?, key: String) -> Bool {
    #if canImport(WASILibc)
      guard isBrowserStorage, let escaped = Self.escape(key) else { return false }
      guard let value else { return Self.browserRequest("remove " + escaped) }
      guard value.utf8.count <= Self.maximumBytes else { return false }
      return Self.browserRequest("set " + escaped + "\n" + value)
    #else
      guard let path = path(for: key) else { return false }
      guard var value else { return Self.remove(path) }
      guard value.utf8.count <= Self.maximumBytes, createDirectory() else { return false }
      let temporary = directory + "/.tmp-" + String(UInt64.random(in: .min ... .max))
      let descriptor = Self.openFile(temporary, creating: true)
      guard descriptor >= 0 else { return false }
      let complete = value.withUTF8 { bytes in
        guard let base = bytes.baseAddress else { return bytes.count == 0 }
        var offset = 0
        while offset < bytes.count {
          let count = unsafe sceneWrite(descriptor, base.advanced(by: offset), bytes.count - offset)
          if count < 0, errno == EINTR { continue }
          guard count > 0 else { return false }
          offset += count
        }
        return true
      }
      #if os(Windows)
        let closed = _close(descriptor) == 0
      #else
        let closed = close(descriptor) == 0
      #endif
      guard complete, closed, Self.replace(path, with: temporary) else {
        _ = Self.remove(temporary)
        return false
      }
      return true
    #endif
  }

  #if canImport(WASILibc)
    private static let browserDescriptor: Int32 = 3

    private init() {
      directory = ""
      isBrowserStorage = true
    }

    /// Each fd_write is a complete request, so a short write fails the operation.
    /// Only a successful get has a response, returned in a single fd_read.
    private static func browserRequest(_ request: String) -> Bool {
      var request = request
      return request.withUTF8 { bytes in
        guard let base = bytes.baseAddress else { return false }
        return unsafe WASILibc.write(browserDescriptor, base, bytes.count) == bytes.count
      }
    }
  #else
    private func createDirectory() -> Bool {
      // Start at the leaf. A sandbox may allow writes inside the home directory
      // while denying even an attempted mkdir of one of its existing ancestors.
      func make(_ path: String) -> Bool {
        #if os(Windows)
          let result = path.withCString(encodedAs: UTF16.self) { unsafe _wmkdir($0) }
        #else
          let result = path.withCString { unsafe mkdir($0, 0o700) }
        #endif
        return result == 0 || errno == EEXIST
      }
      var path = directory
      var pending: [String] = []
      while !make(path) {
        guard errno == ENOENT, let separator = path.lastIndex(of: "/") else { return false }
        pending.append(path)
        path = String(path[..<separator])
      }
      guard pending.reversed().allSatisfy(make) else { return false }
      #if os(Windows)
        return true
      #else
        var info = stat()
        return directory.withCString { path in
          unsafe lstat(path, &info) == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
            && info.st_uid == geteuid() && info.st_mode & 0o022 == 0
        }
      #endif
    }

    private static func openFile(_ path: String, creating: Bool) -> Int32 {
      #if os(Windows)
        let flags = creating ? _O_WRONLY | _O_CREAT | _O_EXCL : _O_RDONLY
        return path.withCString(encodedAs: UTF16.self) { pointer in
          var descriptor: CInt = -1
          _ = unsafe _wsopen_s(
            &descriptor, pointer, flags | _O_BINARY, _SH_DENYNO, _S_IREAD | _S_IWRITE)
          return descriptor
        }
      #else
        let flags = creating ? O_WRONLY | O_CREAT | O_EXCL : O_RDONLY | O_NONBLOCK
        return path.withCString { unsafe open($0, flags | O_NOFOLLOW | O_CLOEXEC, 0o600) }
      #endif
    }

    private static func remove(_ path: String) -> Bool {
      #if os(Windows)
        let result = path.withCString(encodedAs: UTF16.self) { unsafe _wunlink($0) }
      #else
        let result = sceneUnlink(path)
      #endif
      return result == 0 || errno == ENOENT
    }

    private static func replace(_ path: String, with temporary: String) -> Bool {
      #if os(Windows)
        temporary.withCString(encodedAs: UTF16.self) { source in
          path.withCString(encodedAs: UTF16.self) { target in
            unsafe MoveFileExW(source, target, DWORD(MOVEFILE_REPLACE_EXISTING))
          }
        }
      #else
        temporary.withCString { source in
          path.withCString { target in unsafe rename(source, target) == 0 }
        }
      #endif
    }
  #endif
}

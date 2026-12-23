#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(ucrt)
  import CRT
#endif

/// Owns a new profile or sidecar file. Its sink serializes calls to writeLine.
final class ProfileOutputFile: Sendable {
  private let descriptor: Int32

  init?(path: String) {
    guard !path.utf8.contains(0) else { return nil }
    #if canImport(WASILibc)
      return nil
    #elseif canImport(ucrt)
      var fd: CInt = -1
      let result = unsafe _sopen_s(
        &fd, path, _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY, _SH_DENYNO, _S_IREAD | _S_IWRITE)
      guard result == 0, fd >= 0 else { return nil }
      descriptor = fd
    #else
      // A FIFO must never wait for a reader during activation. Check the open
      // descriptor before truncating so a path replacement cannot change the target.
      let flags = O_WRONLY | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | O_NOCTTY
      let fd = unsafe open(path, flags, 0o600)
      guard fd >= 0 else { return nil }
      var info = stat()
      guard unsafe fstat(fd, &info) == 0,
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        ftruncate(fd, 0) == 0
      else {
        close(fd)
        return nil
      }
      descriptor = fd
    #endif
  }

  deinit {
    #if canImport(ucrt)
      _close(descriptor)
    #elseif !canImport(WASILibc)
      close(descriptor)
    #endif
  }

  func writeLine(_ line: String) {
    #if !canImport(WASILibc)
      var data = line + "\n"
      data.withUTF8 { buffer in
        guard let base = buffer.baseAddress else { return }
        #if canImport(ucrt)
          _ = unsafe _write(descriptor, base, UInt32(buffer.count))
        #else
          _ = unsafe write(descriptor, base, buffer.count)
        #endif
      }
    #endif
  }
}

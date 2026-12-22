#if canImport(Darwin)
  import Darwin
#elseif canImport(Musl)
  import Musl
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(WASILibc)
  import WASILibc
#elseif canImport(ucrt)
  import CRT
  import WinSDK
#endif

// POSIX shims shared by the WASI transport and the runtime image encoder.
// Image paths open nonblocking so a FIFO cannot stall the open itself.
// Check the opened descriptor as a path can change after the cache lookup.
func hostWireRegularFileSize(_ fileDescriptor: Int32) -> Int? {
  #if canImport(ucrt)
    guard let handle = unsafe win32Handle(for: fileDescriptor),
      unsafe GetFileType(handle) == DWORD(FILE_TYPE_DISK)
    else { return nil }
    let size = _filelengthi64(fileDescriptor)
  #else
    var info = stat()
    guard unsafe fstat(fileDescriptor, &info) == 0,
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    else { return nil }
    let size = info.st_size
  #endif
  return size >= 0 ? Int(exactly: size) : nil
}

#if canImport(Darwin)
  package func hostWireOpenRead(
    _ path: String
  ) -> Int32 {
    path.withCString { pathPointer in
      unsafe Darwin.open(pathPointer, O_RDONLY | O_NONBLOCK)
    }
  }

  package func hostWireClose(
    _ fileDescriptor: Int32
  ) -> Int32 {
    Darwin.close(fileDescriptor)
  }

  package func hostWireRead(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Darwin.read(fileDescriptor, buffer, count)
  }

  package func hostWireWrite(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Darwin.write(fileDescriptor, buffer, count)
  }
#elseif canImport(Musl)
  package func hostWireOpenRead(
    _ path: String
  ) -> Int32 {
    path.withCString { pathPointer in
      unsafe Musl.open(pathPointer, Musl.O_RDONLY | Musl.O_NONBLOCK)
    }
  }

  package func hostWireClose(
    _ fileDescriptor: Int32
  ) -> Int32 {
    Musl.close(fileDescriptor)
  }

  package func hostWireRead(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Musl.read(fileDescriptor, buffer, count)
  }

  package func hostWireWrite(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Musl.write(fileDescriptor, buffer, count)
  }
#elseif canImport(Glibc)
  package func hostWireOpenRead(
    _ path: String
  ) -> Int32 {
    path.withCString { pathPointer in
      unsafe Glibc.open(pathPointer, Glibc.O_RDONLY | Glibc.O_NONBLOCK)
    }
  }

  package func hostWireClose(
    _ fileDescriptor: Int32
  ) -> Int32 {
    Glibc.close(fileDescriptor)
  }

  package func hostWireRead(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Glibc.read(fileDescriptor, buffer, count)
  }

  package func hostWireWrite(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeRawPointer?,
    _ count: Int
  ) -> Int {
    unsafe Glibc.write(fileDescriptor, buffer, count)
  }
#elseif canImport(ucrt)
  package func hostWireOpenRead(
    _ path: String
  ) -> Int32 {
    guard !path.utf8.contains(0) else { return -1 }
    // Windows filesystem paths are UTF-16; the narrow CRT API uses the
    // active code page and cannot represent every Swift filename.
    return path.withCString(encodedAs: UTF16.self) { pathPointer in
      var descriptor: CInt = -1
      _ = unsafe _wsopen_s(&descriptor, pathPointer, _O_RDONLY | _O_BINARY, _SH_DENYNO, 0)
      return descriptor
    }
  }

  package func hostWireClose(
    _ fileDescriptor: Int32
  ) -> Int32 {
    _close(fileDescriptor)
  }

  package func hostWireRead(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ count: Int
  ) -> Int {
    Int(unsafe _read(fileDescriptor, buffer, UInt32(count)))
  }

  package func hostWireWrite(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeRawPointer?,
    _ count: Int
  ) -> Int {
    Int(unsafe _write(fileDescriptor, buffer, UInt32(count)))
  }
#elseif canImport(WASILibc)
  package func hostWireOpenRead(
    _ path: String
  ) -> Int32 {
    path.withCString { pathPointer in
      unsafe WASILibc.open(pathPointer, WASILibc.O_RDONLY | WASILibc.O_NONBLOCK)
    }
  }

  package func hostWireClose(
    _ fileDescriptor: Int32
  ) -> Int32 {
    WASILibc.close(fileDescriptor)
  }

  package func hostWireRead(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeMutableRawPointer?,
    _ count: Int
  ) -> Int {
    Int(unsafe WASILibc.read(fileDescriptor, buffer, count))
  }

  package func hostWireWrite(
    _ fileDescriptor: Int32,
    _ buffer: UnsafeRawPointer?,
    _ count: Int
  ) -> Int {
    Int(unsafe WASILibc.write(fileDescriptor, buffer, count))
  }
#endif

#if canImport(Darwin) || canImport(Musl) || canImport(Glibc) || canImport(WASILibc) || canImport(ucrt)
  package let hostWireStandardInputFileDescriptor: Int32 = STDIN_FILENO
  package let hostWireStandardOutputFileDescriptor: Int32 = STDOUT_FILENO

  package var hostWireErrno: Int32 {
    errno
  }

  package func hostWireErrnoIsWouldBlock(_ value: Int32) -> Bool {
    value == EAGAIN || value == EWOULDBLOCK
  }
#endif

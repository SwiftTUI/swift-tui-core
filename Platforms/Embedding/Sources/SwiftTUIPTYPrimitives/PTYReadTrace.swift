import SwiftTUIPrimitives

// Opt-in metadata only. Never records terminal contents or input text.
#if !os(Windows)
  import Dispatch
  import Synchronization
  #if os(Linux)
    import FoundationEssentials
    #if canImport(Glibc)
      import Glibc
    #elseif canImport(Musl)
      import Musl
    #endif
  #else
    import Foundation
  #endif

  final class PTYReadTrace: Sendable {
    #if os(Linux)
      private let file: Mutex<Int32>
    #else
      private let file: Mutex<FileHandle>
    #endif

    init?(directory: String? = FeatureFlags.environmentValue(.ptyDiagnostics)) {
      guard let directory else { return nil }
      let path = URL(fileURLWithPath: directory)
        .appendingPathComponent("pty-\(UUID().uuidString).tsv").path
      #if os(Linux)
        let fd = path.withCString { path in
          unsafe open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { return nil }
        file = Mutex(fd)
      #else
        guard FileManager.default.createFile(atPath: path, contents: nil),
          let handle = FileHandle(forWritingAtPath: path)
        else { return nil }
        file = Mutex(handle)
      #endif
      emit("time_ns\tevent\tslave\tbytes\tqueued_bytes\toldest_ns\tresidence_ns\n")
    }

    deinit {
      #if os(Linux)
        file.withLock { closeFD($0) }
      #else
        // recovery-ok: best-effort diagnostics.
        file.withLock { try? $0.close() }
      #endif
    }

    func record(
      _ event: String, time: UInt64 = DispatchTime.now().uptimeNanoseconds,
      slave: String, bytes: Int, queued: Int = 0, oldest: UInt64 = 0, residence: UInt64 = 0
    ) {
      emit("\(time)\t\(event)\t\(slave)\t\(bytes)\t\(queued)\t\(oldest)\t\(residence)\n")
    }

    private func emit(_ line: String) {
      #if os(Linux)
        file.withLock { fd in
          guard fd >= 0 else { return }
          let success = line.withCString { buffer in
            Self.writeAll(count: line.utf8.count) { offset, count in
              unsafe write(fd, buffer.advanced(by: offset), count)
            }
          }
          // A partial record cannot be repaired. Retire this trace and let the PTY continue.
          if !success {
            closeFD(fd)
            fd = -1
          }
        }
      #else
        // recovery-ok: best-effort diagnostics.
        file.withLock { try? $0.write(contentsOf: Data(line.utf8)) }
      #endif
    }

    #if os(Linux)
      static func writeAll(count: Int, attempt: (Int, Int) -> Int) -> Bool {
        var offset = 0
        while offset < count {
          let written = attempt(offset, count - offset)
          if written == -1 && errno == EINTR { continue }
          guard written > 0 else { return false }
          offset += written
        }
        return true
      }
    #endif
  }
#endif

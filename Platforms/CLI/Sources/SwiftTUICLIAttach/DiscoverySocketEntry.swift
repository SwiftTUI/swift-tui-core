#if !canImport(WASILibc) && !os(Windows)
  import SwiftTUIPlatformIO

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  /// Identity of the directory entry itself. Both startup and discovery can
  /// encounter a path that another launch replaced while a probe was in flight.
  struct DiscoverySocketEntry: Equatable, Sendable {
    static let root = "/tmp/swifttui"

    private(set) var path: String
    let type: mode_t
    private let owner: uid_t
    private let device: dev_t
    private let inode: ino_t

    init?(_ path: String) {
      var status = stat()
      guard path.withCString({ unsafe lstat($0, &status) }) == 0 else { return nil }
      self.path = path
      type = status.st_mode & mode_t(S_IFMT)
      owner = status.st_uid
      device = status.st_dev
      inode = status.st_ino
    }

    var isOwnedSocket: Bool {
      type == mode_t(S_IFSOCK) && owner == geteuid()
    }

    /// Publish a listening socket atomically. link(2) refuses to replace any
    /// existing entry. Keep the identity of the original inode for withdrawal.
    func publish(at destination: String) -> Self? {
      let result = path.withCString { source in
        destination.withCString { target in unsafe link(source, target) }
      }
      guard result == 0 else { return nil }
      var published = self
      published.path = destination
      return published
    }

    /// Called only after a failed probe, or by the owner of a bound listener.
    func removeIfUnchanged() -> Bool {
      guard isOwnedSocket, Self(path) == self else { return false }
      return sceneUnlink(path) == 0 || errno == ENOENT
    }

    static func isSafeComponent(_ value: String) -> Bool {
      !value.isEmpty && value != "." && value != ".."
        && !value.utf8.contains(0) && !value.utf8.contains(UInt8(ascii: "/"))
    }

    static func isPrivateDirectory(_ path: String) -> Bool {
      var status = stat()
      return path.withCString { unsafe lstat($0, &status) } == 0
        && status.st_uid == geteuid()
        && status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        && status.st_mode & 0o022 == 0
    }

    /// An inconclusive probe (including a saturated backlog on Linux) must
    /// preserve a live listener. Only a definitive refusal permits reclamation.
    var isLive: Bool {
      let fd = sceneSocket()
      guard fd >= 0 else { return true }
      defer { sceneClose(fd) }
      guard var addr = sceneSocketAddress(for: path) else { return true }
      let flags = fcntl(fd, F_GETFL, 0)
      guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return true }
      if sceneConnect(fd, &addr) == 0 { return true }
      return errno != ECONNREFUSED && errno != ENOENT
    }
  }
#endif

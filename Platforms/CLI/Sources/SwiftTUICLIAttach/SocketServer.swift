#if !canImport(WASILibc) && !os(Windows)
  // MARK: - SceneInfo

  /// Describes a scene that can be attached to.
  package struct SceneInfo: Sendable {
    package let id: WindowIdentifier
    package let title: String?
    package let ptyPath: String?
    package let isAttached: Bool

    package init(id: WindowIdentifier, title: String?, ptyPath: String?, isAttached: Bool) {
      self.id = id
      self.title = title
      self.ptyPath = ptyPath
      self.isAttached = isAttached
    }
  }

  import Dispatch
  import SwiftTUIPlatformIO
  package import SwiftTUIPrimitives
  import Synchronization

  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  // MARK: - Codable conformance (stdlib Encodable/Decodable — no Foundation import needed)

  extension SceneInfo: Codable {
    enum CodingKeys: String, CodingKey {
      case id
      case title
      case ptyPath
      case isAttached
    }
  }

  // MARK: - Manual JSON encoding (no Foundation)

  extension SceneInfo {
    /// Produces a compact JSON object string — no Foundation required.
    func jsonString() -> String {
      var fields: [String] = []
      fields.append(
        "\(jsonStringLiteral(CodingKeys.id.rawValue)):\(jsonStringLiteral(id.rawValue))")
      if let title {
        fields.append("\(jsonStringLiteral(CodingKeys.title.rawValue)):\(jsonStringLiteral(title))")
      } else {
        fields.append("\(jsonStringLiteral(CodingKeys.title.rawValue)):null")
      }
      if let ptyPath {
        fields.append(
          "\(jsonStringLiteral(CodingKeys.ptyPath.rawValue)):\(jsonStringLiteral(ptyPath))")
      } else {
        fields.append("\(jsonStringLiteral(CodingKeys.ptyPath.rawValue)):null")
      }
      fields.append(
        "\(jsonStringLiteral(CodingKeys.isAttached.rawValue)):\(isAttached ? "true" : "false")")
      return "{\(fields.joined(separator: ","))}"
    }

    private func jsonStringLiteral(_ s: String) -> String {
      JSONStringEncoding.quoted(s)
    }
  }

  // MARK: - SocketProtocolError

  package enum SocketProtocolError: Error, Sendable {
    case unknownCommand(String)
    case missingSceneID
    case encodingFailed(String)
  }

  // MARK: - SocketRequest

  package enum SocketRequest: Equatable, Sendable {
    case list
    case companion
    case attach(sceneID: WindowIdentifier)

    package func encode() throws(SocketProtocolError) -> String {
      switch self {
      case .list: return "LIST\n"
      case .companion: return "COMPANION\n"
      case .attach(let id):
        guard !id.rawValue.unicodeScalars.contains(where: SocketLineFraming.isControl) else {
          throw .encodingFailed("Scene identifier contains a control character")
        }
        return "ATTACH \(id)\n"
      }
    }

    static func parse(_ raw: String) throws(SocketProtocolError) -> SocketRequest {
      let line = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
      guard !line.unicodeScalars.contains(where: SocketLineFraming.isControl) else {
        throw .unknownCommand(raw)
      }
      if line == "COMPANION" { return .companion }
      if line == "LIST" {
        return .list
      }
      if line.hasPrefix("ATTACH ") {
        let sceneID = String(line.dropFirst("ATTACH ".count))
        if sceneID.isEmpty { throw .missingSceneID }
        return .attach(sceneID: WindowIdentifier(sceneID))
      }
      let command =
        line.split(separator: " " as Character, maxSplits: 1).first.map(String.init) ?? line
      throw .unknownCommand(command)
    }
  }

  // MARK: - SocketResponse

  package enum SocketResponse: Sendable {
    case companionURL(String)
    case sceneList([SceneInfo])
    case attachOK(ptyPath: String)
    case error(String)

    package static func parse(
      _ raw: String, for request: SocketRequest,
      decodeScenes: (String) throws -> [SceneInfo]
    ) throws -> Self {
      let line = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
      if line.hasPrefix("ERR ") { return .error(String(line.dropFirst(4))) }
      guard line.hasPrefix("OK "), !line.unicodeScalars.contains(where: SocketLineFraming.isControl)
      else { throw SocketClientError.unexpectedResponse(raw) }
      let payload = String(line.dropFirst(3))
      switch request {
      case .list: return .sceneList(try decodeScenes(payload))
      case .companion: return .companionURL(payload)
      case .attach: return .attachOK(ptyPath: payload)
      }
    }

    package func encode() throws(SocketProtocolError) -> String {
      switch self {
      case .companionURL(let url):
        guard !url.unicodeScalars.contains(where: SocketLineFraming.isControl) else {
          throw .encodingFailed("Companion URL contains a control character")
        }
        return "OK \(url)\n"
      case .sceneList(let scenes):
        let items = scenes.map { $0.jsonString() }.joined(separator: ",")
        let json = "[\(items)]"
        return "OK \(json)\n"
      case .attachOK(let ptyPath):
        guard !ptyPath.unicodeScalars.contains(where: SocketLineFraming.isControl) else {
          throw .encodingFailed("PTY path contains a control character")
        }
        return "OK \(ptyPath)\n"
      case .error(let message):
        return "ERR \(SocketLineFraming.escapedMessage(message))\n"
      }
    }
  }

  enum SceneDiscoveryServerError: Error, CustomStringConvertible, Sendable {
    case failedToCreateSocket(errno: Int32)
    case identifierAlreadyInUse(path: String)
    /// Something other than a socket (a regular file, a symbolic link, a
    /// directory, ...) has the socket's name. It is not a stale instance, so
    /// the server leaves it in place.
    case pathIsNotASocket(path: String, fileType: String)
    case failedToBind(path: String, errno: Int32)
    case failedToListen(errno: Int32)
    /// The listening socket takes no more connections.
    case failedToAccept(errno: Int32)

    var description: String {
      switch self {
      case .failedToCreateSocket(let errno):
        "Failed to create discovery socket: \(unsafe String(cString: strerror(errno)))"
      case .identifierAlreadyInUse(let path):
        "A running instance is already using discovery socket \(path)."
      case .pathIsNotASocket(let path, let fileType):
        "Discovery socket path \(path) is a \(fileType), not a socket; it was left in place."
      case .failedToBind(let path, let errno):
        "Failed to bind discovery socket \(path): \(unsafe String(cString: strerror(errno)))"
      case .failedToListen(let errno):
        "Failed to listen on discovery socket: \(unsafe String(cString: strerror(errno)))"
      case .failedToAccept(let errno):
        "Failed to accept on discovery socket: \(unsafe String(cString: strerror(errno)))"
      }
    }
  }

  // MARK: - SceneDiscoveryServer

  /// Unix domain socket server that advertises scenes for attachment.
  ///
  /// The server listens at `/tmp/swifttui/<appName>/<identifier>.sock`.
  /// A client sends one request: `LIST\n`, `COMPANION\n` or
  /// `ATTACH <sceneID>\n`. See ``SocketRequest``.
  package final class SceneDiscoveryServer: Sendable {
    package let socketPath: String

    private let directory: String?
    private let sceneProvider: (@Sendable () -> [SceneInfo])?
    private let companionURL: String?
    private let attachHandler: (@Sendable (WindowIdentifier) -> SocketResponse)?
    private let accept: @Sendable (Int32) -> Int32

    /// - Parameter accept: `accept(2)`. A test gives one that fails.
    package init(
      appName: String,
      identifier: String,
      sceneProvider: (@Sendable () -> [SceneInfo])? = nil,
      companionURL: String? = nil,
      attachHandler: (@Sendable (WindowIdentifier) -> SocketResponse)? = nil,
      accept: @escaping @Sendable (Int32) -> Int32 = { sceneAccept($0) }
    ) {
      let dir = "/tmp/swifttui/\(appName)"
      self.socketPath = "\(dir)/\(identifier).sock"
      directory =
        DiscoverySocketEntry.isSafeComponent(appName)
          && DiscoverySocketEntry.isSafeComponent(identifier) ? dir : nil
      self.companionURL = companionURL
      self.sceneProvider = sceneProvider
      self.attachHandler = attachHandler
      self.accept = accept
    }

    /// Starts the server: creates the socket directory, binds, listens, and accepts in a loop.
    /// Returns when cancelled. Throws when it cannot start, and when the socket
    /// takes no more connections.
    ///
    /// - Parameter onReady: invoked exactly once, on the calling task, after the
    ///   listening socket is bound and accepting — i.e. the precise instant a
    ///   client connect would succeed. Lets callers (and tests) `await` server
    ///   readiness directly instead of polling for it.
    package func run(onReady: (@Sendable () -> Void)? = nil) async throws {
      let listener = try listen()
      defer { listener.close() }
      onReady?()
      try await listener.run()
    }

    /// Acquires the name and listening descriptor before any scene takes the terminal.
    package func listen(afterBind: ((String) throws -> Void)? = nil) throws -> Listener {
      guard let directory else {
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: EINVAL)
      }
      // A scan must never mistake a socket between bind and listen for a stale
      // instance. Stage beside the app directories to keep the entire original
      // sun_path budget available for the published name.
      let nonce = UInt64.random(in: .min ... .max)
      let staging = "\(DiscoverySocketEntry.root)/.launch-\(nonce)"
      guard sceneSocketAddress(for: socketPath) != nil,
        var addr = sceneSocketAddress(for: staging)
      else {
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: ENAMETOOLONG)
      }
      for path in [DiscoverySocketEntry.root, directory] {
        _ = path.withCString { unsafe mkdir($0, 0o755) }
        guard DiscoverySocketEntry.isPrivateDirectory(path) else {
          throw SceneDiscoveryServerError.failedToBind(path: path, errno: EACCES)
        }
      }

      if let entry = DiscoverySocketEntry(socketPath) {
        if let error = occupiedPathError(entry) { throw error }
        guard entry.removeIfUnchanged() else {
          throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: EADDRINUSE)
        }
      }

      let serverFD = sceneSocket()
      guard serverFD >= 0 else {
        throw SceneDiscoveryServerError.failedToCreateSocket(errno: errno)
      }
      var published = false
      defer { if !published { sceneClose(serverFD) } }
      guard sceneBind(serverFD, &addr) == 0 else {
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: errno)
      }
      guard let entry = DiscoverySocketEntry(staging), entry.isOwnedSocket else {
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: EACCES)
      }
      defer { _ = entry.removeIfUnchanged() }
      guard staging.withCString({ unsafe chmod($0, 0o600) }) == 0 else {
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: errno)
      }
      try afterBind?(staging)
      let flags = fcntl(serverFD, F_GETFL)
      guard flags >= 0, fcntl(serverFD, F_SETFL, flags | O_NONBLOCK) == 0,
        sceneListen(serverFD, 5) == 0
      else { throw SceneDiscoveryServerError.failedToListen(errno: errno) }
      guard let publicEntry = entry.publish(at: socketPath) else {
        let failure = errno
        if failure == EEXIST, let other = DiscoverySocketEntry(socketPath),
          let error = occupiedPathError(other)
        {
          throw error
        }
        throw SceneDiscoveryServerError.failedToBind(path: socketPath, errno: failure)
      }
      published = true
      return Listener(server: self, entry: publicEntry, descriptor: serverFD)
    }

    /// Withdrawal stops admission before the launch joins its tasks. Keep the
    /// descriptor reserved until the accept loop no longer uses its number.
    package final class Listener: Sendable {
      private struct State {
        var withdrawn = false
        var readiness: ListenerReadiness?
        var closing = false
      }

      private let state = Mutex(State())
      private let server: SceneDiscoveryServer
      private let entry: DiscoverySocketEntry
      private let descriptor: Int32

      init(server: SceneDiscoveryServer, entry: DiscoverySocketEntry, descriptor: Int32) {
        self.server = server
        self.entry = entry
        self.descriptor = descriptor
      }

      deinit { close() }

      package func withdraw() {
        state.withLock { state in
          guard !state.withdrawn else { return }
          state.withdrawn = true
          state.readiness?.stop()
          _ = entry.removeIfUnchanged()
        }
      }

      package func close() {
        withdraw()
        state.withLock { state in
          guard !state.closing else { return }
          state.closing = true
          if state.readiness == nil { sceneClose(descriptor) }
        }
      }

      package func run() async throws {
        guard let readiness = ListenerReadiness() else {
          throw SceneDiscoveryServerError.failedToListen(errno: errno)
        }
        let started = state.withLock { state in
          guard !state.withdrawn, state.readiness == nil else { return false }
          state.readiness = readiness
          return true
        }
        guard started else { return }
        defer {
          state.withLock { state in
            state.readiness = nil
            if state.closing { sceneClose(descriptor) }
          }
        }
        try await withTaskCancellationHandler {
          try await server.acceptClients(descriptor, readiness: readiness) {
            self.state.withLock { !$0.withdrawn }
          }
        } onCancel: {
          readiness.stop()
        }
      }
    }

    private func acceptClients(
      _ serverFD: Int32, readiness: ListenerReadiness, admitting: @Sendable () -> Bool
    ) async throws {
      // The queue runs the blocking syscall outside Swift's cooperative pool.
      // Waiting only when there is room also bounds the outstanding accepts.
      let worker = DispatchQueue(label: "SwiftTUI.scene-discovery")
      try await withThrowingTaskGroup(of: Void.self) { clients in
        var pendingClients = 0
        while !Task.isCancelled && admitting() {
          // Bound both live connections and completed child-task results.
          if pendingClients == 64 {
            _ = try await clients.next()
            pendingClients -= 1
            continue
          }
          let outcome = await withCheckedContinuation { continuation in
            worker.async { continuation.resume(returning: readiness.wait(for: serverFD)) }
          }
          switch outcome {
          case .ready: break
          case .stopped:
            clients.cancelAll()
            return
          case .invalidDescriptor:
            throw SceneDiscoveryServerError.failedToAccept(errno: EBADF)
          case .failed(let code):
            throw SceneDiscoveryServerError.failedToAccept(errno: code)
          }
          guard !Task.isCancelled, admitting() else { break }
          let clientFD = accept(serverFD)
          guard clientFD >= 0 else {
            let failure = errno
            // The client can leave before the server accepts it.
            let isOrdinary = [EAGAIN, EWOULDBLOCK, EINTR, ECONNABORTED].contains(failure)
            guard isOrdinary else {
              throw SceneDiscoveryServerError.failedToAccept(errno: failure)
            }
            continue
          }
          let flags = fcntl(clientFD, F_GETFL)
          guard flags >= 0, fcntl(clientFD, F_SETFL, flags | O_NONBLOCK) == 0 else {
            sceneClose(clientFD)
            continue
          }
          pendingClients += 1
          clients.addTask {
            await self.handleClient(fd: clientFD)
          }
        }
        clients.cancelAll()
      }
    }

    private func occupiedPathError(_ entry: DiscoverySocketEntry) -> SceneDiscoveryServerError? {
      guard entry.type == mode_t(S_IFSOCK) else {
        return .pathIsNotASocket(path: socketPath, fileType: Self.fileTypeName(entry.type))
      }
      guard entry.isOwnedSocket else { return .failedToBind(path: socketPath, errno: EACCES) }
      return entry.isLive ? .identifierAlreadyInUse(path: socketPath) : nil
    }

    private static func fileTypeName(_ type: mode_t) -> String {
      switch type {
      case mode_t(S_IFREG): "regular file"
      case mode_t(S_IFLNK): "symbolic link"
      case mode_t(S_IFDIR): "directory"
      case mode_t(S_IFIFO): "FIFO"
      case mode_t(S_IFCHR): "character device"
      case mode_t(S_IFBLK): "block device"
      default: "file of unknown type"
      }
    }

    private func handleClient(fd: Int32) async {
      defer { sceneClose(fd) }

      let raw: String
      do {
        guard let line = try await SocketLineFraming.readRequest(fd: fd) else { return }
        raw = line
      } catch {
        // recovery-ok: the client gets the error, and prints it.
        await SocketLineFraming.writeResponse("ERR Invalid or incomplete request\n", fd: fd)
        return
      }

      let response: SocketResponse
      do {
        let request = try SocketRequest.parse(raw)
        switch request {
        case .companion:
          response =
            companionURL.map(SocketResponse.companionURL)
            ?? .error("This instance has no browser companion.")
        case .list:
          response =
            sceneProvider.map { .sceneList($0()) }
            ?? .error("This instance does not offer scene listing.")
        case .attach(let sceneID):
          response =
            attachHandler?(sceneID)
            ?? .error("This instance does not offer terminal attachment.")
        }
      } catch {
        // recovery-ok: the client gets the error, and prints it.
        response = .error(String(describing: error))
      }

      let encoded: String
      do {
        encoded = try response.encode()
      } catch {
        // recovery-ok: the client gets the error, and prints it.
        encoded = "ERR \(SocketLineFraming.escapedMessage(String(describing: error)))\n"
      }

      await SocketLineFraming.writeResponse(encoded, fd: fd)
    }
  }
#endif

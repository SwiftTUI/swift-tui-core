import Dispatch
package import SwiftTUIPrimitives
import SwiftTUIRuntime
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

/// Blocking socket work must not occupy the Swift concurrency executor.
enum WebHostWorker {
  typealias Start = (@escaping @Sendable () -> Void) -> Int32

  #if os(Linux)
    private final class Context: Sendable {
      let body: @Sendable () -> Void
      init(_ body: @escaping @Sendable () -> Void) { self.body = body }
    }
  #endif

  static func start(_ body: @escaping @Sendable () -> Void) -> Int32 {
    #if os(Linux)
      let context = unsafe Unmanaged.passRetained(Context(body)).toOpaque()
      var thread = pthread_t()
      let result = unsafe pthread_create(
        &thread, nil,
        { pointer in
          guard let pointer = unsafe pointer else { return nil }
          let worker = unsafe Unmanaged<Context>.fromOpaque(pointer).takeRetainedValue()
          worker.body()
          return nil
        }, context)
      if result == 0 {
        pthread_detach(thread)
      } else {
        unsafe Unmanaged<Context>.fromOpaque(context).release()
      }
      return result
    #else
      Thread.detachNewThread(body)
      return 0
    #endif
  }

  static func backoff() {
    #if os(Linux)
      _ = usleep(100_000)
    #else
      Thread.sleep(forTimeInterval: 0.1)
    #endif
  }
}

/// The in-tree loopback HTTP + WebSocket host behind `WebHostRunner`.
///
/// This replaced the third-party-backed server: the four routes and the
/// handshake below are the entire surface the browser bundle needs, and
/// internalizing them removed the package's last external networking
/// dependency. Blocking socket calls run on dedicated `Thread`s only — a
/// blocked cooperative-pool worker can starve the whole runtime on narrow
/// machines — and Swift concurrency is bridged exclusively through
/// `AsyncStream` and the scene channel actor.
package struct WebHostLoopbackServer: WebHostServer {
  package static let maxMessageBytes = WebHostWebSocketWire.maxPayloadBytes

  package init() {}

  package func start(
    configuration: WebHostConfig,
    token: WebHostToken,
    scenes: [WebHostSceneDescriptor]
  ) async throws -> WebHostServerSession {
    let browserBundle = WebHostBrowserBundle(directory: configuration.browserAssetsPath)
    _ = try browserBundle.resource(for: "/")
    guard !scenes.isEmpty, Set(scenes.map(\.id)).count == scenes.count,
      scenes.filter(\.isDefault).count <= 1
    else {
      throw WebHostServerError.invalidScenes
    }
    var lastError: (any Error)?
    for port in configuration.candidatePorts {
      do {
        return try start(
          configuration: configuration,
          requestedPort: port,
          token: token,
          scenes: scenes
        )
      } catch {
        // recovery-ok: the next port may be free. The last failure is thrown.
        lastError = error
        if configuration.candidatePorts.count == 1 {
          throw error
        }
      }
    }
    throw lastError ?? WebHostServerError.unableToDetermineListeningPort
  }

  private func start(
    configuration: WebHostConfig,
    requestedPort: Int,
    token: WebHostToken,
    scenes: [WebHostSceneDescriptor]
  ) throws -> WebHostServerSession {
    let requestedPort = try UInt16(webHostPort: requestedPort)
    let listenerFD = WebHostSocket.createTCPSocket()
    guard WebHostSocket.isValid(listenerFD) else {
      throw WebHostServerError.listenerSetupFailed(code: WebHostSocket.lastError)
    }
    let bound = WebHostSocket.bindAndListen(
      listenerFD,
      bind: configuration.bind,
      port: requestedPort
    )
    guard bound.success else {
      WebHostSocket.close(listenerFD)
      if bound.invalidAddress {
        throw WebHostServerError.unsupportedBindAddress(configuration.bind)
      }
      throw WebHostServerError.listenerSetupFailed(code: bound.failureErrno)
    }
    guard let port = WebHostSocket.boundPort(listenerFD) else {
      WebHostSocket.close(listenerFD)
      throw WebHostServerError.unableToDetermineListeningPort
    }

    let scene = scenes.first(where: \.isDefault) ?? scenes[0]
    let channels = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, WebHostSceneChannel()) })
    let channel = channels[scene.id]!
    let routes = WebHostRouteTable(
      bind: configuration.bind,
      token: token,
      scenes: scenes,
      port: port,
      maxMessageBytes: Self.maxMessageBytes,
      browserBundle: WebHostBrowserBundle(directory: configuration.browserAssetsPath),
      customAssetToken: configuration.browserAssetsPath == nil ? nil : WebHostToken()
    )
    let coordinator = WebHostConnectionCoordinator(
      listenerFD: listenerFD,
      routes: routes,
      channels: channels
    )
    try coordinator.startAccepting()

    return WebHostServerSession(
      baseURL: sessionURL(scheme: "http", bind: configuration.bind, port: port, path: "/"),
      webSocketURL: sessionURL(
        scheme: "ws",
        bind: configuration.bind,
        port: port,
        path: "/ws/scene/\(scene.id)",
        token: token
      ),
      token: token,
      channel: channel,
      channels: channels,
      lifetime: coordinator.lifetime,
      stopAdmission: { coordinator.stopAdmission() },
      stopHandler: {
        await coordinator.stop()
      }
    )
  }
}

/// Only upgraded scene sockets may outlive the handshake admission budget.
struct WebHostHandshakeBudget {
  let limit: Int
  private var pending: Set<ObjectIdentifier> = []

  init(limit: Int = 32) { self.limit = limit }

  mutating func admit(_ id: ObjectIdentifier) -> Bool {
    guard pending.count < limit else { return false }
    return pending.insert(id).inserted
  }

  mutating func release(_ id: ObjectIdentifier) { pending.remove(id) }
}

/// A monotonic deadline shared by all reads of one HTTP head.
struct WebHostSocketDeadline {
  let end: ContinuousClock.Instant

  init(milliseconds: Int32, now: ContinuousClock.Instant = .now) {
    end = now.advanced(by: .milliseconds(milliseconds))
  }

  func remainingMilliseconds(at now: ContinuousClock.Instant = .now) -> Int32? {
    guard now < end else { return nil }
    let milliseconds = (end - now) / .milliseconds(1)
    return Int32(min(Double(Int32.max), milliseconds.rounded(.up)))
  }
}

/// Owns the listener descriptor, the accept thread, and the live connections.
final class WebHostConnectionCoordinator: Sendable {
  private struct State {
    var running = true
    var handshakes = WebHostHandshakeBudget()
    var connections: [ObjectIdentifier: WebHostLoopbackConnection] = [:]
    var readiness: WebHostListenerReadiness?
    var acceptThreadExited = false
    var stopWaiters: [CheckedContinuation<Void, Never>] = []

    var drained: Bool { acceptThreadExited && connections.isEmpty }

    mutating func takeWaitersIfDrained() -> [CheckedContinuation<Void, Never>] {
      guard drained else { return [] }
      defer { stopWaiters.removeAll() }
      return stopWaiters
    }
  }

  let lifetime = WebHostServerLifetime()
  private let listenerFD: WebHostSocketDescriptor
  private let routes: WebHostRouteTable
  private let channels: [WindowIdentifier: WebHostSceneChannel]
  private let issues = WebHostIssues()
  private let state = Mutex(State())

  init(
    listenerFD: WebHostSocketDescriptor,
    routes: WebHostRouteTable,
    channels: [WindowIdentifier: WebHostSceneChannel]
  ) {
    self.listenerFD = listenerFD
    self.routes = routes
    self.channels = channels
  }

  func startAccepting(
    start: WebHostWorker.Start = WebHostWorker.start,
    poll: (@Sendable (WebHostSocketDescriptor) -> WebHostSocket.PollOutcome)? = nil
  ) throws {
    // Readiness can expire before accept. Only this worker closes the listener,
    // so a blocking accept here could strand stop() waiting for another client.
    guard WebHostSocket.setBlocking(listenerFD, false),
      let readiness = WebHostListenerReadiness(listenerFD)
    else {
      let code = WebHostSocket.lastError
      finishAccepting()
      throw WebHostServerError.listenerSetupFailed(code: code)
    }
    state.withLock { $0.readiness = readiness }
    let status = start { [self] in
      acceptLoop(poll: poll ?? { readiness.wait(for: $0) })
    }
    guard status == 0 else {
      finishAccepting()
      throw WebHostServerError.listenerSetupFailed(code: status)
    }
  }

  func stopAdmission() {
    state.withLock { state in
      state.running = false
      state.readiness?.stop()
    }
  }

  /// Do not release the launch until the listener and all admitted sockets
  /// have closed. A new launch can immediately reuse the same port.
  func stop() async {
    stopAdmission()
    let connections = state.withLock { state in
      return Array(state.connections.values)
    }
    for connection in connections {
      connection.terminate()
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let alreadyExited = state.withLock { state in
        if state.drained {
          return true
        }
        state.stopWaiters.append(continuation)
        return false
      }
      if alreadyExited {
        continuation.resume()
      }
    }
  }

  private func acceptLoop(poll: (WebHostSocketDescriptor) -> WebHostSocket.PollOutcome) {
    while state.withLock({ $0.running }) {
      switch poll(listenerFD) {
      case .timedOut:
        continue
      case .failed(let code):
        reportStoppedListener("errno \(code)")
      case .invalidDescriptor:
        reportStoppedListener("The descriptor is not valid.")
      case .ready:
        guard state.withLock(\.running) else { break }
        let connectionFD = WebHostSocket.accept(listenerFD)
        guard WebHostSocket.isValid(connectionFD) else {
          let code = WebHostSocket.lastError
          if WebHostSocket.acceptWouldBlock(code) { continue }
          issues.reportFailedAccept(errno: code)
          // Resource exhaustion can leave the listener readable while accept fails.
          // Yield this dedicated thread before retrying or observing a concurrent stop.
          WebHostWorker.backoff()
          continue
        }
        // Inheritance of the listener's mode varies by OS. The connection's
        // dedicated reader and writer both require blocking sockets.
        guard WebHostSocket.setBlocking(connectionFD, true) else {
          let code = WebHostSocket.lastError
          WebHostSocket.close(connectionFD)
          issues.reportFailedAccept(errno: code)
          continue
        }
        WebHostSocket.configureNoSignalPipe(connectionFD)
        register(connectionFD: connectionFD)
        continue
      }
      break
    }

    finishAccepting()
  }

  private func finishAccepting() {
    WebHostSocket.close(listenerFD)
    let waiters = state.withLock { state in
      state.readiness = nil
      state.acceptThreadExited = true
      return state.takeWaitersIfDrained()
    }
    for waiter in waiters { waiter.resume() }
  }

  /// A listener that fails after ``stop()`` is not an issue.
  private func reportStoppedListener(_ cause: String) {
    guard state.withLock(\.running) else { return }
    issues.reportStoppedListener(cause)
    lifetime.listenerFailed(cause)
  }

  private func register(
    connectionFD: WebHostSocketDescriptor
  ) {
    let connection = WebHostLoopbackConnection(
      fd: connectionFD,
      routes: routes,
      channels: channels,
      issues: issues,
      onUpgrade: { [weak self] connection in
        self?.state.withLock { $0.handshakes.release(ObjectIdentifier(connection)) }
      },
      onClose: { [weak self] connection in
        guard let self else { return }
        let waiters = state.withLock { state in
          let id = ObjectIdentifier(connection)
          state.handshakes.release(id)
          state.connections[id] = nil
          return state.takeWaitersIfDrained()
        }
        for waiter in waiters { waiter.resume() }
      }
    )
    enum Admission { case admitted, stopping, refused }
    let admission = state.withLock { state -> Admission in
      let id = ObjectIdentifier(connection)
      guard state.running else { return .stopping }
      guard state.handshakes.admit(id) else { return .refused }
      state.connections[id] = connection
      return .admitted
    }
    guard admission == .admitted else {
      if admission == .refused { issues.reportRejection(.tooManyHandshakes) }
      // Retire an unadmitted descriptor before either worker starts.
      WebHostSocket.close(connectionFD)
      return
    }
    connection.start()
  }
}

/// One accepted socket: a reader thread that parses and dispatches, a writer
/// thread that drains the outbox, and — for WebSocket sessions — a bridge
/// task that speaks to the scene channel actor.
final class WebHostLoopbackConnection: Sendable {
  private struct OutboundRecord: Sendable {
    var bytes: [UInt8]
    var completion: (@Sendable (Bool) -> Void)?
  }

  private struct State {
    var outbox: [OutboundRecord] = []
    var budget = WebHostOutboundBudget(
      byteLimit: WebHostOutboundBudget.byteLimit + WebHostWebSocketWire.maxOutboundFrameHeaderBytes)
    var outboxFinished = false
    var readerDone = false
    var writerDone = false
    var bridgeDone = true
    var terminated = false
    var closed = false
  }

  private let fd: WebHostSocketDescriptor
  private let routes: WebHostRouteTable
  private let channels: [WindowIdentifier: WebHostSceneChannel]
  private let issues: WebHostIssues
  private let headDeadline = WebHostSocketDeadline(milliseconds: 10_000)
  private let onUpgrade: @Sendable (WebHostLoopbackConnection) -> Void
  private let onClose: @Sendable (WebHostLoopbackConnection) -> Void
  private let state = Mutex(State())
  private let outboxSignal = DispatchSemaphore(value: 0)

  private static let headByteLimit = 64 * 1024
  private static let writePollTimeoutMilliseconds: Int32 = 5_000
  private static let drainTimeoutMilliseconds: Int32 = 2_000

  init(
    fd: WebHostSocketDescriptor,
    routes: WebHostRouteTable,
    channels: [WindowIdentifier: WebHostSceneChannel],
    issues: WebHostIssues = WebHostIssues(),
    onUpgrade: @escaping @Sendable (WebHostLoopbackConnection) -> Void,
    onClose: @escaping @Sendable (WebHostLoopbackConnection) -> Void
  ) {
    self.fd = fd
    self.routes = routes
    self.channels = channels
    self.issues = issues
    self.onUpgrade = onUpgrade
    self.onClose = onClose
  }

  func start(startWorker: WebHostWorker.Start = WebHostWorker.start) {
    // Start the writer first. It sleeps until a reader enqueues a response
    // or termination wakes it. Only acknowledge workers that never started.
    let writer = startWorker { [self] in writeLoop() }
    let reader = writer == 0 ? startWorker { [self] in readLoop() } : writer
    guard reader != 0 else { return }
    issues.reportFailedAccept(errno: reader)
    terminate()
    if writer != 0 { writerExit() }
    readerExit()
  }

  /// Safe from any thread, idempotent: wakes both IO threads by shutting the
  /// socket down in both directions. The descriptor itself closes only after
  /// both threads have finished with it.
  func terminate() {
    var abandoned: [OutboundRecord] = []
    let shouldShutdown = state.withLock { state in
      guard !state.terminated, !state.closed else {
        return false
      }
      state.terminated = true
      // Do not let the last exiting worker close and recycle fd before shutdown.
      WebHostSocket.shutdownBoth(fd)
      abandoned = state.outbox
      state.outbox.removeAll()
      for record in abandoned { state.budget.release(record.bytes.count) }
      return true
    }
    if shouldShutdown { outboxSignal.signal() }
    for record in abandoned { record.completion?(false) }
  }

  // MARK: - Writer

  private func enqueue(
    _ bytes: [UInt8],
    completion: (@Sendable (Bool) -> Void)? = nil
  ) {
    let (accepted, overflowed) = state.withLock { state in
      guard !state.outboxFinished, !state.terminated else {
        return (false, false)
      }
      guard state.budget.admit(bytes.count) else { return (false, true) }
      state.outbox.append(OutboundRecord(bytes: bytes, completion: completion))
      return (true, false)
    }
    if accepted {
      outboxSignal.signal()
    } else {
      if overflowed { issues.reportRejection(.outputBacklog) }
      completion?(false)
      terminate()
    }
  }

  private func writeRecord(_ bytes: [UInt8]) async -> Bool {
    await withCheckedContinuation { continuation in
      enqueue(bytes) { succeeded in continuation.resume(returning: succeeded) }
    }
  }

  private func finishWrites() {
    state.withLock { state in
      state.outboxFinished = true
    }
    outboxSignal.signal()
  }

  private func writeLoop() {
    while true {
      outboxSignal.wait()
      while true {
        let (item, finished, terminated) = state.withLock { state in
          (
            state.terminated || state.outbox.isEmpty ? nil : state.outbox.removeFirst(),
            state.outboxFinished,
            state.terminated
          )
        }
        if terminated {
          writerExit()
          return
        }
        guard let item else {
          if finished {
            WebHostSocket.shutdownWrites(fd)
            writerExit()
            return
          }
          break
        }
        let succeeded = WebHostSocket.sendAll(
          fd, item.bytes, pollTimeoutMilliseconds: Self.writePollTimeoutMilliseconds)
        state.withLock { $0.budget.release(item.bytes.count) }
        item.completion?(succeeded)
        guard succeeded else {
          terminate()
          writerExit()
          return
        }
      }
    }
  }

  private func writerExit() {
    let closeNow = state.withLock { state in
      state.writerDone = true
      return state.readerDone && state.bridgeDone && !state.closed
    }
    if closeNow {
      closeDescriptor()
    }
  }

  // MARK: - Reader

  private func readLoop() {
    defer { readerExit() }

    let headBytes: [UInt8]
    switch readRequestHead() {
    case .complete(let bytes): headBytes = bytes
    case .closed:
      finishWrites()
      return
    case .rejected(let rejection):
      issues.reportRejection(rejection)
      finishWrites()
      return
    }
    let routed: WebHostRouteTable.RoutedRequest
    do throws(WebHostRejection) {
      routed = routes.route(try WebHostHTTPRequestHead.parse(headBytes: headBytes))
    } catch {
      // recovery-reported: webHost.clientRejected, where the answer is sent.
      routed = .plain(.badRequest(error))
    }

    switch routed {
    case .plain(let response):
      if let rejection = response.rejection { issues.reportRejection(rejection) }
      enqueue(response.serialized())
      finishWrites()
      drainIncoming()
    case .webSocketUpgrade(let acceptResponse, let sceneID):
      guard let channel = channels[sceneID] else {
        enqueue(WebHostHTTPResponse.notFound().serialized())
        finishWrites()
        return
      }
      onUpgrade(self)
      enqueue(acceptResponse.serialized())
      runWebSocketSession(channel: channel)
      drainIncoming()
    }
  }

  private func readerExit() {
    let closeNow = state.withLock { state in
      state.readerDone = true
      return state.writerDone && state.bridgeDone && !state.closed
    }
    if closeNow {
      closeDescriptor()
    }
  }

  private func bridgeExit() {
    let closeNow = state.withLock { state in
      state.bridgeDone = true
      return state.readerDone && state.writerDone && !state.closed
    }
    if closeNow { closeDescriptor() }
  }

  private func closeDescriptor() {
    let shouldClose = state.withLock { state in
      guard !state.closed else {
        return false
      }
      state.closed = true
      return true
    }
    guard shouldClose else {
      return
    }
    WebHostSocket.close(fd)
    onClose(self)
  }

  private enum RequestHead {
    case complete([UInt8])
    /// The client sent nothing. A browser opens connections that it does not
    /// use, so this is not an issue.
    case closed
    case rejected(WebHostRejection)
  }

  /// Reads through the head's terminating blank line, bounded in both bytes
  /// and time so a stalled or hostile client cannot hold the thread.
  private func readRequestHead() -> RequestHead {
    var bytes: [UInt8] = []
    var incomplete: RequestHead { bytes.isEmpty ? .closed : .rejected(.incompleteRequest) }
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !bytes.suffix(4).elementsEqual([13, 10, 13, 10]) {
      guard bytes.count < Self.headByteLimit else { return .rejected(.oversizedRequest) }
      guard let remaining = headDeadline.remainingMilliseconds() else { return incomplete }
      switch WebHostSocket.poll(
        fd, events: WebHostSocket.readEvents, timeoutMilliseconds: remaining)
      {
      case .ready:
        break
      case .timedOut, .failed, .invalidDescriptor:
        return incomplete
      }
      let count = WebHostSocket.receive(fd, into: &buffer)
      guard count > 0, ContinuousClock.now < headDeadline.end else { return incomplete }
      guard count <= Self.headByteLimit - bytes.count else { return .rejected(.oversizedRequest) }
      bytes.append(contentsOf: buffer.prefix(count))
    }
    return .complete(bytes)
  }

  /// After the write side has finished, give the client a bounded window to
  /// acknowledge and close so the response is not cut off by a reset.
  private func drainIncoming() {
    var buffer = [UInt8](repeating: 0, count: 4096)
    for _ in 0..<8 {
      // A forced shutdown already discarded the response and stopped reads.
      guard !state.withLock(\.terminated) else { return }
      switch WebHostSocket.poll(
        fd, events: WebHostSocket.readEvents, timeoutMilliseconds: Self.drainTimeoutMilliseconds)
      {
      case .ready:
        if WebHostSocket.receive(fd, into: &buffer) <= 0 {
          return
        }
      case .timedOut, .failed, .invalidDescriptor:
        return
      }
    }
  }

  // MARK: - WebSocket session

  private func runWebSocketSession(channel: WebHostSceneChannel) {
    let clientQueue = WebHostIngressQueue<WebHostSocketMessage>()
    let clientStream = clientQueue.stream()

    // The bridge task owns the channel conversation. It never blocks: writes
    // go through the outbox, and the writer thread does the blocking. It must
    // end *naturally* — when the channel detaches and finishes the output
    // stream — never by cancellation: cancelling it as the reader exits would
    // end the `for await` before the close frame the channel echoes back has
    // been drained, and the client would see a bare FIN instead of the close.
    // Natural termination is guaranteed: the reader's `finish()` on the client
    // stream drives the channel to detach, and detach finishes this output.
    state.withLock { $0.bridgeDone = false }
    Task { [channel] in
      defer { bridgeExit() }
      let (output, token) = await channel.attachSocket(client: clientStream) { self.terminate() }
      for await message in output {
        switch message {
        case .text(let text):
          guard
            await writeRecord(
              WebHostWebSocketWire.encodeFrame(opcode: .text, payload: Array(text.utf8)))
          else { return }
        case .data(let bytes):
          let succeeded = await writeRecord(
            WebHostWebSocketWire.encodeFrame(opcode: .binary, payload: bytes))
          if let token {
            await channel.completeOutput(
              token: token, byteCount: bytes.count, succeeded: succeeded)
          }
          guard succeeded else { return }
        case .close(let code, let reason):
          _ = await writeRecord(WebHostWebSocketWire.encodeClose(code: code, reason: reason))
        }
      }
      finishWrites()
    }

    var decoder = WebHostWebSocketWire.FrameDecoder()
    var assembler = WebHostWebSocketWire.MessageAssembler(
      maxMessageBytes: routes.maxMessageBytes)
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    defer {
      clientQueue.finish()
      let snapshot = clientQueue.snapshot
      Task { await channel.recordSocketIngress(snapshot) }
    }

    while true {
      let count = WebHostSocket.receive(fd, into: &buffer)
      guard count > 0 else {
        return
      }
      decoder.append(buffer.prefix(count))

      while true {
        let frame: WebHostWebSocketWire.Frame?
        do {
          frame = try decoder.nextFrame()
        } catch {
          // recovery-reported: webHost.clientRejected
          handleWireFailure(decodeError: error, clientQueue: clientQueue)
          return
        }
        guard let frame else {
          break
        }

        let event: WebHostWebSocketWire.AssembledEvent?
        do {
          event = try assembler.assemble(frame)
        } catch {
          // recovery-reported: webHost.clientRejected
          handleWireFailure(assemblyError: error, clientQueue: clientQueue)
          return
        }

        switch event {
        case nil:
          continue
        case .ping(let payload):
          enqueue(WebHostWebSocketWire.encodeFrame(opcode: .pong, payload: payload))
        case .pong:
          continue
        case .closeReceived:
          // The channel echoes the close back out, which is what makes the
          // writer send the closing frame; see `WebHostSceneChannel.receive`.
          clientQueue.offer(.normalClose, bytes: 0)
          return
        case .message(let message):
          let byteCount: Int
          switch message {
          case .data(let bytes): byteCount = bytes.count
          case .text(let text): byteCount = text.utf8.count
          case .close: byteCount = 0
          }
          guard clientQueue.offer(message, bytes: byteCount) else {
            // Abort explicitly; never drop a release/control and keep accepting
            // later events on the same connection.
            issues.reportRejection(.inputFlood)
            clientQueue.discardBuffered()
            terminate()
            return
          }
        }
      }
    }
  }

  /// Size violations travel through the channel as a synthesized 1009 close —
  /// the channel echoes it to the wire and detaches, exactly as the previous
  /// server backend behaved. Protocol violations never reach the
  /// channel: the close frame is written directly and the connection ends.
  private func handleWireFailure(
    decodeError: WebHostWebSocketWire.DecodeError? = nil,
    assemblyError: WebHostWebSocketWire.AssemblyError? = nil,
    clientQueue: WebHostIngressQueue<WebHostSocketMessage>
  ) {
    let isTooLarge: Bool
    switch (decodeError, assemblyError) {
    case (.payloadTooLarge, _), (_, .messageTooLarge):
      isTooLarge = true
    default:
      isTooLarge = false
    }

    let cause =
      decodeError.map { String(describing: $0) }
      ?? assemblyError.map { String(describing: $0) }
    issues.reportRejection(isTooLarge ? .oversizedMessage : .protocolViolation, detail: cause)
    if isTooLarge {
      clientQueue.offer(
        .close(
          code: 1009,
          reason: "WebHost WebSocket message exceeded \(routes.maxMessageBytes) bytes."
        ), bytes: 0
      )
    } else {
      enqueue(WebHostWebSocketWire.encodeClose(code: 1002, reason: "WebSocket protocol error."))
      finishWrites()
    }
  }
}

/// The four routes the browser bundle uses, plus token and origin policy.
/// Pure request-to-response mapping; no IO.
struct WebHostRouteTable: Sendable {
  var bind: String
  var token: WebHostToken
  var scenes: [WebHostSceneDescriptor]
  var port: Int
  var maxMessageBytes: Int
  var browserBundle: WebHostBrowserBundle = .bundled
  var customAssetToken: WebHostToken?
  private var assetCookieName: String { "SwiftTUIWebHostAssets-\(port)" }

  enum RoutedRequest: Equatable, Sendable {
    case plain(WebHostHTTPResponse)
    case webSocketUpgrade(WebHostHTTPResponse, sceneID: WindowIdentifier)
  }

  func route(
    _ head: WebHostHTTPRequestHead
  ) -> RoutedRequest {
    guard head.method == "GET" else {
      return .plain(.notFound())
    }

    if let scene = scenes.first(where: { head.path == "/ws/scene/\($0.id)" }) {
      return webSocketUpgrade(head, sceneID: scene.id)
    }

    var response: WebHostHTTPResponse
    switch head.path {
    case "/":
      guard isAuthorized(head) else { return .plain(.forbidden(.wrongToken)) }
      response = resourceResponse(for: "/")
      if let customAssetToken, response.status == 200 {
        // Cookies cross ports. Only custom static resources accept this independent
        // value, and each listener uses a separate cookie name.
        response.headers.append(
          (
            "Set-Cookie",
            "\(assetCookieName)=\(customAssetToken.rawValue); Path=/; SameSite=Strict; HttpOnly"
          ))
      }
    case "/scene-manifest.json":
      guard isAuthorized(head) else { return .plain(.forbidden(.wrongToken)) }
      response = .ok(
        body: Array(Self.sceneManifest(scenes).utf8), contentType: "application/json; charset=utf-8"
      )
    default:
      if let customAssetToken, !isAuthorized(head), !hasAssetCookie(head, token: customAssetToken) {
        return .plain(.forbidden(.wrongToken))
      }
      response = resourceResponse(for: head.path)
    }
    response.headers.append(("Cache-Control", "no-store"))
    response.headers.append(("Referrer-Policy", "no-referrer"))
    return .plain(response)
  }

  private func resourceResponse(for path: String) -> WebHostHTTPResponse {
    do {
      let resource = try browserBundle.resource(for: path)
      return .ok(body: Array(resource.data), contentType: resource.contentType)
    } catch {
      // recovery-ok: a browser asks for files that a page does not have, such
      // as its icon, and gets the answer 404.
      return .notFound()
    }
  }

  private func webSocketUpgrade(
    _ head: WebHostHTTPRequestHead, sceneID: WindowIdentifier
  ) -> RoutedRequest {
    guard head.version == "HTTP/1.1", !head.hasDuplicateSingletonHeaders,
      head.headerValue("Host")?.isEmpty == false
    else { return .plain(.badRequest(.malformedUpgrade)) }
    guard isAuthorized(head) else {
      return .plain(.forbidden(.wrongToken))
    }
    let originPolicy = WebHostOriginPolicy(bind: bind)
    guard
      originPolicy.allows(
        origin: head.headerValue("Origin"), port: port,
        requestAuthority: head.headerValue("Host"))
    else {
      return .plain(.forbidden(.foreignOrigin))
    }

    guard
      head.containsHeaderToken("Upgrade", token: "websocket"),
      head.containsHeaderToken("Connection", token: "upgrade"),
      head.headerValue("Sec-WebSocket-Version") == "13",
      let clientKey = head.headerValue("Sec-WebSocket-Key"),
      let nonce = Data(base64Encoded: clientKey), nonce.count == 16,
      nonce.base64EncodedString() == clientKey
    else {
      return .plain(.badRequest(.malformedUpgrade))
    }

    return .webSocketUpgrade(
      WebHostHTTPResponse(
        status: 101,
        reason: "Switching Protocols",
        headers: [
          ("Upgrade", "websocket"),
          ("Connection", "Upgrade"),
          ("Sec-WebSocket-Accept", WebHostWebSocketWire.acceptKey(forClientKey: clientKey)),
        ]
      ), sceneID: sceneID
    )
  }

  private func isAuthorized(_ head: WebHostHTTPRequestHead) -> Bool {
    guard let queryToken = head.query["token"] else { return false }
    return constantTimeEquals(queryToken, token.rawValue)
  }

  private func hasAssetCookie(_ head: WebHostHTTPRequestHead, token: WebHostToken) -> Bool {
    guard head.query["token"] == nil, let cookie = head.headerValue("Cookie") else { return false }
    return cookie.utf8.split(separator: 59).contains { field in
      let parts = field.split(separator: 61, maxSplits: 1, omittingEmptySubsequences: false).map {
        String(decoding: trimmingHTTPWhitespace($0), as: UTF8.self)
      }
      return parts.count == 2 && parts[0] == assetCookieName
        && constantTimeEquals(parts[1], token.rawValue)
    }
  }

  static func sceneManifest(_ scenes: [WebHostSceneDescriptor]) -> String {
    SceneManifest(
      defaultSceneID: nil,
      scenes: scenes.map {
        SceneDescriptor(id: $0.id, title: $0.title, isDefault: $0.isDefault)
      }
    ).canonicalJSONString
  }

}

private func constantTimeEquals(
  _ lhs: String,
  _ rhs: String
) -> Bool {
  let lhsBytes = Array(lhs.utf8)
  let rhsBytes = Array(rhs.utf8)
  var difference = UInt8(lhsBytes.count == rhsBytes.count ? 0 : 1)
  let count = max(lhsBytes.count, rhsBytes.count)
  var index = 0
  while index < count {
    let lhsByte = index < lhsBytes.count ? lhsBytes[index] : 0
    let rhsByte = index < rhsBytes.count ? rhsBytes[index] : 0
    difference |= lhsByte ^ rhsByte
    index += 1
  }
  return difference == 0
}

private func sessionURL(
  scheme: String,
  bind: String,
  port: Int,
  path: String,
  token: WebHostToken? = nil
) -> URL {
  var components = URLComponents()
  components.scheme = scheme
  components.host = bind == "0.0.0.0" ? "127.0.0.1" : bind
  components.port = port
  components.path = path
  if let token {
    components.queryItems = [
      URLQueryItem(name: "token", value: token.rawValue)
    ]
  }
  return components.url!
}

extension UInt16 {
  fileprivate init(
    webHostPort port: Int
  ) throws {
    guard port >= 0, port <= Int(UInt16.max) else {
      throw WebHostServerError.unsupportedPort(port)
    }
    self = UInt16(port)
  }
}

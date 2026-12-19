// HTTP field names and tokens use ASCII case folding and optional SP / HTAB.
private func matchesASCII(_ bytes: some Collection<UInt8>, _ token: String) -> Bool {
  func fold(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
  return bytes.elementsEqual(token.utf8) { fold($0) == fold($1) }
}

func trimmingHTTPWhitespace(_ bytes: Substring.UTF8View) -> Substring.UTF8View {
  var result = bytes
  while result.first == 32 || result.first == 9 { result = result.dropFirst() }
  while result.last == 32 || result.last == 9 { result = result.dropLast() }
  return result
}

/// A parsed HTTP/1.1 request head: the request line plus headers, without any
/// body. The loopback server answers `GET`s and WebSocket upgrades only, and
/// closes the connection after every plain response, so the head is all it
/// ever reads.
struct WebHostHTTPRequestHead: Equatable, Sendable {
  var method: String
  var version: String = "HTTP/1.1"
  var path: String
  var query: [String: String]
  var headers: [(name: String, value: String)]

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.method == rhs.method && lhs.version == rhs.version && lhs.path == rhs.path
      && lhs.query == rhs.query
      && lhs.headers.elementsEqual(rhs.headers, by: ==)
  }

  func headerValue(
    _ name: String
  ) -> String? {
    headers.first { matchesASCII($0.name.utf8, name) }?.value
  }

  func headerValues(_ name: String) -> [String] {
    headers.filter { matchesASCII($0.name.utf8, name) }.map(\.value)
  }

  func containsHeaderToken(_ name: String, token: String) -> Bool {
    headerValues(name).contains { value in
      value.utf8.split(separator: 44).contains {
        matchesASCII(trimmingHTTPWhitespace($0), token)
      }
    }
  }

  var hasDuplicateSingletonHeaders: Bool {
    ["Host", "Origin", "Sec-WebSocket-Key", "Sec-WebSocket-Version"].contains {
      headerValues($0).count > 1
    }
  }

  private static func isTokenByte(_ byte: UInt8) -> Bool {
    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
      || "!#$%&'*+-.^_`|~".utf8.contains(byte)
  }

  /// Parses one request head from the bytes up to (and including) the blank
  /// line. The caller answers anything malformed with 400.
  static func parse(
    headBytes: [UInt8]
  ) throws(WebHostRejection) -> WebHostHTTPRequestHead {
    // Delimiters are wire octets. Unicode grapheme segmentation must never
    // hide an ASCII colon, space or line boundary beside a combining scalar.
    guard headBytes.suffix(4).elementsEqual([13, 10, 13, 10]) else { throw .malformedRequest }
    let rawLines = headBytes.split(separator: 10, omittingEmptySubsequences: false)
    guard rawLines.last?.isEmpty == true,
      rawLines.dropLast().allSatisfy({ $0.last == 13 })
    else { throw .malformedRequest }
    let lines = rawLines.dropLast().map { $0.dropLast() }
    guard let requestLine = lines.first else { throw .malformedRequest }
    let parts = requestLine.split(separator: 32, omittingEmptySubsequences: false)
    guard parts.count == 3, !parts[0].isEmpty, parts[0].allSatisfy(isTokenByte),
      parts[1].first == 47, parts[1].allSatisfy({ $0 > 32 && $0 != 127 && $0 != 35 }),
      parts[2].elementsEqual("HTTP/1.1".utf8) || parts[2].elementsEqual("HTTP/1.0".utf8)
    else { throw .malformedRequest }

    func decoded(_ bytes: ArraySlice<UInt8>) -> String? {
      func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
      }
      guard let raw = String(validating: bytes, as: UTF8.self) else { return nil }
      guard bytes.contains(37) else { return raw }
      var output: [UInt8] = []
      var input = bytes.makeIterator()
      while let byte = input.next() {
        if byte == 37 {
          guard let high = input.next().flatMap(hex), let low = input.next().flatMap(hex)
          else { return nil }
          output.append(high * 16 + low)
        } else {
          output.append(byte)
        }
      }
      return String(validating: output, as: UTF8.self)
    }
    let target = parts[1].split(separator: 63, maxSplits: 1, omittingEmptySubsequences: false)
    guard let path = decoded(target[0]) else { throw .malformedRequest }
    var query: [String: String] = [:]
    if target.count == 2 {
      for pair in target[1].split(separator: 38) {
        let fields = pair.split(separator: 61, maxSplits: 1, omittingEmptySubsequences: false)
        guard let key = decoded(fields[0]),
          let value = fields.count == 2 ? decoded(fields[1]) : ""
        else { throw .malformedRequest }
        query[key] = value
      }
    }

    var headers: [(name: String, value: String)] = []
    for line in lines.dropFirst().dropLast() {
      guard let colon = line.firstIndex(of: 58) else { throw .malformedHeader }
      let name = line[..<colon]
      var value = line[line.index(after: colon)...]
      guard !name.isEmpty, name.allSatisfy(isTokenByte),
        value.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
      else { throw .malformedHeader }
      while value.first == 32 || value.first == 9 { value = value.dropFirst() }
      while value.last == 32 || value.last == 9 { value = value.dropLast() }
      // Field values may contain opaque obs-text octets; protocol-specific
      // consumers still validate their own ASCII/base64 grammar.
      let field =
        String(validating: value, as: UTF8.self)
        ?? String(String.UnicodeScalarView(value.map { Unicode.Scalar($0) }))
      headers.append((String(decoding: name, as: UTF8.self), field))
    }
    let result = WebHostHTTPRequestHead(
      method: String(decoding: parts[0], as: UTF8.self),
      version: String(decoding: parts[2], as: UTF8.self), path: path, query: query, headers: headers
    )
    guard !result.hasDuplicateSingletonHeaders else { throw .duplicateHeader }
    if result.version == "HTTP/1.1", result.headerValue("Host")?.isEmpty != false {
      throw .missingHost
    }
    return result
  }

}

/// A response the loopback server writes and then closes the connection —
/// except for `101`, which hands the socket over to the WebSocket session.
struct WebHostHTTPResponse: Equatable, Sendable {
  var status: Int
  var reason: String
  var headers: [(name: String, value: String)]
  var body: [UInt8]
  /// Why the request was refused, for the report. The client does not get it.
  var rejection: WebHostRejection?

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.status == rhs.status && lhs.reason == rhs.reason && lhs.body == rhs.body
      && lhs.headers.elementsEqual(rhs.headers, by: ==)
  }

  init(
    status: Int,
    reason: String,
    headers: [(name: String, value: String)] = [],
    body: [UInt8] = []
  ) {
    self.status = status
    self.reason = reason
    self.headers = headers
    self.body = body
  }

  static func ok(
    body: [UInt8],
    contentType: String
  ) -> WebHostHTTPResponse {
    WebHostHTTPResponse(
      status: 200,
      reason: "OK",
      headers: [("Content-Type", contentType)],
      body: body
    )
  }

  static func forbidden(_ rejection: WebHostRejection) -> WebHostHTTPResponse {
    var response = WebHostHTTPResponse(
      status: 403,
      reason: "Forbidden",
      headers: [("Content-Type", "text/plain; charset=utf-8")],
      body: Array("Forbidden\n".utf8)
    )
    response.rejection = rejection
    return response
  }

  static func notFound() -> WebHostHTTPResponse {
    WebHostHTTPResponse(
      status: 404,
      reason: "Not Found",
      headers: [("Content-Type", "text/plain; charset=utf-8")],
      body: Array("Not Found\n".utf8)
    )
  }

  static func badRequest(_ rejection: WebHostRejection) -> WebHostHTTPResponse {
    var response = WebHostHTTPResponse(
      status: 400,
      reason: "Bad Request",
      headers: [("Content-Type", "text/plain; charset=utf-8")],
      body: Array("Bad Request\n".utf8)
    )
    response.rejection = rejection
    return response
  }

  /// Serialized wire form. Plain responses always carry `Connection: close` —
  /// one request per connection keeps the server free of keep-alive timers and
  /// pipelining; on loopback the reconnect cost is negligible. `101` carries
  /// its own `Connection: Upgrade` header instead, and no length.
  func serialized() -> [UInt8] {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    for header in headers {
      head += "\(header.name): \(header.value)\r\n"
    }
    if status != 101 {
      head += "Content-Length: \(body.count)\r\n"
      head += "Connection: close\r\n"
    }
    head += "\r\n"
    return Array(head.utf8) + body
  }
}

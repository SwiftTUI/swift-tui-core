import Foundation
import Testing

@testable import SwiftTUIWebHost

@Suite struct WebHostProtocolValidationTests {
  @Test func tokensAndPercentDecoding() throws {
    var wire = Array("GET /%E9%9B%AA?x=%26%3d+ HTTP/1.1\r\nhOSt: localhost\r\n".utf8)
    wire += Array("Connection: x, \tUpGraDe\t , other\r\nX-Opaque: ".utf8)
    wire += [255, 13, 10, 13, 10]
    let head = try WebHostHTTPRequestHead.parse(headBytes: wire)
    #expect(head.path == "/雪")
    #expect(head.query == ["x": "&=+"])
    #expect(head.headerValue("x-oPAQUE") == "ÿ")
    #expect(head.containsHeaderToken("CONNECTION", token: "upgrade"))
    #expect(!head.containsHeaderToken("connection", token: "grade"))
    for suffix in ["%", "%a", "%xx", "%ff", "?a=%C0%AF"] {
      let bytes = Array("GET /\(suffix) HTTP/1.1\r\nHost: a\r\n\r\n".utf8)
      #expect(throws: WebHostRejection.malformedRequest) {
        try WebHostHTTPRequestHead.parse(headBytes: bytes)
      }
    }
  }

  @Test func httpDelimitersAreOctetsBesideCombiningScalars() throws {
    let text = "GET /?key=\u{0301}value HTTP/1.1\r\nHost: localhost\r\nX-Value:\u{0301}text\r\n\r\n"
    let head = try WebHostHTTPRequestHead.parse(headBytes: Array(text.utf8))
    #expect(head.query["key"] == "\u{0301}value")
    #expect(head.headerValue("X-Value") == "\u{0301}text")
  }

  @Test(arguments: [
    "GET / HTTP/1.1\r\n\r\n",
    "GET / HTTP/1.1\r\nHost: a\r\nHOST: b\r\n\r\n",
    "GET / HTTP/1.1\r\nHost: a\r\nX: a\u{0000}b\r\n\r\n",
    "GET / HTTP/1.1\r\nHost: a\r\n folded: b\r\n\r\n",
    "GET /#fragment HTTP/1.1\r\nHost: a\r\n\r\n",
    "GET /%zz HTTP/1.1\r\nHost: a\r\n\r\n",
  ]) func invalidRequestHeadsAreRejected(_ request: String) {
    #expect(throws: WebHostRejection.self) {
      try WebHostHTTPRequestHead.parse(headBytes: Array(request.utf8))
    }
  }

  @Test(arguments: [[UInt8(3)], [3, 237], [3, 232, 255]])
  func invalidCloseBodiesAreRejected(_ payload: [UInt8]) {
    var assembler = WebHostWebSocketWire.MessageAssembler(maxMessageBytes: 1024)
    #expect(throws: WebHostWebSocketWire.AssemblyError.invalidClosePayload) {
      try assembler.assemble(.init(fin: true, opcode: .close, payload: payload))
    }
  }

  @Test func longLengthMustAlsoBeMinimal() {
    var decoder = WebHostWebSocketWire.FrameDecoder()
    decoder.append([0x82, 0xff, 0, 0, 0, 0, 0, 0, 0xff, 0xff])
    #expect(throws: WebHostWebSocketWire.DecodeError.nonMinimalPayloadLength) {
      try decoder.nextFrame()
    }
  }

  @Test func wildcardOriginMatchesTheRequestAuthority() {
    let policy = WebHostOriginPolicy(bind: "0.0.0.0")
    #expect(
      policy.allows(
        origin: "http://192.168.1.20:9123", port: 9123,
        requestAuthority: "192.168.1.20:9123"))
    #expect(
      !policy.allows(
        origin: "http://192.168.1.21:9123", port: 9123,
        requestAuthority: "192.168.1.20:9123"))
    #expect(
      !policy.allows(
        origin: "http://evil.example:9123", port: 9123,
        requestAuthority: "192.168.1.20:9123"))
    #expect(!policy.allows(origin: "http://user@localhost:9123", port: 9123))
  }
}

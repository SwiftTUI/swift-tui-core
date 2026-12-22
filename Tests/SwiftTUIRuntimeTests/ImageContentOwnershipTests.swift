import Foundation
import SwiftTUIVendorPNG
import Testing

@_spi(Host) @testable import SwiftTUIRuntime

#if canImport(Darwin)
  import Darwin
#elseif canImport(Musl)
  import Musl
#elseif canImport(Glibc)
  import Glibc
#endif

struct ImageContentOwnershipTests {
  @Test("STUI-301: colliding sampled byte keys remain exact and retired owners never alias")
  func byteIdentityAndRetirement() throws {
    let repository = ImageContentRepository(maxEntries: 1, maxBytes: 2_000_000)
    var bytes = try wireTestPNG(1, commentChunk: wireTestCommentChunk(textBytes: 4096))
    bytes[2048] = 7
    var changed = bytes
    changed[2048] = 9
    var first = repository.content(for: .embeddedImage(bytes))
    let firstID = try #require(first?.id)
    weak let lifetime = first
    #expect(repository.content(for: .embeddedImage(bytes)) === first)
    let second = try #require(repository.content(for: .embeddedImage(changed)))
    #expect(second.id != firstID)
    #expect(second.bytes[2048] == 9)
    #expect(first?.bytes[2048] == 7)
    first = nil
    #expect(lifetime == nil)
    let reacquired = try #require(repository.content(for: .embeddedImage(bytes)))
    #expect(reacquired.id != firstID)
    #expect(repository.snapshot.entries == 1)
    #expect(repository.snapshot.bytes <= 2_000_000)
    repository.removeAll()
    #expect(repository.snapshot.entries == 0)
    #expect(repository.snapshot.bytes == 0)
  }

  @Test(
    "unchanged file wire frames read once; replacement invalidates content and decoded geometry")
  func fileFramesAndReplacement() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("image.png")
    let original = try makePNGBytes(
      width: 2, height: 1,
      pixels: [rgbaPixel(red: 255, green: 0, blue: 0), rgbaPixel(red: 0, green: 0, blue: 255)])
    try Data(original).write(to: file)
    let contents = ImageContentRepository()
    let repository = ImageAssetRepository(contentRepository: contents)
    let source = ImageSource.fileURL(file.absoluteString)
    let initial = try #require(
      repository.resolve(source, resourceRoots: [], cellPixelSize: .init(width: 1, height: 1)))
    #expect(initial.pixelSize == .init(width: 2, height: 1))
    let attachment = RasterImageAttachment(
      identity: Identity(components: ["picture"]),
      bounds: .init(origin: .zero, size: .init(width: 20, height: 10)), source: source,
      resolvedReference: initial.reference, pixelSize: initial.pixelSize)
    let initialContent = try #require(contents.content(for: attachment))
    let initialID = initialContent.id
    var known: Set<ImageWireID> = []
    for frame in 0..<100 {
      let encoded = try HostWireFrameEncoder.encodeImagesBounded(
        [attachment], fallbackBackground: .black,
        knownImageIDs: &known, contentRepository: contents)
      #expect(encoded.count == 1)
      #expect(encoded[0].contains(initialContent.wireID))
      #expect(encoded[0].contains("dataBase64") == (frame == 0))
    }
    #if !os(Windows) && !canImport(WASILibc)
      #expect(contents.snapshot.fileReads == 1)
      #expect(contents.snapshot.fileBytesRead == original.count)
    #endif
    #expect(contents.snapshot.contentBytesHashed == original.count)
    let replacement = try makePNGBytes(
      width: 1, height: 1, pixels: [rgbaPixel(red: 0, green: 255, blue: 0)])
    try Data(replacement).write(to: file, options: .atomic)
    let refreshed = try #require(
      repository.resolve(source, resourceRoots: [], cellPixelSize: .init(width: 1, height: 1)))
    #expect(refreshed.pixelSize == .init(width: 1, height: 1))
    let next = try #require(contents.content(for: attachment))
    #expect(next.id != initialID)
    #expect(next.bytes == replacement)
    let encoded = try HostWireFrameEncoder.encodeImagesBounded(
      [attachment], fallbackBackground: .black,
      knownImageIDs: &known, contentRepository: contents)
    #expect(encoded[0].contains(next.wireID))
    #expect(encoded[0].contains("dataBase64"))
    // A previously resolved path can be swapped after layout. Neither
    // arbitrary text nor a matching signature with a broken body may leak.
    for invalid in [Array("private text".utf8), Array(original.prefix(12))] {
      try Data(invalid).write(to: file, options: .atomic)
      let skipped = try HostWireFrameEncoder.encodeImagesBounded(
        [attachment], fallbackBackground: .black,
        knownImageIDs: &known, contentRepository: contents)
      #expect(skipped.isEmpty)
      #expect(known.count == 2)
    }
    try FileManager.default.removeItem(at: file)
    #expect(contents.content(for: attachment) == nil)
    #expect(
      repository.resolve(source, resourceRoots: [], cellPixelSize: .init(width: 1, height: 1))
        == nil)
  }

  @Test("a reusable 256 by 128 image eliminates full-buffer work across 100 wire frames")
  func representativeWireWorkload() throws {
    var pixels: [PNG.RGBA<UInt8>] = []
    for index in 0..<(256 * 128) {
      pixels.append(rgbaPixel(red: UInt8(index % 256), green: UInt8((index / 256) % 256), blue: 73))
    }
    let bytes = try makePNGBytes(width: 256, height: 128, pixels: pixels)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(bytes).write(to: file)
    let contents = ImageContentRepository()
    let attachment = RasterImageAttachment(
      identity: Identity(components: ["workload"]),
      bounds: .init(origin: .zero, size: .init(width: 32, height: 8)), source: .path(file.path))
    var known: Set<ImageWireID> = []
    for _ in 0..<100 {
      #expect(
        try HostWireFrameEncoder.encodeImagesBounded(
          [attachment], fallbackBackground: .black,
          knownImageIDs: &known, contentRepository: contents
        ).count == 1)
    }
    #expect(contents.snapshot.contentBytesHashed == bytes.count)
    #if !os(Windows) && !canImport(WASILibc)
      #expect(contents.snapshot.fileReads == 1)
      #expect(contents.snapshot.fileBytesRead == bytes.count)
      print(
        "IMAGE-OWNERSHIP frames=100 encodedBytes=\(bytes.count) reads=1 bytesRead=\(contents.snapshot.fileBytesRead) bytesHashed=\(contents.snapshot.contentBytesHashed) avoidedBytesPerOperation=\(99 * bytes.count)"
      )
    #endif
  }

  @Test("STUI-856: unsupported and truncated image containers have no wire payload")
  func invalidImageBytes() throws {
    let bytes: [[UInt8]] = [
      Array("text".utf8), [0xFF, 0xD8, 0xFF], Array("GIF89a".utf8),
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    ]
    let images = bytes.map {
      makeRasterImageAttachment(
        pngBytes: $0, pixelSize: .init(width: 1, height: 1),
        bounds: .init(origin: .zero, size: .init(width: 1, height: 1)))
    }
    var known: Set<ImageWireID> = []
    let output = try HostWireFrameEncoder.encodeImagesBounded(
      images, fallbackBackground: .black, knownImageIDs: &known)
    #expect(output.isEmpty)
    #expect(known.isEmpty)
  }

  @Test("STUI-856: oversized files and non-regular descriptors are rejected before reading")
  func fileAdmission() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("large")
    let contents = ImageContentRepository()
    try Data(repeating: 0, count: HostWireBudget.imageBytes + 1).write(to: file)
    #expect(imageContentReadFileBytes(at: file.path) == nil)
    #expect(contents.content(for: .filePath(file.path)) == nil)
    #expect(contents.snapshot.fileBytesRead == 0)
    #expect(contents.snapshot.fileReads == 0)
    #expect(imageContentReadFileBytes(at: root.path) == nil)
    #if canImport(Darwin) || canImport(Musl) || canImport(Glibc)
      let fifo = root.appendingPathComponent("fifo")
      try #require(fifo.path.withCString { unsafe mkfifo($0, 0o600) } == 0)
      // No writer. A blocking open would never finish, even before fstat.
      #expect(imageContentReadFileBytes(at: fifo.path) == nil)
      #expect(imageContentReadFileBytes(at: "/dev/null") == nil)
      let assets = ImageAssetRepository(contentRepository: contents)
      #expect(
        assets.resolve(
          .path("fifo"), resourceRoots: [root.path],
          cellPixelSize: .init(width: 1, height: 1)) == nil)
    #endif
  }

  @Test("STUI-799: stop at the first over-budget image without retaining the gallery")
  func boundedGallery() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let comment = wireTestCommentChunk(textBytes: HostWireBudget.imageBytes - 1024)
    let imageBytes = try wireTestPNG(0, commentChunk: comment).count
    let images = try (0..<12).map { index in
      let file = root.appendingPathComponent("\(index).png")
      try Data(wireTestPNG(index, commentChunk: comment)).write(to: file)
      return RasterImageAttachment(
        identity: Identity(components: ["gallery", String(index)]),
        bounds: .init(origin: .zero, size: .init(width: 1, height: 1)),
        source: .path(file.path), resolvedReference: .filePath(file.path))
    }
    let contents = ImageContentRepository(maxEntries: 0)
    var known: Set<ImageWireID> = ["prior"]
    #expect(throws: HostWireBudget.Exceeded.limit) {
      try HostWireFrameEncoder.encodeImagesBounded(
        images, fallbackBackground: .black, knownImageIDs: &known, contentRepository: contents)
    }
    #expect(contents.snapshot.fileReads == 2)
    #expect(contents.snapshot.fileBytesRead == 2 * imageBytes)
    #expect(contents.snapshot.bytes == 0)
    #expect(known == ["prior"])
  }

  @Test("STUI-799: count base64 padding and commas, charging repeated payloads only once")
  func imageRecordBoundary() throws {
    let image = makeRasterImageAttachment(
      pngBytes: try wireTestPNG(3), pixelSize: .init(width: 1, height: 1),
      bounds: .init(origin: .zero, size: .init(width: 1, height: 1)))
    func encode(limit: Int) throws -> String {
      var known: Set<ImageWireID> = []
      return try HostWireFrameEncoder.encodeImagesBounded(
        [image, image], fallbackBackground: .black, knownImageIDs: &known, byteLimit: limit
      ).joined(separator: ",")
    }
    let encoded = try encode(limit: HostWireBudget.recordBytes)
    #expect(encoded.components(separatedBy: "dataBase64").count == 2)
    #expect(try encode(limit: encoded.utf8.count) == encoded)
    #expect(throws: HostWireBudget.Exceeded.limit) { try encode(limit: encoded.utf8.count - 1) }
  }

  @Test("terminal placements reuse admitted digests and replacement invalidates retained payloads")
  func terminalFileReplacement() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let red = try makePNGBytes(
      width: 1, height: 1, pixels: [rgbaPixel(red: 255, green: 0, blue: 0)])
    let blue = try makePNGBytes(
      width: 1, height: 1, pixels: [rgbaPixel(red: 0, green: 0, blue: 255)])
    try Data(red).write(to: file)
    let contents = ImageContentRepository()
    let repository = ImageAssetRepository(contentRepository: contents)
    let renderer = TerminalImageRenderer(repository: repository)
    let attachment = RasterImageAttachment(
      identity: Identity(components: ["replace"]),
      bounds: .init(origin: .zero, size: .init(width: 1, height: 1)), source: .path(file.path),
      resolvedReference: .filePath(file.path))
    let capabilities = TerminalGraphicsCapabilities(
      supportedProtocols: [.kitty], preferredProtocol: .kitty,
      cellPixelSize: .init(width: 1, height: 1))
    var transmitted: Set<UInt32> = []
    let initial = renderer.graphicsWriteSteps(
      for: [attachment], capabilityProfile: .trueColor,
      graphicsCapabilities: capabilities, fallbackBackground: .black,
      transmittedKittyImages: &transmitted)
    #expect(initial.joined().contains("a=T"))
    let content = try #require(contents.content(for: attachment))
    #expect(kittyImageID(content: content) == kittyImageID(reference: .embeddedImage(red)))
    #expect(
      kittyImageID(content: content, rgbaTransmitSize: .init(width: 2, height: 3))
        == kittyImageID(
          reference: .embeddedImage(red), rgbaTransmitSize: .init(width: 2, height: 3)))
    for _ in 0..<100 {
      let replay = renderer.graphicsWriteSteps(
        for: [attachment], capabilityProfile: .trueColor,
        graphicsCapabilities: capabilities, fallbackBackground: .black,
        transmittedKittyImages: &transmitted)
      #expect(!replay.joined().contains("a=T"))
    }
    #expect(contents.snapshot.contentBytesHashed == red.count)
    try Data(blue).write(to: file, options: .atomic)
    let changed = renderer.graphicsWriteSteps(
      for: [attachment], capabilityProfile: .trueColor,
      graphicsCapabilities: capabilities, fallbackBackground: .black,
      transmittedKittyImages: &transmitted)
    #expect(changed.joined().contains("a=T"))
    #expect(changed != initial)
    #expect(transmitted.count == 2)
  }

  @Test("content too large for admission stays usable without exceeding cache ownership bounds")
  func oversizedContent() throws {
    let repository = ImageContentRepository(maxEntries: 2, maxBytes: 1024)
    let bytes = try wireTestPNG(2, commentChunk: wireTestCommentChunk(textBytes: 2048))
    #expect(try #require(repository.content(for: .embeddedImage(bytes))).bytes == bytes)
    #expect(repository.snapshot.entries == 0)
    #expect(repository.snapshot.bytes == 0)
  }
}

import SwiftTUICore

// Host wire image encoding.
//
// This is the image-attachment half of the host wire JSON encoder: it
// resolves an attachment's bytes (embedded, file path, or inline data),
// checks that the exact bytes decode, derives a stable
// source-owned image ID so unchanged images are transmitted only once, and
// base64-encodes the payload.
//
// Split out of `HostWireFrameEncoder.swift`. `encodeImagesBounded` is widened
// to `package` (still namespaced under `HostWireFrameEncoder`) because the
// frame encoder's orchestrator calls it; the cluster's other helpers stay
// `private`. It relies on two `package` leaves left behind in the core file —
// `jsonString` and `encodeRect`.

/// Container format the host wire transport advertises to the JS
/// side. Mirrors the JSON `format` field on each transmitted image
/// record, and disambiguates the MIME type that the consumer will
/// pass to `Blob`/`<img>` when decoding.
@_spi(Host) public enum HostWireImageFormat: String, CaseIterable, Sendable {
  case png, jpeg, gif
}

package struct ImageWireID: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
  package let rawValue: String
  package init(rawValue: String) { self.rawValue = rawValue }
  package init(stringLiteral value: String) { self.init(rawValue: value) }

  package static func encoded(_ format: HostWireImageFormat, digest: UInt64, count: Int) -> Self {
    let hex = String(digest, radix: 16)
    return Self(
      rawValue: "\(format.rawValue):\(String(repeating: "0", count: 16 - hex.count))\(hex):\(count)"
    )
  }
  package static func blended(_ digest: String) -> Self { Self(rawValue: "blend:png:\(digest)") }
}

private let hostWireImageBlendCompositor = ImageBlendCompositor()

extension HostWireFrameEncoder {
  package static func imageBlendCacheSnapshot() -> ImageBlendCompositorCacheSnapshot {
    hostWireImageBlendCompositor.cacheSnapshot()
  }

  package static func encodeImagesBounded(
    _ attachments: [RasterImageAttachment],
    fallbackBackground: Color,
    knownImageIDs: inout Set<ImageWireID>,
    contentRepository: ImageContentRepository = .shared,
    paintLayers: [RasterPaintLayer] = [],
    byteLimit: Int = HostWireBudget.recordBytes
  ) throws -> [String] {
    guard attachments.count <= HostWireBudget.images else { throw HostWireBudget.Exceeded.limit }
    var surface = RasterSurface(size: .zero, cells: [], imageAttachments: attachments)
    surface.paintLayers = paintLayers
    let prepared = hostWireImageBlendCompositor.orderedAttachments(
      in: surface, fallbackBackground: fallbackBackground)
    // Record each ID as it is placed, but keep the prior history intact until
    // the full set of placements is known. Only the current payload needs to
    // stay alive outside the caches and the bounded encoded output.
    var referencedIDs: Set<ImageWireID> = []
    var result: [String] = []
    var remaining = byteLimit
    for attachment in prepared where !attachment.visibleBounds.isEmpty {
      guard
        let payload = try imagePayload(
          for: attachment,
          fallbackBackground: fallbackBackground,
          contentRepository: contentRepository
        )
      else { continue }
      guard payload.id.rawValue.utf8.count <= 1024 else { throw HostWireBudget.Exceeded.limit }
      _ = try HostWireBudget.jsonStringBytes(payload.id.rawValue)
      let firstPlacement = referencedIDs.insert(payload.id).inserted
      if !result.isEmpty { remaining -= 1 }  // comma
      let encoded = try encodeImage(
        attachment, payload: payload,
        shouldTransmitData: firstPlacement && !knownImageIDs.contains(payload.id),
        byteLimit: remaining)
      remaining -= encoded.utf8.count
      result.append(encoded)
    }
    forgetUnreferencedImageIDs(toAdmit: referencedIDs, knownImageIDs: &knownImageIDs)
    knownImageIDs.formUnion(referencedIDs)
    return result
  }

  /// Keeps transmit-once history within ``HostWireBudget/images`` once this
  /// record's IDs are admitted, by forgetting only IDs the record does not
  /// place. Forgetting is safe (a later use carries its bytes again), but
  /// forgetting a placed ID re-sends, in this same record, a payload the host
  /// already holds. Re-sending every placed image at once can overflow the
  /// record budget, and because a rejected record keeps the prior history, a
  /// static scene would then be rejected on every frame. A record places at
  /// most ``HostWireBudget/images`` attachments, so enough unplaced IDs exist.
  private static func forgetUnreferencedImageIDs(
    toAdmit referencedIDs: Set<ImageWireID>,
    knownImageIDs: inout Set<ImageWireID>
  ) {
    let overflow =
      knownImageIDs.count + referencedIDs.subtracting(knownImageIDs).count - HostWireBudget.images
    guard overflow > 0 else { return }
    for imageID in knownImageIDs.subtracting(referencedIDs).prefix(overflow) {
      knownImageIDs.remove(imageID)
    }
  }

  private static func encodeImage(
    _ attachment: RasterImageAttachment,
    payload: ImagePayload,
    shouldTransmitData: Bool,
    byteLimit: Int
  ) throws -> String {
    let imageID = payload.id
    var fields = [
      "\"id\":\(jsonString(imageID.rawValue))",
      "\"format\":\(jsonString(payload.format.rawValue))",
      "\"bounds\":\(encodeRect(payload.bounds))",
      "\"visibleBounds\":\(encodeRect(payload.visibleBounds))",
      "\"scalingMode\":\(jsonString(attachment.scalingMode.rawValue))",
      "\"opacity\":\(attachment.opacity)",
    ]
    if let pixelSize = payload.pixelSize {
      fields.append("\"pixelSize\":\(encodeSize(pixelSize))")
    }
    var encoded = "{" + fields.joined(separator: ",")
    if shouldTransmitData {
      // Base64 is unescaped ASCII. Charge its exact padded length plus the
      // closing quote and brace before allocating the encoded copy.
      encoded += ",\"dataBase64\":\""
      guard payload.bytes.count <= HostWireBudget.imageBytes,
        (payload.bytes.count + 2) / 3 * 4 + 2 <= byteLimit - encoded.utf8.count
      else { throw HostWireBudget.Exceeded.limit }
      encoded += base64Encoded(payload.bytes)
      encoded += "\""
    }
    guard encoded.utf8.count < byteLimit else { throw HostWireBudget.Exceeded.limit }
    return encoded + "}"
  }

  private struct ImagePayload {
    var bytes: [UInt8]
    var format: HostWireImageFormat
    var id: ImageWireID
    var pixelSize: PixelSize?
    var bounds: CellRect
    var visibleBounds: CellRect
  }

  private static func imagePayload(
    for attachment: RasterImageAttachment,
    fallbackBackground: Color,
    contentRepository: ImageContentRepository
  ) throws -> ImagePayload? {
    if let blended = HostWireFrameModel.blendedImagePayload(
      for: attachment,
      compositor: hostWireImageBlendCompositor,
      fallbackBackground: fallbackBackground
    ) {
      return ImagePayload(
        bytes: blended.bytes,
        format: .png,
        id: blended.wireID,
        pixelSize: blended.pixelSize,
        bounds: attachment.visibleBounds,
        visibleBounds: attachment.visibleBounds
      )
    }

    guard let content = contentRepository.content(for: attachment) else {
      return nil
    }
    guard content.bytes.count <= HostWireBudget.imageBytes else {
      throw HostWireBudget.Exceeded.limit
    }
    guard content.isDecodableForWire else { return nil }
    return ImagePayload(
      bytes: content.bytes,
      format: content.format,
      id: content.encodedID,
      pixelSize: attachment.pixelSize,
      bounds: attachment.bounds,
      visibleBounds: attachment.visibleBounds
    )
  }

  private static func encodeSize(
    _ size: PixelSize
  ) -> String {
    "[\(size.width),\(size.height)]"
  }

  private static func base64Encoded(
    _ bytes: [UInt8]
  ) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    var result: [UInt8] = []
    result.reserveCapacity(((bytes.count + 2) / 3) * 4)

    var index = 0
    while index < bytes.count {
      let first = Int(bytes[index])
      let second = index + 1 < bytes.count ? Int(bytes[index + 1]) : 0
      let third = index + 2 < bytes.count ? Int(bytes[index + 2]) : 0
      let combined = (first << 16) | (second << 8) | third

      result.append(alphabet[(combined >> 18) & 0x3F])
      result.append(alphabet[(combined >> 12) & 0x3F])
      result.append(
        index + 1 < bytes.count ? alphabet[(combined >> 6) & 0x3F] : UInt8(ascii: "=")
      )
      result.append(index + 2 < bytes.count ? alphabet[combined & 0x3F] : UInt8(ascii: "="))
      index += 3
    }

    return String(decoding: result, as: UTF8.self)
  }
}

func imageContentReadFileBytes(
  at path: String
) -> [UInt8]? {
  guard !path.utf8.contains(0) else { return nil }
  let fileDescriptor = hostWireOpenRead(path)
  guard fileDescriptor >= 0 else {
    return nil
  }
  defer {
    _ = hostWireClose(fileDescriptor)
  }

  guard let size = hostWireRegularFileSize(fileDescriptor),
    size <= HostWireBudget.imageBytes
  else { return nil }
  var bytes: [UInt8] = []
  bytes.reserveCapacity(size)
  var buffer = [UInt8](repeating: 0, count: 8 * 1024)
  while true {
    // A file may grow after fstat. Probe at most one byte beyond its
    // reported size and reject a changed snapshot without appending it.
    let remaining = size - bytes.count
    let bufferCount = min(buffer.count, remaining + 1)
    let readCount = buffer.withUnsafeMutableBytes { rawBuffer in
      unsafe hostWireRead(
        fileDescriptor,
        rawBuffer.baseAddress,
        bufferCount
      )
    }
    if readCount < 0 || readCount > remaining {
      return nil
    }
    if readCount == 0 {
      return remaining == 0 ? bytes : nil
    }
    bytes.append(contentsOf: buffer.prefix(readCount))
  }
}

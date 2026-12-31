import SwiftTUICore

#if !canImport(WASILibc)
  struct TerminalCapabilityProbeState {
    var hasProbedAppearance = false
    var hasProbedGraphicsCapabilities = false
    var cachedGraphicsCapabilities: TerminalGraphicsCapabilities?
    var hasProbedSGRPixelsMode = false
    var cachedSGRPixelsModeSupport: Bool?
  }

  extension POSIXTerminalHost {
    var capabilityGrid: CellSize {
      guard let region = bottomRegion else { return surfaceSize }
      return region.measure(controller: controller, output: outputFileDescriptor)?.physical ?? .zero
    }

    /// At the bottom edge CUD collapses two possible origins into one.
    /// A silent or delayed response likewise confers no ownership. Wait for
    /// DA1 in the same exchange before interpreting a position.
    func queryInlineCursor() throws -> CellPoint? {
      let size = capabilityGrid
      guard size.height > 2, size.width > 0 else { return nil }
      return try withInputSuspensionGate {
        let bytes = try performInputCapabilityQueryOnUncontendedDescriptor(.inlineCursor)
        guard let reports = parseSessionReports(from: bytes), reports.receivedDeviceAttributes,
          let point = reports.displacedCursor, point.x < size.width, point.y < size.height - 1
        else { return nil }
        return CellPoint(x: point.x, y: point.y - 1)
      }
    }

    func resolvedGraphicsCapabilities(
      probingProtocols: Bool
    ) -> TerminalGraphicsCapabilities {
      if probingProtocols {
        return probeGraphicsCapabilitiesIfNeeded()
      }
      return baselineGraphicsCapabilities()
    }

    // Visibility note: `baselineGraphicsCapabilities()` is referenced by mouse
    // coordinate-mode resolution in `TerminalMouseCoordinateResolution.swift`,
    // so it is file-internal rather than `private`.
    func baselineGraphicsCapabilities() -> TerminalGraphicsCapabilities {
      var capabilities = capabilityProbe.cachedGraphicsCapabilities ?? .none
      // Always attempt a fresh ioctl read. The syscall is cheap and its result
      // is authoritative when the kernel reports pixel dimensions. Fall back to
      // the cached value only when the fresh read returns nil; this preserves
      // previously probed escape-sequence values across frames.
      // recovery-ok: a pipe or a file has no cell size, and needs none.
      if let fresh = try? controller.cellPixelSize(of: outputFileDescriptor) {
        capabilities.cellPixelSize = fresh
      }
      capabilityProbe.cachedGraphicsCapabilities = capabilities
      return capabilities
    }

    private func probeGraphicsCapabilitiesIfNeeded() -> TerminalGraphicsCapabilities {
      let baseline = baselineGraphicsCapabilities()
      guard !capabilityProbe.hasProbedGraphicsCapabilities, !readerMode else { return baseline }
      guard environment["TERM"]?.lowercased() != "dumb",
        controller.isATTY(inputFileDescriptor), controller.isATTY(outputFileDescriptor)
      else {
        // Cache a definitive opt-out so future image frames need not drain
        // the output writer again before checking for the first probe.
        capabilityProbe.hasProbedGraphicsCapabilities = true
        return baseline
      }

      return withInputSuspensionGate {
        // A paste or control string may have started in the regular reader.
        // Defer the probe until a later frame can start at an envelope boundary.
        guard inputSuspensionGate?.hasIncompleteEnvelope != true else { return baseline }
        capabilityProbe.hasProbedGraphicsCapabilities = true
        return probeGraphicsCapabilities(from: baseline)
      }
    }

    private func probeGraphicsCapabilities(
      from baseline: TerminalGraphicsCapabilities
    ) -> TerminalGraphicsCapabilities {
      var capabilities = baseline
      // Single combined probe: the kitty query escape sequence already
      // piggybacks `\e[c`, so non-kitty terminals will still respond with
      // their device attributes. We harvest kitty support and the DA
      // attributes from the same buffer instead of paying for a second
      // round trip.
      let kittyQueryID = stableIdentifier(from: Array("stui-kitty-query".utf8))
      let combinedProbeBuffer = graphicsReply(to: .kittySupport(id: kittyQueryID))

      if parseKittySupportResponse(in: combinedProbeBuffer, id: kittyQueryID) == true,
        !capabilities.supportedProtocols.contains(.kitty)
      {
        capabilities.supportedProtocols.append(.kitty)
      }

      if let attributes = parsePrimaryDeviceAttributes(from: combinedProbeBuffer),
        attributes.contains(4)
      {
        if !capabilities.supportedProtocols.contains(.sixel) {
          capabilities.supportedProtocols.append(.sixel)
        }

        if let registers = parseXTSMGraphicsResponse(
          from: graphicsReply(to: .sixelColorRegisters), item: 1),
          registers.status == 0,
          let firstValue = registers.values.first
        {
          capabilities.sixelColorRegisters = firstValue
        }

        if let geometry = parseXTSMGraphicsResponse(
          from: graphicsReply(to: .sixelGeometry), item: 2),
          geometry.status == 0,
          geometry.values.count >= 2
        {
          capabilities.sixelGeometry = .init(
            width: geometry.values[0],
            height: geometry.values[1]
          )
        }
      }

      if capabilities.cellPixelSize == nil {
        if let cellPixelSize = parseWindowSizeResponse(
          from: graphicsReply(to: .cellPixels), expectedCode: 6)
        {
          capabilities.cellPixelSize = cellPixelSize
        } else if let textAreaPixels = parseWindowSizeResponse(
          from: graphicsReply(to: .textAreaPixels), expectedCode: 4)
        {
          capabilities.cellPixelSize = cellSizeFromTextArea(textAreaPixels, grid: capabilityGrid)
        }
      }

      if capabilities.supportsKitty {
        capabilities.preferredProtocol = .kitty
      } else if capabilities.supportsSixel {
        capabilities.preferredProtocol = .sixel
      }

      capabilityProbe.cachedGraphicsCapabilities = capabilities
      return capabilities
    }

    /// A parser hint only changes decoding. A forced probe targets the
    /// current pane directly and never sends a multiplexer passthrough.
    var mayNegotiateKeyboard: Bool {
      !readerMode && keyboardProtocolHint == nil && keyboardReporting != .classic
        && FeatureFlags.booleanValue(environment[.kittyKeyboard]) != false
        && (keyboardReporting == .kitty || !isInsideTerminalMultiplexer)
        && environment["TERM"]?.lowercased() != "dumb"
        && controller.isATTY(inputFileDescriptor) && controller.isATTY(outputFileDescriptor)
    }

    /// Runs `body` with the live input reader suspended, when a gate is
    /// wired. The capability replies arrive on the shared input descriptor,
    /// so an unsuspended reader races the probe for them — whoever loses the
    /// race either eats the reply (mis-detection) or burns the full timeout
    /// ladder (the historical 0.5–1 s first-image stall, F42).
    ///
    /// Visibility note: shared with `inputCapabilityReply(to:)` in
    /// `TerminalMouseCoordinateResolution.swift`, so file-internal rather
    /// than private.
    func withInputSuspensionGate<T>(_ body: () throws -> T) rethrows -> T {
      if let inputSuspensionGate {
        return try inputSuspensionGate.withInputSuspended(body)
      }
      return try body()
    }

    /// Notes a query that the terminal did not answer in the log of a debug
    /// run. Silence means "not supported" here, so it is not an issue.
    func noteUnansweredQuery<Query>(_ query: Query, reply: [UInt8]) {
      guard reply.isEmpty else { return }
      RunLog.current.noteForDebugRun("terminal: no reply to the capability query \(query)")
    }

    /// What the terminal replied, or nothing when the query failed. The
    /// capability then counts as not supported.
    private func graphicsReply(to query: TerminalGraphicsQuery) -> [UInt8] {
      guard inputSuspensionGate?.hasIncompleteEnvelope != true else { return [] }
      do {
        return try performGraphicsQueryOnUncontendedDescriptor(query)
      } catch {
        // recovery-reported: terminal.queryFailed
        reportFailedTerminalQuery(error)
        return []
      }
    }

    private func performGraphicsQueryOnUncontendedDescriptor(
      _ query: TerminalGraphicsQuery
    ) throws -> [UInt8] {
      try controller.write(query.request, to: outputFileDescriptor)
      var buffer: [UInt8] = []
      // Keep the original 250 + 7 × 40 ms budget for the combined probe,
      // and 6 × 40 ms for follow-ups. A reply may arrive one byte at a time.
      let kittyID: UInt32? = if case .kittySupport(let id) = query { id } else { nil }
      let deadline = ContinuousClock.now + .milliseconds(kittyID == nil ? 240 : 530)
      var scanner = TerminalInputParser()
      scanner.graphicsProbe = TerminalGraphicsProbe(kittyID: kittyID)
      var emptyReads = 0
      while buffer.count < 4_096 {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { break }
        let remainingMilliseconds = Int(remaining.components.attoseconds / 1_000_000_000_000_000)
        let timeout = buffer.isEmpty && emptyReads == 0 && kittyID != nil ? 250 : 40
        let bytes = try controller.read(
          from: inputFileDescriptor,
          maxBytes: min(512, 4_096 - buffer.count),
          timeoutMilliseconds: min(timeout, max(1, remainingMilliseconds))
        )
        if bytes.isEmpty {
          guard kittyID != nil else { break }
          emptyReads += 1
          let sawReply =
            scanner.graphicsProbe?.kittySupport != nil
            || scanner.graphicsProbe?.deviceAttributes != nil
          if emptyReads >= (sawReply ? 2 : 8) { break }
          continue
        }
        emptyReads = 0
        inputSuspensionGate?.replayProbeInput(bytes)
        buffer.append(contentsOf: bytes)
        _ = scanner.feed(bytes)

        guard let replies = scanner.graphicsProbe else { continue }
        switch query {
        case .kittySupport:
          // Either reply can arrive first. Finishing on Kitty alone loses
          // Sixel support, while finishing on DA1 alone loses Kitty.
          if replies.kittySupport != nil, replies.deviceAttributes != nil { return buffer }
        case .primaryDeviceAttributes:
          if replies.deviceAttributes != nil { return buffer }
        case .sixelColorRegisters:
          if replies.graphics[1] != nil { return buffer }
        case .sixelGeometry:
          if replies.graphics[2] != nil { return buffer }
        case .textAreaPixels:
          if replies.pixels[4] != nil { return buffer }
        case .cellPixels:
          if replies.pixels[6] != nil { return buffer }
        }
      }

      noteUnansweredQuery(query, reply: buffer)
      return buffer
    }
  }
#endif

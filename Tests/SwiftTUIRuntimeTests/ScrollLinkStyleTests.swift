import Foundation
@_spi(Testing) import SwiftTUITestSupport
import Testing

@_spi(Testing) @testable import SwiftTUICore
@testable import SwiftTUIRuntime
@_spi(StyleFixtures) @testable import SwiftTUIViews

@MainActor
struct ScrollLinkStyleTests {
  @Test("T258: nested rich Text preserves explicit decoration clears", arguments: [false, true])
  func nestedTextDecorationClears(ambient: Bool) throws {
    let restored = Text("on").underline().strikethrough()
    let cleared = Text("clear \(restored) clear").underline(false).strikethrough(false)
    let nested = Text("nested \(cleared) end")
    let content = Text("before \(nested) after")
    let view =
      ambient
      ? AnyView(VStack { content }.underline().strikethrough())
      : AnyView(content.underline().strikethrough())
    let frame = DefaultRenderer().render(
      view, context: .init(identity: testIdentity("T258")),
      proposal: .init(width: 80, height: 1)
    )
    for runs in [allRichRuns(in: frame.resolvedTree), drawnRichRuns(in: frame.drawTree)] {
      let plain = runs.filter { $0.text.contains("clear") }
      #expect(plain.count == 2)
      #expect(
        plain.allSatisfy { $0.style.underlineStyle == nil && $0.style.strikethroughStyle == nil })
      let before = try #require(runs.first { $0.text.contains("before") })
      #expect(before.style.underlineStyle != nil && before.style.strikethroughStyle != nil)
      let on = try #require(runs.first { $0.text == "on" })
      #expect(on.style.underlineStyle != nil && on.style.strikethroughStyle != nil)
    }
    let line = try #require(frame.rasterSurface.lines.first)
    let clearRange = try #require(line.range(of: "clear"))
    let column = line.distance(from: line.startIndex, to: clearRange.lowerBound)
    #expect(frame.rasterSurface.cells[0][column].style?.underlineStyle == nil)
    #expect(frame.rasterSurface.cells[0][column].style?.strikethroughStyle == nil)
  }

  @Test("the resolved link style merges before its label without splitting the rich payload")
  func richMergeOrder() throws {
    let link = Link(
      Text("Docs").foregroundStyle(.yellow).underline(false),
      destination: "https://example.com")
    let frame = DefaultRenderer().render(
      Text("Before \(link) after")
        .foregroundStyle(.red).bold().opacity(0.5)
        .linkStyle(
          ConsumerLinkStyle(
            underline: .visible(.init(pattern: .solid)),
            foreground: .color(.green), opacity: 0.5)),
      context: .init(identity: testIdentity("RichStyle")), proposal: .init(width: 30, height: 3))
    let links = allLinkRuns(in: frame.resolvedTree)
    let run = try #require(links.first)
    #expect(links.count == 1)
    #expect(run.text == "Docs")
    #expect(run.style.foregroundStyle == .color(.yellow))
    #expect(run.style.emphasis.contains([.bold, .italic]))
    #expect(run.style.underlineStyle == nil)
    #expect(run.destination?.rawValue == "https://example.com")
    #expect(run.linkIdentifier == "InlineLink[0]")
    #expect(frame.semanticSnapshot.focusRegions.count == 1)
  }

  @Test(
    "link underline distinguishes inherited, hidden, and explicitly visible",
    arguments: [LinkUnderlineStyle.inherited, .hidden, .visible(.init(pattern: .dotted))])
  func underlinePolicy(_ underline: LinkUnderlineStyle) throws {
    let frame = DefaultRenderer().render(
      Text("\(Link("Docs", destination: "https://example.com"))").underline()
        .linkStyle(ConsumerLinkStyle(underline: underline)),
      context: .init(identity: testIdentity("Underline")))
    let run = try #require(allLinkRuns(in: frame.resolvedTree).first)
    switch underline {
    case .inherited: #expect(run.style.underlineStyle == .init(pattern: .solid))
    case .hidden: #expect(run.style.underlineStyle == nil)
    case .visible(let expected): #expect(run.style.underlineStyle == expected)
    }
  }

  @Test(
    "invalid indicator glyphs fall back independently and retain valid appearance",
    arguments: ["界", "", "ab", "\n"])
  func invalidGlyphs(glyph: String) {
    let frame = DefaultRenderer().render(
      ScrollView([.horizontal, .vertical]) {
        Text("01234567890123456789\nsecond row\nthird row\nfourth row\nfifth row")
      }.scrollViewStyle(ConsumerScrollViewStyle(verticalGlyph: glyph, horizontalGlyph: "=")),
      context: .init(identity: testIdentity("InvalidGlyphs")), proposal: .init(width: 10, height: 4)
    )
    let issues = frame.diagnostics.runtime.issues.filter {
      $0.typedCode == .Style.invalidResolution
    }
    #expect(issues.count == 1)
    // The report rides the shared misuse channel and names the offender.
    #expect(issues.first?.reason?.rawValue == "ScrollViewStyle")
    #expect(issues.first?.message.contains("ConsumerScrollViewStyle") == true)
    #expect(issues.first?.message.contains("automatic values") == true)
    let text = frame.rasterSurface.lines.joined()
    #expect(text.contains("▐"))
    #expect(text.contains("="))
    #expect(!text.contains("界"))
  }

  @Test("both scroll treatments inherit chrome overrides and reject invalid thumb widths")
  func indicatorChrome() {
    for style in [AnyScrollViewStyle.automatic, .minimal] {
      var glyphs = ChromeGlyphs.standard(for: .standard)
      glyphs.verticalScrollThumb = "V"
      glyphs.horizontalScrollThumb = "H"
      func render() -> RenderResult {
        DefaultRenderer().render(
          ScrollView([.horizontal, .vertical]) {
            Text("01234567890123456789\nsecond row\nthird row\nfourth row\nfifth row")
          }.scrollViewStyle(style).environment(\.chromeGlyphs, glyphs),
          context: .init(identity: testIdentity("IndicatorChrome"), applyEnvironmentValues: true),
          proposal: .init(width: 10, height: 4))
      }
      let surface = render().rasterSurface.lines.joined()
      #expect(surface.contains("V") && surface.contains("H"))
      glyphs.verticalScrollThumb = "界"
      let invalid = render()
      let fallback = invalid.rasterSurface.lines.joined()
      #expect(fallback.contains("▐") && fallback.contains("H"))
      #expect(
        invalid.diagnostics.runtime.issues.contains { $0.typedCode == .Style.invalidResolution })
    }
  }

  @Test("custom scroll styling retains the host's press-capture policy", arguments: [false, true])
  func hostCapability(supportsPanning: Bool) throws {
    let identity = testIdentity("StyledHostCapability")
    var environment = EnvironmentValues()
    environment.pointerInputCapabilities = .init(supportsScrollPanning: supportsPanning)
    let snapshot = DefaultRenderer().render(
      ScrollView { Text(String(repeating: "content\n", count: 20)) }
        .id(identity).scrollViewStyle(ConsumerScrollViewStyle()),
      context: .init(identity: testIdentity("Root"), environmentValues: environment),
      proposal: .init(width: 12, height: 8))
    let region = try #require(
      snapshot.semanticSnapshot.interactionRegions.first { $0.identity == identity })
    #expect(region.captureOnPress == supportsPanning)
  }

  @Test("invalid scroll geometry and opacity preserve independent valid fields")
  func invalidFields() {
    let configuration = ScrollViewStyleConfiguration(
      axes: .vertical, visibleIndicatorAxes: .vertical, focusedIndicatorAxes: [],
      allowsDirectManipulation: false, isEnabled: true, styleEnvironment: .init())
    let resolvedStyle = validatedResolvedScrollViewStyle(
      .init(
        snapshotLabel: "invalid", contentInsets: .init(all: Int.max),
        verticalIndicatorGlyph: "|", horizontalIndicatorGlyph: "=",
        indicatorStyle: .color(.red), opacity: .nan, reservesIndicatorSpace: false),
      configuration: configuration, styleLabel: "invalid", identity: testIdentity("InvalidFields"))
    let issues = RuntimeIssueMailbox.drain()
    #expect(issues.filter { $0.typedCode == .Style.invalidResolution }.count == 1)
    #expect(issues.first?.message.contains("resolved style: invalid") == true)
    #expect(resolvedStyle.contentInsets == .zero)
    #expect(resolvedStyle.opacity == 1)
    #expect(resolvedStyle.verticalIndicatorGlyph == "|")
    #expect(resolvedStyle.horizontalIndicatorGlyph == "=")
    #expect(resolvedStyle.indicatorStyle == .color(.red))
    #expect(!resolvedStyle.reservesIndicatorSpace)
  }

  @Test("overlay indicators use the entire content viewport when calculating scroll range")
  func overlayMetrics() throws {
    let viewport = CellRect(origin: .zero, size: .init(width: 10, height: 8))
    let content = CellRect(origin: .zero, size: .init(width: 24, height: 24))
    let vertical = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: viewport, contentBounds: content, axes: [.horizontal, .vertical],
        axis: .vertical, reservesSpace: false))
    let horizontal = try #require(
      resolvedScrollIndicatorMetrics(
        viewportRect: viewport, contentBounds: content, axes: [.horizontal, .vertical],
        axis: .horizontal, reservesSpace: false))
    #expect(vertical.viewportLength == 8)
    #expect(vertical.maxOffset == 16)
    #expect(horizontal.viewportLength == 10)
    #expect(horizontal.maxOffset == 14)
  }

  @Test(
    "styled scroll routes agree with insets, wheel clamping, and indicator dragging",
    arguments: [false, true])
  func styledGeometry(reservesSpace: Bool) throws {
    let box = StyledScrollPosition()
    let registry = PointerHandlerRegistry()
    let identity = testIdentity("StyledScroll")
    var context = ResolveContext(identity: testIdentity("ScrollRoot"))
    context.draftPointerHandlerRegistry = registry
    let snapshot = DefaultRenderer().render(
      ScrollView(
        [.horizontal, .vertical],
        position: .init(
          get: { box.offset }, set: { box.offset = $0 })
      ) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(0..<24) { _ in Text(String(repeating: "X", count: 30)) }
        }
      }
      .id(identity)
      .scrollViewStyle(ConsumerScrollViewStyle(reservesSpace: reservesSpace))
      .frame(width: 12, height: 8),
      context: context, proposal: .init(width: 12, height: 8))
    let route = try #require(
      snapshot.semanticSnapshot.scrollRoutes.first { $0.identity == identity })
    let viewportWidth = reservesSpace ? 9 : 10
    let viewportHeight = reservesSpace ? 5 : 6
    #expect(route.viewportRect.origin == .init(x: 1, y: 1))
    #expect(route.viewportRect.size == .init(width: viewportWidth, height: viewportHeight))
    #expect(route.contentBounds.size == .init(width: 30, height: 24))
    let scrollContext = LocalPointerScrollContext(
      viewportRect: route.viewportRect, contentBounds: route.contentBounds)
    let body = try #require(
      snapshot.semanticSnapshot.interactionRegions.first { $0.identity == identity })
    #expect(body.rect == route.viewportRect)
    #expect(
      registry.dispatch(
        route: body.route,
        event: .init(
          kind: .scrolled(deltaX: 1000, deltaY: 1000),
          location: .cellFallback(.init(x: 2, y: 2)), targetRect: body.rect,
          scrollContext: scrollContext)
      ).wantsPointerStream)
    #expect(box.offset == .init(x: 30 - viewportWidth, y: 24 - viewportHeight))
    let fallbacks = SoundnessProbeConfiguration.stateSeedFallbackViolationCount
    for axis in [ScrollIndicatorAxis.vertical, .horizontal] {
      let indicatorID =
        axis == .vertical
        ? verticalScrollIndicatorIdentity(for: identity)
        : horizontalScrollIndicatorIdentity(for: identity)
      let region = try #require(
        snapshot.semanticSnapshot.interactionRegions.first { $0.identity == indicatorID })
      #expect(region.rect.origin == (axis == .vertical ? .init(x: 10, y: 1) : .init(x: 1, y: 6)))
      // The wheel placed both thumbs at the far end. Grab each one
      // there, drag to the start and release before changing axes.
      let end = CellPoint(x: region.rect.maxX - 1, y: region.rect.maxY - 1)
      var event = LocalPointerEvent(
        kind: .down(.primary), location: .cellFallback(end), targetRect: region.rect,
        scrollContext: scrollContext)
      let before = box.offset
      #expect(registry.dispatch(route: region.route, event: event).wantsPointerStream)
      #expect(box.offset == before)
      event.kind = .dragged(.primary)
      event.location = .cellFallback(region.rect.origin)
      #expect(registry.dispatch(route: region.route, event: event).wantsPointerStream)
      let expected = axis == .vertical ? ScrollCellOffset(x: before.x, y: 0) : .zero
      #expect(box.offset == expected)
      event.kind = .up(.primary)
      #expect(registry.dispatch(route: region.route, event: event).wantsPointerStream)
      #expect(box.offset == expected)
    }
    #expect(box.offset == .zero)
    #expect(SoundnessProbeConfiguration.stateSeedFallbackViolationCount == fallbacks)
    let text = snapshot.rasterSurface.lines.joined(separator: "\n")
    #expect(text.contains("|"))
    #expect(text.contains("-"))
    #expect(snapshot.rasterSurface.lines.first?.allSatisfy { $0 == " " } == true)
  }

  @Test("a scroll style cannot reveal indicators hidden by policy", arguments: [false, true])
  func hiddenIndicators(reservesSpace: Bool) throws {
    let identity = testIdentity("HiddenStyledScroll")
    let snapshot = DefaultRenderer().render(
      ScrollView([.horizontal, .vertical]) {
        Text(String(repeating: "long content line\n", count: 12))
      }.id(identity)
        .scrollViewStyle(ConsumerScrollViewStyle(reservesSpace: reservesSpace))
        .scrollIndicators(.hidden),
      context: .init(identity: testIdentity("Root")), proposal: .init(width: 12, height: 8))
    let route = try #require(
      snapshot.semanticSnapshot.scrollRoutes.first { $0.identity == identity })
    #expect(route.viewportRect.size == .init(width: 10, height: 6))
    #expect(
      !snapshot.semanticSnapshot.interactionRegions.contains {
        $0.identity == verticalScrollIndicatorIdentity(for: identity)
          || $0.identity == horizontalScrollIndicatorIdentity(for: identity)
      })
    #expect(!snapshot.rasterSurface.lines.joined().contains("|"))
  }

  @Test("automatic reserved tracks cannot be erased by overflowing content")
  func automaticTrackClipping() {
    let snapshot = DefaultRenderer().render(
      ScrollView([.horizontal, .vertical]) {
        VStack(spacing: 0) { ForEach(0..<24) { _ in Text(String(repeating: "X", count: 30)) } }
      }, context: .init(identity: testIdentity("AutomaticTrack")),
      proposal: .init(width: 12, height: 8))
    #expect(snapshot.rasterSurface.cells[0].last?.character == "█")
    #expect(snapshot.rasterSurface.cells.last?.first?.character == "█")
    #expect(snapshot.rasterSurface.lines.last?.contains("X") == false)
    #expect(snapshot.rasterSurface.cells.allSatisfy { $0.last?.character != "X" })
  }

  @Test("rich link styling preserves literals, wrapping, and distinct action regions")
  func multipleRichLinks() throws {
    let first = Link("First docs", destination: "https://example.com/first")
    let second = Link("Second docs", destination: "https://example.com/second")
    let content = Text("Read \(first) and \(second) now").foregroundStyle(.red).opacity(0.5)
    let context = ResolveContext(identity: testIdentity("RichLinks"))
    let proposal = ProposedViewSize(width: 12, height: 8)
    let baseline = DefaultRenderer().render(content, context: context, proposal: proposal)
    let styled = DefaultRenderer().render(
      content.linkStyle(
        ConsumerLinkStyle(underline: .hidden, foreground: .color(.green), opacity: 0.5)),
      context: context, proposal: proposal)
    #expect(styled.rasterSurface.lines == baseline.rasterSurface.lines)
    #expect(styled.rasterSurface.lines.count > 1)
    let runs = allRichRuns(in: styled.resolvedTree)
    let links = runs.filter { $0.destination != nil }
    #expect(links.count == 2)
    #expect(Set(links.compactMap(\.linkIdentifier)).count == 2)
    #expect(
      links.allSatisfy { $0.style.foregroundStyle == .color(.green) && $0.style.opacity == 0.5 })
    #expect(
      runs.filter { $0.destination == nil }.allSatisfy {
        $0.style.foregroundStyle == .color(.red) && $0.style.opacity == 1
      })
    // View.opacity compounds at draw time. Rasterization then bakes that
    // opacity into the color and resets the stored cell opacity to one.
    let drawn = drawnRichRuns(in: styled.drawTree)
    #expect(drawn.count == runs.count)
    #expect(drawn.filter { $0.destination != nil }.allSatisfy { $0.style.opacity == 0.25 })
    #expect(drawn.filter { $0.destination == nil }.allSatisfy { $0.style.opacity == 0.5 })
    #expect(styled.semanticSnapshot.focusRegions.count == 2)
    #expect(Set(styled.semanticSnapshot.interactionRegions.map(\.identity)).count == 2)
  }

  @Test("custom scroll insets preserve wheel chaining at a nested boundary")
  func nestedWheelChaining() throws {
    let outer = StyledScrollPosition()
    let inner = StyledScrollPosition()
    inner.offset.y = 5
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("StyledNestedWheel"), size: .init(width: 40, height: 12)
    ) {
      ScrollView(.vertical, position: .init(get: { outer.offset }, set: { outer.offset = $0 })) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Outer header")
          ScrollView(.vertical, position: .init(get: { inner.offset }, set: { inner.offset = $0 }))
          {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(0..<8) { Text("Inner \($0)") }
            }
          }.scrollIndicators(.hidden).frame(width: 24, height: 5)
          ForEach(0..<10) { Text("Outer tail \($0)") }
        }
      }.scrollIndicators(.hidden).frame(width: 28, height: 8)
        .scrollViewStyle(ConsumerScrollViewStyle())
    }
    defer { harness.shutdown() }
    let point = try #require(harness.point(forText: "Inner 6"))
    _ = try harness.scrollPointer(at: point, deltaY: 1)
    #expect(inner.offset.y == 5)
    #expect(outer.offset.y == 1)
  }

  @Test(
    "custom link styles preserve pointer, keyboard, and disabled action routing",
    arguments: [false, true])
  func linkActions(inline: Bool) throws {
    let probe = StyledLinkProbe()
    let harness = try StressRuntimeHarness(
      rootIdentity: testIdentity("StyledLinkJourney"), size: .init(width: 40, height: 8)
    ) {
      VStack {
        if inline {
          Text("See \(Link("Docs", destination: "https://example.com")) now")
        } else {
          Link("Docs", destination: "https://example.com")
        }
        Link("Disabled", destination: "https://example.org").disabled(true)
      }
      .linkStyle(ConsumerLinkStyle(underline: .hidden, foreground: .color(.yellow)))
      .environment(
        \.openLinkAction,
        OpenLinkAction { destination in
          probe.destinations.append(destination)
          return true
        })
    }
    defer { harness.shutdown() }
    _ = try harness.clickText("Docs")
    #expect(probe.destinations == ["https://example.com"])
    let identity = try harness.focusIdentity(forText: "Docs")
    _ = try harness.focus(identity)
    _ = try harness.pressKey(KeyPress(.return))
    #expect(probe.destinations == ["https://example.com", "https://example.com"])
    _ = try harness.clickText("Disabled")
    #expect(probe.destinations.count == 2)
  }

  @Test("standalone links inherit ambient decorations unless the style or the label clears them")
  func standaloneLinkDecorations() throws {
    let frame = DefaultRenderer().render(
      VStack(alignment: .leading, spacing: 0) {
        // An inheriting underline shows the ambient one; no style sets a
        // strikethrough, so that decoration is ambient in every arm.
        Link("Inherit", destination: "https://example.com")
          .linkStyle(ConsumerLinkStyle(underline: .inherited))
        Link("Plain", destination: "https://example.com").linkStyle(.plain)
        Link(Text("Cleared").underline(false), destination: "https://example.com")
          .linkStyle(ConsumerLinkStyle(underline: .inherited))
      }
      .underline().strikethrough(),
      context: .init(identity: testIdentity("Ambient")), proposal: .init(width: 20, height: 4))
    let runs = allLinkRuns(in: frame.resolvedTree)
    let inherit = try #require(runs.first { $0.text == "Inherit" })
    #expect(inherit.style.underlineStyle == .init(pattern: .solid))
    #expect(inherit.style.strikethroughStyle == .init(pattern: .solid))
    let plain = try #require(runs.first { $0.text == "Plain" })
    #expect(plain.style.underlineStyle == nil)
    #expect(plain.style.strikethroughStyle == .init(pattern: .solid))
    let cleared = try #require(runs.first { $0.text == "Cleared" })
    #expect(cleared.style.underlineStyle == nil)
    #expect(cleared.style.strikethroughStyle == .init(pattern: .solid))
  }

  @Test("disabled links share legible placeholder ink and keep their underline choice")
  func plainLinkStyleKeepsDisabledOpacity() throws {
    let frame = DefaultRenderer().render(
      VStack(alignment: .leading, spacing: 0) {
        Link("Automatic", destination: "https://example.com")
        Link("Plain", destination: "https://example.com").linkStyle(.plain)
        Link("Underlined", destination: "https://example.com").linkStyle(.underlined)
      }
      .disabled(true),
      context: .init(identity: testIdentity("DisabledLinks")),
      proposal: .init(width: 20, height: 3))
    let runs = allLinkRuns(in: frame.resolvedTree)
    let automatic = try #require(runs.first { $0.text == "Automatic" })
    let plain = try #require(runs.first { $0.text == "Plain" })
    let underlined = try #require(runs.first { $0.text == "Underlined" })
    #expect(automatic.style.opacity == 1)
    #expect(plain.style.opacity == automatic.style.opacity)
    #expect(plain.style.underlineStyle == nil)
    #expect(plain.style.foregroundStyle == automatic.style.foregroundStyle)
    #expect(underlined.style.foregroundStyle == automatic.style.foregroundStyle)
    #expect(underlined.style.underlineStyle?.pattern == .dot)
  }

  @Test("an out-of-range link opacity falls back to automatic and reports once")
  func invalidLinkOpacity() throws {
    let context = ResolveContext(identity: testIdentity("Opacity"))
    let invalid = DefaultRenderer().render(
      Text("See \(Link("Docs", destination: "https://example.com"))")
        .linkStyle(ConsumerLinkStyle(opacity: 4)),
      context: context)
    let run = try #require(allLinkRuns(in: invalid.resolvedTree).first)
    #expect(run.style.opacity == 1)
    let issues = invalid.diagnostics.runtime.issues.filter {
      $0.typedCode == .Style.invalidResolution
    }
    #expect(issues.count == 1)
    #expect(issues.first?.reason?.rawValue == "LinkStyle")
    #expect(issues.first?.message.contains("opacity") == true)
    let valid = DefaultRenderer().render(
      Text("See \(Link("Docs", destination: "https://example.com"))")
        .linkStyle(ConsumerLinkStyle(opacity: 0.5)),
      context: context)
    #expect(try #require(allLinkRuns(in: valid.resolvedTree).first).style.opacity == 0.5)
    #expect(
      valid.diagnostics.runtime.issues.filter { $0.typedCode == .Style.invalidResolution }.isEmpty
    )
  }

  @Test("invalid custom opacity keeps inherited opacity and independent custom paint")
  func invalidDisabledLinkOpacity() throws {
    for opacity in [4.0, -1, .infinity, .nan] {
      let artifacts = DefaultRenderer().render(
        VStack {
          Link("Automatic", destination: "https://example.com")
          Text("See \(Link("Custom", destination: "https://example.com"))")
            .linkStyle(ConsumerLinkStyle(foreground: .color(.green), opacity: opacity))
        }
        .disabled(true).opacity(0.5),
        context: .init(identity: testIdentity("InvalidDisabledLink")))
      let runs = allLinkRuns(in: artifacts.resolvedTree)
      let automatic = try #require(runs.first { $0.text == "Automatic" })
      let custom = try #require(runs.first { $0.text == "Custom" })
      #expect(custom.style.opacity == automatic.style.opacity)
      // The disabled ink is already contrast-adjusted. The parent fades
      // the composed subtree once, independently of the link run.
      #expect(custom.style.opacity == 1)
      let painted = try #require(
        artifacts.rasterSurface.cells.joined().first { $0.character == "C" }?.style?.foregroundColor
      )
      let reference = DefaultRenderer().render(
        Text("C").foregroundStyle(.green).opacity(0.5),
        context: .init(identity: testIdentity("FadedReference")))
      #expect(painted == reference.rasterSurface.cells.first?.first?.style?.foregroundColor)
      #expect(custom.style.foregroundStyle == .color(.green))
      let issues = artifacts.diagnostics.runtime.issues.filter {
        $0.typedCode == .Style.invalidResolution
      }
      #expect(issues.count == 1)
      #expect(issues.first?.message.contains("automatic values") == true)
    }
  }

  @Test("collection bodies keep their full hit region; a scroll body excludes its reserved track")
  func collectionHitRegions() throws {
    let listID = testIdentity("List")
    let list = DefaultRenderer().render(
      List { ForEach(0..<12, id: \.self) { Text("Row \($0)") } }.listStyle(.insetGrouped)
        .id(listID),
      context: .init(identity: testIdentity("Root")), proposal: .init(width: 20, height: 6))
    let listRegion = try #require(
      list.semanticSnapshot.interactionRegions.first { $0.identity == listID })
    // The border ring has no route of its own: a wheel or press there is
    // the list's, while its scroll route still clamps to the content.
    #expect(listRegion.rect == CellRect(origin: .zero, size: .init(width: 20, height: 6)))
    let route = try #require(list.semanticSnapshot.scrollRoutes.first { $0.identity == listID })
    #expect(
      route.viewportRect == CellRect(origin: .init(x: 1, y: 1), size: .init(width: 18, height: 4)))
    let scrollID = testIdentity("Scroll")
    let scroll = DefaultRenderer().render(
      ScrollView { Text(String(repeating: "content\n", count: 20)) }.id(scrollID),
      context: .init(identity: testIdentity("Root")), proposal: .init(width: 12, height: 6))
    let scrollRegion = try #require(
      scroll.semanticSnapshot.interactionRegions.first { $0.identity == scrollID })
    #expect(scrollRegion.rect == CellRect(origin: .zero, size: .init(width: 11, height: 6)))
  }

  private func allLinkRuns(in node: ResolvedNode) -> [RichTextRun] {
    allRichRuns(in: node).filter { $0.destination != nil }
  }

  private func allRichRuns(in node: ResolvedNode) -> [RichTextRun] {
    let own: [RichTextRun]
    if case .richText(let payload) = node.drawPayload {
      own = payload.runs
    } else {
      own = []
    }
    return own + node.children.flatMap { allRichRuns(in: $0) }
  }

  private func drawnRichRuns(in node: DrawNode) -> [RichTextRun] {
    node.commands.flatMap { command -> [RichTextRun] in
      if case .richText(_, let payload, _, _, _) = command { return payload.runs }
      return []
    } + node.children.flatMap { drawnRichRuns(in: $0) }
  }
}

@MainActor
private final class StyledScrollPosition {
  var offset = ScrollCellOffset.zero
}

@MainActor
private final class StyledLinkProbe {
  var destinations: [LinkDestination] = []
}

extension ScrollLinkStyleTests {
  private struct AnimatedLink: LinkStyle, Equatable {
    let fades: Bool

    func resolveStyle(for configuration: LinkStyleConfiguration) -> ResolvedLinkStyle {
      let active = configuration.isFocused && configuration.showsFocusEffect
      return .init(
        foregroundStyle: .color(active ? .black : .white),
        backgroundStyle: .color(active ? .white : .black),
        underline: active ? .visible(.init()) : .hidden,
        opacity: fades && !active ? 0.25 : 1)
    }
  }

  private struct ThemedChrome: ScrollViewStyle, TableStyle, Equatable {
    let theme: Theme
    let fades: Bool
    let inherited: Bool

    var snapshotLabel: String { "ThemedChrome" }

    func resolveStyle(for configuration: ScrollViewStyleConfiguration) -> ResolvedScrollViewStyle {
      .init(
        snapshotLabel: snapshotLabel, verticalIndicatorGlyph: theme.tint == .white ? "|" : "!",
        indicatorStyle: .color(theme.tint), focusedIndicatorStyle: .color(theme.tint),
        opacity: fades && theme.tint == .white ? 0.25 : 1)
    }

    func resolveStyle(for configuration: TableStyleConfiguration) -> ResolvedTableStyle {
      .init(
        headerForegroundStyle: inherited ? nil : .color(theme.tint),
        headerBackgroundStyle: inherited ? nil : .color(theme.background))
    }
  }

  private struct StyleScene: View {
    let animated: Bool
    let fades: Bool
    let inherited: Bool
    @FocusState private var focused: Bool
    @State private var changed = false

    var body: some View {
      let style = ThemedChrome(
        theme: Theme(background: changed ? .white : .black, tint: changed ? .black : .white),
        fades: fades, inherited: inherited)
      VStack(spacing: 0) {
        Text("change").focusable().onKeyPress(.character("a")) { _ in
          if animated {
            withAnimation(.linear(duration: .milliseconds(330))) {
              changed = true
              focused = true
            }
          } else {
            changed = true
            focused = true
          }
          return .handled
        }
        Link(
          Text("L\(changed ? "new" : "old") \(Text("Z").foregroundStyle(Color.green))"),
          destination: "https://example.com"
        )
        .linkStyle(AnimatedLink(fades: fades))
        .focused($focused)
        ScrollView { Text(String(repeating: "x\n", count: 12)) }
          .scrollViewStyle(style).frame(height: 3)
        Table(0..<2, id: \.self, columns: [.init("Header", width: 8)]) { Text("\($0)") }
          .tableStyle(style).frame(height: 8)
      }
    }
  }

  @Test(
    "A focus write and a palette change animate the visible control paints together",
    arguments: [false, true], [false, true])
  func requestedControlPaint(animated: Bool, fades: Bool) throws {
    let h = try RunLoopTestHarness(size: .init(width: 24, height: 14)) {
      StyleScene(animated: animated, fades: fades, inherited: false)
    }
    defer { h.shutdown() }
    func paint(_ glyph: Character) throws -> ResolvedTextStyle {
      try #require(h.frame.cells.joined().first { $0.character == glyph }?.style, "\(h.lines)")
    }
    let start = try [paint("L"), paint("|"), paint("H")]
    try h.press(.init(.character("a")))
    let initial = try [paint("L"), paint("!"), paint("H")]
    #expect(initial[0].underlineStyle != nil)
    #expect(h.lines.joined().contains("Lnew Z"))
    try h.advance(by: .milliseconds(66))
    if fades && animated {
      // At the midpoint these two colors coincide, hiding an opacity snap.
      let ink = Color.white.interpolated(to: .black, progress: 0.2)
      let fill = Color.black.interpolated(to: .white, progress: 0.2)
      let opacity = 0.25 + 0.75 * 0.2
      let expected = ink.mixed(with: fill, amount: 1 - opacity)
      let visible = try #require(paint("L").foregroundColor)
      #expect(abs(visible.red - expected.red) < 0.000_001)
    }
    try h.advance(by: .milliseconds(99))
    let middle = try [paint("L"), paint("!"), paint("H")]
    if !fades { #expect(try paint("Z").foregroundColor == .green) }
    try h.advance(by: .milliseconds(198))
    let end = try [paint("L"), paint("!"), paint("H")]
    for index in start.indices {
      let first = try #require(start[index].foregroundColor)
      let midpoint = try #require(middle[index].foregroundColor)
      #expect(end[index].foregroundColor == .black)
      if animated {
        // A round trip through OKLab can change the last few digits.
        let origin = try #require(initial[index].foregroundColor)
        #expect(abs(origin.red - first.red) < 0.000_001)
        #expect(abs(origin.green - first.green) < 0.000_001)
        #expect(abs(origin.blue - first.blue) < 0.000_001)
        if !fades || index == 2 {
          let expected = Color.white.interpolated(to: .black, progress: 0.5)
          #expect(abs(midpoint.red - expected.red) < 0.000_001)
        } else {
          #expect(midpoint != first && midpoint != .black)
        }
      } else {
        #expect(initial[index] == end[index] && middle[index] == end[index])
      }
      if index != 1 {
        #expect(end[index].backgroundColor == .white)
        if animated {
          let fill = try #require(middle[index].backgroundColor)
          #expect(fill != start[index].backgroundColor && fill != .white)
        }
      }
    }
    #expect(h.nextWake == nil)
  }

  @Test("Omitting header paints leaves the inherited paint alone during an animated change")
  func inheritedControlPaint() throws {
    let h = try RunLoopTestHarness(size: .init(width: 24, height: 14)) {
      StyleScene(animated: true, fades: false, inherited: true)
    }
    defer { h.shutdown() }
    func header() throws -> ResolvedTextStyle {
      try #require(h.frame.cells.joined().first { $0.character == "H" }?.style)
    }
    let initial = try header()
    try h.press(.init(.character("a")))
    try h.advance(by: .milliseconds(165))
    #expect(try header() == initial)
    try h.advance(by: .milliseconds(198))
    #expect(try header() == initial)
  }
}

extension ScrollLinkStyleTests {
  private struct FocusedIndicator: View {
    @FocusState private var focused: Bool

    var body: some View {
      VStack(spacing: 0) {
        Text("start").focusable().onKeyPress(.character("a")) { _ in
          withAnimation(.linear(duration: .milliseconds(330))) {
            focused = true
          }
          return .handled
        }
        ScrollView { Text(String(repeating: "x\n", count: 12)) }
          .scrollViewStyle(ConsumerScrollViewStyle(insets: .zero))
          .focused($focused)
      }
    }
  }

  @Test("The same scroll indicator interpolates when its focused paint becomes active")
  func indicatorFocus() throws {
    let h = try RunLoopTestHarness(size: .init(width: 12, height: 6)) { FocusedIndicator() }
    defer { h.shutdown() }
    func ink() throws -> Color {
      try #require(h.frame.cells.joined().first { $0.character == "|" }?.style?.foregroundColor)
    }
    let start = try ink()
    try h.press(.init(.character("a")))
    let initial = try ink()
    try h.advance(by: .milliseconds(165))
    let middle = try ink()
    try h.advance(by: .milliseconds(198))
    let end = try ink()
    #expect(abs(initial.red - start.red) < 0.000_001)
    #expect(start.red > middle.red && middle.red > end.red)
    #expect(start.green < middle.green && middle.green < end.green)
    #expect(h.nextWake == nil)
  }

  private struct OptionalLinkPaint: View {
    @State private var explicit = false

    var body: some View {
      Link("L", destination: "https://example.com")
        .linkStyle(ConsumerLinkStyle(foreground: explicit ? .color(.red) : nil))
        .foregroundStyle(Color.green)
        .onKeyPress(.character("a")) { _ in
          withAnimation(.linear(duration: .milliseconds(330))) {
            explicit.toggle()
          }
          return .handled
        }
    }
  }

  @Test("A Link switches immediately between inherited and explicit ink")
  func optionalLinkPaint() throws {
    let h = try RunLoopTestHarness(size: .init(width: 8, height: 2)) { OptionalLinkPaint() }
    defer { h.shutdown() }
    func ink() throws -> Color {
      try #require(h.frame.cells.joined().first { $0.character == "L" }?.style?.foregroundColor)
    }
    #expect(try ink() == .green)
    try h.press(.init(.character("a")))
    #expect(try ink() == .red)
    #expect(h.nextWake == nil)
    try h.press(.init(.character("a")))
    #expect(try ink() == .green)
    #expect(h.nextWake == nil)
  }
}

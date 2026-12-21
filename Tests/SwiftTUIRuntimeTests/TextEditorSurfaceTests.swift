@_spi(Testing) import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

private struct ColoredEditorFrame: TextEditorStyle, Equatable {
  let surface: Color

  func makeBody(configuration: TextEditorStyleConfiguration) -> some View {
    configuration.editorContent
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(.horizontal, 1)
      .background(surface.opacity(configuration.isEnabled ? 1 : 0.6))
      .border(.separator, placement: .outset)
  }
}

@MainActor
@Suite
struct TextEditorSurfaceTests {
  @Test(
    "Disabled editor text remains readable against native and custom surfaces",
    arguments: [false, true], [false, true])
  func disabledContrast(light: Bool, custom: Bool) throws {
    let lightHost = TerminalAppearance(
      foregroundColor: .black, backgroundColor: .white, tintColor: .blue)
    // Exercise a light app on a dark host and the reverse. A custom frame
    // paints a surface and inherits its app's foreground independently of the host.
    let native: TerminalAppearance = light ? lightHost : .fallback
    let host: TerminalAppearance = custom ? (light ? .fallback : lightHost) : native
    let foreground =
      custom
      ? Color(hexRGB: light ? 0x272634 : 0xF2EEFA) : host.foregroundColor
    let background =
      custom
      ? Color(hexRGB: light ? 0xFAF8FF : 0x211D2A) : host.backgroundColor
    let style: AnyTextEditorStyle =
      custom ? .init(ColoredEditorFrame(surface: background)) : .automatic
    let harness = try RunLoopTestHarness(size: .init(width: 42, height: 5)) {
      HStack(spacing: 0) {
        TextEditor(text: .constant("Readable text")).frame(width: 21, height: 5)
        TextEditor(text: .constant("Readable text")).frame(width: 21, height: 5).disabled(true)
      }
      .textEditorStyle(style)
      .environment(\.foregroundStyle, custom ? AnyShapeStyle(foreground) : nil)
      .background(background)
      .environment(\.terminalAppearance, host)
    }
    defer { harness.shutdown() }
    let glyphs = harness.frame.cells.flatMap { $0 }.filter { $0.character == "R" }
    try #require(glyphs.count == 2)
    let enabled = try #require(glyphs[0].style?.foregroundColor)
    let disabled = try #require(glyphs[1].style?.foregroundColor)
    let surface = try #require(glyphs[1].style?.backgroundColor)
    #expect(enabled == foreground)
    #expect(surface.hexString() == background.hexString())
    #expect(glyphs[0].style?.backgroundColor == background)
    #expect(disabled.contrastRatio(to: surface) >= 4.5)
    #expect(disabled.contrastRatio(to: surface) < enabled.contrastRatio(to: surface))
    // SGR truncates each channel of the composed cell to a byte.
    func sgr(_ color: Color) -> Color {
      Color(
        red: Double(Int(color.red * 255)) / 255,
        green: Double(Int(color.green * 255)) / 255,
        blue: Double(Int(color.blue * 255)) / 255)
    }
    #expect(sgr(disabled).contrastRatio(to: sgr(surface)) >= 4.5)
  }

  @Test("A disabled editor remains legible on the native fill and respects an author fade")
  func disabledNativeSurface() throws {
    let harness = try RunLoopTestHarness(size: .init(width: 42, height: 5)) {
      HStack(spacing: 0) {
        TextEditor(text: .constant("Readable text")).frame(width: 21, height: 5)
        TextEditor(text: .constant("Readable text")).frame(width: 21, height: 5).opacity(0.25)
      }
      .foregroundStyle(Color(hexRGB: 0x272634))
      .disabled(true)
    }
    defer { harness.shutdown() }
    let glyphs = harness.frame.cells.flatMap { $0 }.filter { $0.character == "R" }
    try #require(glyphs.count == 2)
    let native = try #require(glyphs[0].style?.foregroundColor)
    let faded = try #require(glyphs[1].style?.foregroundColor)
    let background = try #require(glyphs[0].style?.backgroundColor)
    #expect(background == TerminalAppearance.fallback.backgroundColor)
    #expect(native.contrastRatio(to: background) >= 4.5)
    #expect(faded.contrastRatio(to: background) < 4.5)
  }

  @Test("Disabling a focused editor prevents subsequent typing and paste")
  func disabledInteraction() throws {
    final class Box {
      var text = "Readable text"
      var disabled = false
    }
    let box = Box()
    let harness = try RunLoopTestHarness(size: .init(width: 21, height: 5)) {
      TextEditor(text: Binding(get: { box.text }, set: { box.text = $0 }))
        .disabled(box.disabled)
    }
    defer { harness.shutdown() }
    try harness.press(.init(.character("!")))
    #expect(box.text == "Readable text!")
    box.disabled = true
    try harness.render()
    try harness.press(.init(.character("?")))
    try harness.paste("paste")
    #expect(box.text == "Readable text!")
  }

  @Test("TextEditor accepts multiline input within a scroll-safe chrome")
  func textEditorHandlesMultilineInputAndScrolling() {
    final class Box {
      var value = "Line 1\nLine 2\nLine 3\nLine 4"
    }

    let box = Box()
    let registry = KeyHandlerRegistry()
    let identity = testIdentity("TextEditor")
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = identity

    let renderer = DefaultRenderer()
    defer { withExtendedLifetime(renderer) {} }
    let focusedArtifacts = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 5),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    let focusedSurface = focusedArtifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(focusedSurface.contains("Line 1"))
    #expect(focusedSurface.contains("Line 2"))
    #expect(focusedSurface.contains("Line 3"))

    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.return)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.character("A"))))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.backspace)))
    #expect(box.value == "Line 1\nLine 2\nLine 3\nLine 4\n")

    let updatedArtifacts = DefaultRenderer().render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 5),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    let updatedSurface = updatedArtifacts.rasterSurface.lines.joined(separator: "\n")
    #expect(updatedSurface.contains("Line 1"))
    #expect(updatedSurface.contains("Line 2"))
    #expect(updatedSurface.contains("Line 3"))
  }

  @Test("TextEditor inserts newlines at the moved caret")
  func textEditorInsertsNewlineAtMovedCaret() {
    final class Box {
      var value = "ac"
    }

    let box = Box()
    let registry = KeyHandlerRegistry()
    let identity = testIdentity("MovedCaretTextEditor")
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = identity

    let renderer = DefaultRenderer()
    defer { withExtendedLifetime(renderer) {} }
    _ = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 5),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.arrowLeft)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.return)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.character("b"))))
    #expect(box.value == "a\nbc")
  }

  @Test("TextEditor moves vertically through multiline text")
  func textEditorMovesVerticallyThroughMultilineText() {
    final class Box {
      var value = "ab\ncd"
    }

    let box = Box()
    let registry = KeyHandlerRegistry()
    let identity = testIdentity("VerticalCaretTextEditor")
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = identity

    let renderer = DefaultRenderer()
    defer { withExtendedLifetime(renderer) {} }
    _ = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 5),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.arrowUp)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.character("X"))))
    #expect(box.value == "abX\ncd")
  }

  @Test("TextEditor handles word shortcuts and select all")
  func textEditorHandlesWordShortcutsAndSelectAll() {
    final class Box {
      var value = "hello world"
    }

    let box = Box()
    let registry = KeyHandlerRegistry()
    let identity = testIdentity("ShortcutTextEditor")
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = identity

    let renderer = DefaultRenderer()
    defer { withExtendedLifetime(renderer) {} }
    _ = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 5),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.arrowLeft, modifiers: .alt)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.character("X"))))
    #expect(box.value == "hello Xworld")

    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.backspace, modifiers: .alt)))
    #expect(box.value == "hello world")

    #expect(
      registry.dispatch(identity: identity, keyPress: KeyPress(.character("a"), modifiers: .alt)))
    #expect(registry.dispatch(identity: identity, keyPress: KeyPress(.character("Z"))))
    #expect(box.value == "Z")
  }

  @Test("TextEditor renders focused range selection")
  func textEditorRendersFocusedRangeSelection() {
    final class Box {
      var value = "hello world"
    }

    let box = Box()
    let registry = KeyHandlerRegistry()
    let identity = testIdentity("SelectedTextEditor")
    let renderer = DefaultRenderer()
    var environmentValues = EnvironmentValues()
    environmentValues.focusedIdentity = identity

    _ = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 4),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    #expect(
      registry.dispatch(
        identity: identity,
        keyPress: KeyPress(.arrowLeft, modifiers: [.shift, .alt])
      )
    )

    let artifacts = renderer.render(
      TextEditor(
        text: Binding(
          get: { box.value },
          set: { box.value = $0 }
        )
      )
      .id(identity)
      .frame(width: 16, height: 4),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: environmentValues,
        draftKeyHandlerRegistry: registry,
        applyEnvironmentValues: true
      )
    )

    #expect(artifacts.rasterSurface.lines.joined(separator: "\n").contains("hello world"))
    #expect(!artifacts.rasterSurface.lines.joined(separator: "\n").contains("_"))
    #expect(reversedCharacters(in: artifacts.rasterSurface) == "world")
  }

  @Test("TextEditor keeps focused and unfocused chrome distinct")
  func textEditorFocusStateAffectsRendering() {
    let identity = testIdentity("FocusedTextEditor")
    var focusedEnvironment = EnvironmentValues()
    focusedEnvironment.focusedIdentity = identity

    let focusedSurface = DefaultRenderer().render(
      TextEditor(text: .constant(""))
        .id(identity)
        .frame(width: 10, height: 4),
      context: .init(
        identity: testIdentity("Root"),
        environmentValues: focusedEnvironment,
        applyEnvironmentValues: true
      )
    ).rasterSurface.lines.joined(separator: "\n")

    let unfocusedSurface = DefaultRenderer().render(
      TextEditor(text: .constant(""))
        .id(identity)
        .frame(width: 10, height: 4),
      context: .init(
        identity: testIdentity("Root")
      )
    ).rasterSurface.lines.joined(separator: "\n")

    #expect(focusedSurface.contains("_"))
    #expect(!unfocusedSurface.contains("_"))
    #expect(focusedSurface != unfocusedSurface)
  }
}

private func reversedCharacters(in surface: RasterSurface) -> String {
  surface.cells.flatMap { row in
    row.compactMap { cell -> Character? in
      guard !cell.isContinuation,
        cell.style?.emphasis.contains(.reverse) == true
      else {
        return nil
      }
      return cell.character
    }
  }.reduce(into: "") { partial, character in
    partial.append(character)
  }
}

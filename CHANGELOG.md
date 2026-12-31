# Changelog

## [Unreleased]

- Run each session on the isolation you choose. `TerminalSession` runs a scene
  on the actor that calls it, over a `TerminalTransport`: `StreamTransport` for
  bytes you carry, or `StandardIOTransport` for the terminal of the process. One
  process can run many sessions at the same time.
- `App.run(on:configuration:)` runs an app on a `SerialExecutor` you supply, such
  as `DedicatedThreadExecutor`. `SessionConfiguration.frameTail` places the
  layout and drawing of its frames with a `FrameTailPolicy`.
- `@Environment(\.dismissSession)` ends a run and keeps the session's state for
  the next one. `@SceneStorage` values survive the same way.

### Migrating alpha clients

- `View`, `Scene`, `App` and `SwiftTUICommand` are nonisolated protocols.
  `App.main()` stays on the main actor, so a plain app needs no change. A view
  that uses `@MainActor` state writes `@MainActor struct V: @MainActor View`, or
  its target sets `.defaultIsolation(MainActor.self)`. See
  [Migrating to caller-chosen session isolation](docs/MIGRATION-SESSION-ISOLATION.md).
- An app that conforms to `SwiftTUICommand` and shows main-actor views writes
  `@MainActor App` and marks its `body` `@MainActor`.
- Remove `@MainActor in` from the `task` closures of nonisolated views. View and
  control closures inherit the isolation of the `body` around them.
- The dismiss, open-link, clipboard-write and `TextEditorActions` methods take
  the caller's isolation as a defaulted parameter. Calls need no change. A
  reference such as `dismiss.callAsFunction` becomes `{ dismiss() }`.
- `FocusedValues`, `Transaction`, `KeyCommand`, `KeyCommandSet` and the style
  protocols are no longer `Sendable`.

## [1.0.0-alpha.11] - 2026-12-30

- A primary window can use `.terminalPlacement(.inline(rows: 3))` near
  the shell cursor. Both bounded placements combine successive resize
  events and reject hits until the new frame appears. When the origin
  is uncertain they use fresh rows at the bottom. Old frames can remain
  visible. See [terminal placement](docs/HOSTS-AND-PLATFORMS.md#terminal-placement).
- Use launcher and companion packages `1.0.0-alpha.10` with this Core version.

## [1.0.0-alpha.10] - 2026-12-30

- The primary `WindowGroup` can use `.terminalPlacement(.bottom(rows: 6))`
  for an interactive prompt on macOS and Linux. A physical resize can leave
  earlier frames visible to protect shell history. See
  [bottom terminal rows](docs/HOSTS-AND-PLATFORMS.md#bottom-terminal-rows).
- Button styles can read `isHovered`. Enabled buttons highlight on pointer
  hover when the terminal supports motion reporting.
- The host negotiates color, mouse coordinates and image capabilities with
  the active terminal. Use launcher and companion packages `1.0.0-alpha.9`
  with this Core version.

## [1.0.0-alpha.9] - 2026-12-29

- See [Drawing with terminal glyphs](docs/GLYPHS.md) for frame presets,
  compact controls, motion and glyph tiers. Table now uses a header rule.
  Use the grid style to keep cell boundaries. Alerts, confirmation dialogs
  and sheets use a double outline and dim the underlying content.
- Handle quadrant, sextant and octant drawing modes in exhaustive switches.
  Image fallbacks respect the resolved glyph tier. Gradients can use a
  different color in each half of a cell. Add the digits face to exhaustive
  switches over `TextFigureFont`. The original faces retain their order.
- This alpha includes WebHost support for overlines, the accepted-child
  lifecycle fix for conditional geometry readers, and host-aware color
  compositing. Update the launcher and companions to `1.0.0-alpha.8`.

### Migrating alpha clients

- Handle `.basic`, `.standard` and `.legacy` in exhaustive switches over
  `RuntimeConfiguration.GlyphMode`. The default `.unicode` follows host detection.
  Set `SWIFTTUI_GLYPHS` to choose a tier. `SWIFTTUI_ASCII=1` still wins.
- Add `.terminalFocusChanged(Bool)` and `.terminalThemeChanged` to exhaustive
  `InputEvent` switches. See [interactive terminal negotiation](docs/HOSTS-AND-PLATFORMS.md#interactive-terminal-negotiation)
  for how these reports affect views.
- Allow three cells for checkbox and radio marks in ASCII and basic layouts.
  Standard radio-group pickers now use the same `◉` and `○` marks as toggles.
  Adjust marks with `EnvironmentValues.chromeGlyphs`. The automatic spinner
  uses the ASCII `.line` preset on restricted hosts. Choose `.ellipsis` for a
  fixed three-cell spinner.
- Replace the fifteen string arguments and properties of `TableBorderGlyphs`
  with [table stroke palettes](docs/GLYPHS.md#table-borders). Use
  `TableBorderGlyphs.plain` for a square grid or `.grid` for a rounded grid.
  The new initializer omits rules between body rows unless you set `rowRule`.
- Replace `.border(set: .double)` with `.border(style: .double)`. Pass
  `placement:` to the view's border. Use `BorderPlacement` in declarations.
  For a custom palette, pass `StrokeStyle(borderSet: palette)`. Each of the
  four edges and four corners of `BorderSet` now takes one `Character`.
  Remove `middleLeading`, `middleTrailing`, `middle`, `middleTop` and
  `middleBottom`. Use the stroke's `dash:` pattern for alternating ink and gaps.
- Replace `BorderEdgeStyle` with stacked borders restricted by `sides:`.
  Replace `BorderBlend` with a conic gradient and convert turns to degrees
  with `.degrees(360 * phase)`. The angle starts at three o'clock.
- Strokes are one cell wide. Remove `lineWidth:`. For a thick band, layer
  two fills with the inner shape inset. A stroke preserves the cell's
  background. Replace `BorderBackgroundStyle` and the stroke's `background:`
  argument by painting a fill first. Bare `strokeBorder()` uses the foreground.
  Custom chrome should also omit `ControlChrome.borderBackgroundStyle`.
  If you match `DrawCommand` or `ShapeOperation`, drop the background
  payload from strokes and the background, blend and phase from borders.
- Use `TextFigureFont` or `TextFigure.Font` in place of `EmbeddedFigletFont`.
  Existing case names and raw strings are unchanged. The vendor
  font library is now internal to rendering.
- Append a literal identity component with `.child(.named("row"))`. For
  serialized components use `.child(IdentityComponent(rawValue: value))`.
- Replace string subscripts on `AnimationState` with `state[MyKey.self]`.
  Each `AnimationStateKey` fixes the value type and its default. For a slot
  that can be cleared, declare an optional default such as
  `static let defaultValue: Int? = nil` and assign `nil` to reset it.
- Remove `.multipleScenesUnsupported` from switches over `WebHostRunnerError`.
  WebHost retains all scenes and reports a missing selection with
  `.sceneNotFound`.

Native raster scenes now apply host accessibility preferences, including
Reduce Motion, through the same path as WebSocket and WASI scenes.

## [1.0.0-alpha.8] - 2026-12-24

On Windows, stopping WebHost with a connected client could hang while the
server waited for a socket reader to exit. WebHost now cancels pending
socket operations on shutdown and limits how long a blocked send can wait.
Apps using the launcher get this fix with `1.0.0-alpha.7`. No source changes
are required.

## [1.0.0-alpha.7] - 2026-12-23

Use [`@AppStorage` and `@SceneStorage`](docs/PUBLIC-API.md#app-and-scene-storage)
to keep preferences across launches or retain values for the life of one
scene. The browser runtime persists WASI app preferences in local storage.

Visible rows can animate into their new order. Disclosure groups animate
height changes, and custom transitions preserve separate timing curves.
Focus changes repaint collections inside a modified `Group`. Navigation
and tab switches preserve the actions and state of the active view.

WebHost honors explicit ports and waits for connections without polling.
The runtime bounds image reads and validates GIF data before transmission.

List and Table styles can set the background and the highlighted row's
text and fill independently of the terminal palette. List styles can also
set the selection bar color. Unset colors keep their native treatment.

Disabled `TextEditor` text uses a muted color checked against the painted
background. Its internal scroll view no longer dims the text a second time.
Explicit `opacity(_:)` modifiers still apply.

## [1.0.0-alpha.6] - 2026-12-21

Use `.presentation` to place a view against its container or source, or
fill the screen. Change layout while the panel is open to keep the same
editor, focus and draft. Choose the backdrop, interaction and transition
independently. Existing sheet, cover, popover and prompt helpers remain
available. See [Presenting a view](docs/PRESENTATION.md) for examples.

## [1.0.0-alpha.5] - 2026-12-21

Declare keyboard shortcuts with `Scene.keyCommands`. Scene-wide focused values
remain available when focus moves, and a focused editor can override them.
Use `ToolbarView` for toolbar items and `.paletteSheet` for palette commands.
These hosts collect contributions without creating a focus scope. Apply
`.dropDestination` to the receiving view. This replaces `ActionScope`, `Panel`,
`.panel`, the zero-argument `.toolbar()` and view-level `.keyCommand`.

Terminal and browser launches share one native scene host. Sheets declared in
a geometry reader appear on the triggering frame and refresh when the bound
item changes without changing identity.

## [1.0.0-alpha.4] - 2026-12-19

On Linux the terminal host, PTY diagnostics, profiling and WebHost now use
FoundationEssentials. SwiftPM embeds the default browser assets in Linux
executables. Custom browser directories still load from disk. Apple and
Windows builds continue to use a resource bundle. No public API or SPI changed.

## [1.0.0-alpha.3] - 2026-12-18

Apps and test bundles now load on macOS 26 with Swift 6.4.3. String
identity checks preserve the fast path for shared editor text and
accessibility paths without importing the macOS 27 runtime symbol.
The macOS gate verifies the linked binaries and benchmarks these paths.
No public API or SPI changed.

## [1.0.0-alpha.2] - 2026-12-18

Debug bundle headers now report the installed core alpha. The release check
recognizes numbered prereleases. No public API or SPI changed.

## [1.0.0-alpha.1] - 2026-12-18

Initial extraction from SwiftTUI. The library products, terminal session implementation,
WebHost resources, host contracts and testing support now build independently of the launcher.

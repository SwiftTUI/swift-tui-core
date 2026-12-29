# Changelog

## [Unreleased]

`BorderSet` now takes only four edges and four corners. Remove the unused
`middleLeading`, `middleTrailing`, `middle`, `middleTop` and `middleBottom`
arguments from custom borders. Stroke intersections and table junctions
render as before.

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

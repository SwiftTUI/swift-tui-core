# Hosts and Platforms (internal notes)

This file describes host ownership, platform support, and packaging.

## Where host code lives

The `Platforms/` directory contains SwiftPM targets for terminal launch,
WASI, localhost WebHost, and shared embedding contracts. The browser client
ships separately in [`SwiftTUI/swift-tui-web`](https://github.com/SwiftTUI/swift-tui-web)
through Bun and npm.
These boundaries keep foreign package managers and Apple-only framework
imports out of this core SwiftPM package. Repository ownership and release
boundaries are recorded in the
[`swift-tui-org` coordination repository's README](https://github.com/SwiftTUI/swift-tui-org#readme).

Where each host sends the framework's reports is in
[Where reports go](DIAGNOSTICS.md).

For the terminal and browser accessibility support matrix,
see [Snapshot consumers and their limits](ACCESSIBILITY.md#snapshot-consumers-and-their-limits).

See [Terminal input](TERMINAL-INPUT.md) for keyboard negotiation, profile
settings, key inspection and clipboard delivery.

## Text rendering divergence register

The browser draws all seven `TextLineStyle.Pattern` values for both
underlines and strikethroughs. The terminal renderer uses the following
SGR codes when the profile emits styles. An emulator can ignore an
unsupported code.

| Decoration | Terminal output | Browser Canvas |
| --- | --- | --- |
| Solid, double, curly, dotted underline | `4`, `4:2`, `4:3`, `4:4` respectively | Requested pattern |
| `dash`, `dashDot`, `dashDotDot` underline | One dashed form (`4:5`) | Three distinct patterns |
| Strikethrough | Plain line in the text color (`9`), ignoring pattern and separate color | Requested pattern and color |
| Faint | Reduced intensity (`2`) | Half the foreground alpha |
| Blink | Slow blink (`5`) | Steady text to avoid flashing |

The terminal renderer keeps the single dashed form because its underline
codes have no separate dash-dot variants. Strikethrough has only an on/off
code. The browser receives the original pattern and color over the host wire.

`Text.overline()` draws a solid rule in the foreground color without consuming
a row. Both browser transports send emphasis bit 32. Terminal output requests
SGR 53 for an identified [WezTerm](https://wezterm.org/escape-sequences.html)
or [Ghostty 1.4 or later](https://ghostty.org/docs/install/release-notes/1-4-0).
An unknown terminal omits the rule. Other text attributes still apply.

## Glyph tiers

A view reads `@Environment(\.glyphTier)` before layout. A style reads
`configuration.styleEnvironment.glyphTier`. Each tier includes the previous
one. The tier describes control symbols. It does not limit the language an
app can display.

| Tier | Symbols added |
| --- | --- |
| `ascii` | Printable 7-bit ASCII |
| `basic` | Box Drawing and Block Elements (U+2500 through U+259F) |
| `standard` | Braille, geometric shapes, arrows and common symbols |
| `legacy` | Symbols for Legacy Computing, including sextants, octants and complementary eighth blocks |

The POSIX terminal profile uses `standard` for a UTF-8 locale and `ascii`
otherwise. Windows consoles, the native raster host and the snapshot renderer
default to `standard`. WebSocket and WASI browser hosts default to `legacy`.
Canvas draws the extra block glyphs directly, without relying on an installed
font. When two screens share a frame, the
host chooses the lower of their two tiers. A change of tier forces a new
root evaluation, so even a control behind an equatable boundary can remeasure.

Set `SWIFTTUI_GLYPHS` to a tier name to override detection. A launch reports
an unrecognized value and keeps its default. `SWIFTTUI_ASCII=1` and the
`--ascii` flag both take precedence over the tier name. In a test, pass
`ViewTestContext(glyphTier: .basic)` to `ViewTestRenderer.render` to exercise
the basic repertoire independently of the test process's terminal.

## Terminal placement

Use one primary window per launch. Choose full screen for a dashboard,
bottom for controls that must touch the last physical row, or inline for a
short interaction where the shell left the cursor.

```swift
WindowGroup { Dashboard() }  // Full screen by default
```

```swift
WindowGroup(id: "history") { HistoryPicker() }
  .terminalPlacement(.bottom(rows: 8))
  .exitOnKey(.escape)
```

```swift
WindowGroup(id: "confirm") { Confirmation() }
  .exitOnKey(.escape)
  .terminalPlacement(.inline(rows: 3))
```

The last placement wins. Use `.fullScreen` to restore the default. Apply
window modifiers before scene wrappers such as `.keyCommands`. Both bounded
choices require a positive count and the primary window. A visual launch
requires an interactive macOS or Linux terminal, a recognized cursor-addressable
`TERM` and positive dimensions. The error identifies the window and the
failed requirement. Restore an interactive TTY or use a noninteractive
output mode. A bounded launch never falls back to the alternate screen.
`TerminalSession` and `App.run(on:configuration:)` support only full screen and
report the same error for a bounded window.
Secondary attachments use full screen. Standalone web, WASI, JSON, tests
and one-shot renderers keep their own sizes.

### Bottom terminal rows

The host scrolls in the reservation at the physical bottom. A browser
companion can reduce an 80×6 grid to 60×4. Those four rows sit flush with
the bottom, starting in column one. Disconnecting restores the local offer.
A browser-only change consumes no additional lines.

### Inline terminal rows

Launch at the end of output with room below the cursor. On an empty 80×24
terminal the example uses rows 1–3. After a partially written line it starts
on the next row, even at the right edge. It scrolls only as needed to fit.
If you return to column one over existing text, advance to a fresh line
before launching. A position report cannot tell the two cases apart.

The host makes a bounded, nonpainting cursor query on visual entry. A
missing or ambiguous answer, including one at the bottom edge, causes a
fresh reservation at the bottom. The same fallback applies on a one- or
two-row terminal and after physical reflow. A smaller companion grid starts
on the first reserved row. The remaining rows have no hit targets.

Complete late reports are discarded. If a transport pauses after a bare
Escape or `ESC [` beyond both the query and keyboard timeouts, that prefix
can mean a real key. The reader preserves the key and any remaining bytes
can arrive as text. Use bottom placement on connections that routinely
split terminal replies across long pauses.

### Resizing and returning to the shell

Both policies use the available height up to the request and the raster
limits of 1,024 cells per axis and 262,144 cells total. Growing restores
the original request. Layout and `@Environment(\.terminalSize)` see the
shared grid. Use exclusive output and ordinary full-screen scrolling
margins. To return a value through a pipe, keep the visual session on a
TTY, for example by saving stdout and redirecting the app's stdout to
interactive stderr. Write the result to the saved stream after exit.

During a resize the host waits for 200 ms without another size change or
terminal resize signal before reserving fresh rows. A continuous drag can
pause terminal repainting for its entire duration. Editing, focus and browser
updates continue. Terminal pointer input resumes with the new physical frame.
A missing measurement suspends drawing and hits. The host skips width samples,
uses cell fallbacks for images and never clears the display or history.

Reflow can put shell text at the old coordinates. The host leaves those
rows untouched. **Older frames can remain visible or in scrollback.** A
short line above the caret is less likely to wrap into an extra fragment
as the window narrows. Finite history can evict older lines. Avoid secrets.

On orderly exit the host clears the owned reservation and returns the
cursor to column one of its first row. With uncertain ownership it advances
to a fresh line without erasing. F12 releases the grid for sequential reader
output. Returning to grid mode or resuming after suspension acquires space
again for the same scene. Fatal cleanup restores modes without repainting.

## Interactive terminal negotiation

A live terminal session sends XTVERSION, the XTGETTCAP RGB query, mode and
pixel-size queries and cursor-position samples in one exchange ending with
primary device attributes. The host
records the name, version and observed advance of a middle dot, a variation
sequence and a joined emoji on `TerminalCapabilityProfile`. A terminal
smaller than six columns by four rows or using a bounded placement skips the samples. A silent terminal
keeps its startup defaults. Ghostty reporting 1.2 or later can select
`legacy` unless the launch has an explicit tier.

An RGB reply with at least eight bits per channel upgrades a palette to true
colour. A Boolean RGB capability does the same. A launch that disabled colour
or selected the terminal's default colours keeps that choice. The session
uses the reported terminal family for links and mouse support. Direct mode
reports take precedence over family defaults for synchronized output (2026),
SGR mouse input (1006), passive motion (1003) and pixel coordinates (1016).

Pixel coordinates need a cell size. When the kernel supplies none, the host
uses the terminal's cell report or divides its text area by the grid if both
dimensions divide exactly. This works before the first image appears, including
over SSH. The default mouse policy can also use documented support outside
multiplexers. `PointerPrecisionPolicy.useHostSubCellWhenAvailable` requires a
positive mode report. A button can still receive clicks and drags when the
terminal declines passive motion.

In full screen the first frame containing an image queries Kitty graphics and Sixel support.
If the terminal offers both, the host prefers Kitty. An image that exceeds
the reported Sixel dimensions falls back to cells without changing how the
host draws other images. Startup and image probes use bounded reads. Pasted
transcripts cannot supply capability replies.

Set `RuntimeConfiguration.ambiguousWidth` or `SWIFTTUI_AMBIGUOUS_WIDTH` to
`narrow` (one column), `wide` (two) or `probe` (the default, one column
when the terminal stays silent). When Ambiguous characters occupy two
columns, controls choose ASCII chrome before measurement. Authored text
keeps Unicode unless the user requested ASCII output. Positioned output
anchors the next cell after a joined emoji, a variation sequence or an
Ambiguous character without a measurement.

The session enables grapheme clustering (mode 2027), theme notices (2031)
and focus notices (1004) when offered. It restores only modes it changed.
A theme notice refreshes the terminal colours. An unfocused window has
`@Environment(\.controlActiveState)` set to `.inactive` and dimmer default
tint and selection colours. Exhaustive switches over `InputEvent` need
cases for `.terminalThemeChanged` and `.terminalFocusChanged(Bool)`.

Use `ProgressView(value: fraction).terminalProgress()` for one taskbar
indicator in an interactive terminal. The last opted-in view wins.
`ProgressView().terminalProgress()` requests an indeterminate indicator,
and `.terminalProgress(isError: true)` requests the error state. SwiftTUI
refreshes OSC 9;4 while the view is present and clears it on removal or
session exit. Browser-only and redirected output omit the sequence.

## ASCII terminal output

Built-in styles choose their `ChromeGlyphs` before measuring the view. The
ASCII and basic tables use `[ ]`, `[x]` and `[-]` for a checkbox and `( )`,
`(*)` and `(-)` for a radio button. The label starts after all three cells.
The automatic spinner cycles through a vertical bar, slash, hyphen and
backslash. A stepper uses `<` and `>` while it can move and `[` and `]` at
the limits.

The terminal renderer also substitutes ASCII after layout. This step keeps
the width of each cell, so formatting an existing Unicode raster with
`.previewASCII` cannot make room for a three-cell checkbox. To preview the
layout too, give the test context the profile's `glyphTier` before rendering.
Each occupied braille cell of a shape becomes `#`. Authored braille receives
the ordinary unknown-character placeholder. A wide glyph keeps both columns.

## Canvas and shape glyphs

The raster and browser wire preserve the requested Canvas grid. For
`sextant2x3` and `octant2x4`, the terminal renderer checks the detected
terminal family. Kitty and Ghostty enable sextants. Ghostty reporting
version 1.2 or later also enables octants. For an unsupported grid the
renderer maps each occupied sample to the quadrants that it touches.
This keeps thin lines visible and leaves ordinary text alone.

On a TTY, set `SWIFTTUI_CANVAS_GLYPHS` to the densest supported grid.
`quadrants` forces both grids to use quadrants, `sextants` permits sextants
only, and `octants` permits both. A redirected stream or a dumb terminal
uses quadrants. ASCII mode takes precedence and prints `#` for each occupied
cell of either grid.

Filled curves and paths use solid blocks and quadrant edges by default.
Use `.environment(\.shapeFillGlyphs, .braille)` for dotted fills. Shape
clips, interior masks and tiles follow the selected fill. Curved strokes
retain braille in either mode.

## Shape rendering divergence register

**Strokes are one cell wide by design.** A terminal can draw a hairline
with a single box-drawing character. A band one cell thick would instead
occupy the entire cell, so a numeric line width would conflate two
different operations. For a thick band, fill a shape and overlay a second
fill inset with `inset(by:)`. A stroke paints its foreground over the
background already in each cell. Controls use `ShapeFillMode.interior` to
leave the outer ring on the surrounding surface. A menu that needs its own
surface beneath the ring fills the entire frame before applying a stroke.

**The analytic rounded rectangle uses a single corner cell.** A positive
`cornerRadius` rounds the corner where the palette supplies an arc. Its
magnitude does not change the analytic fill or stroke. A square corner is
the default for `Rectangle` and for a view border. Use a custom path for a
larger curve.

**Border placement belongs to the view.** A border is inset by default.
Use `.border(style: .double, placement: .outset)` to reserve cells around
the view. Supply a custom palette with `StrokeStyle(borderSet:)`, one
character per edge and corner, and alternating lengths with `dash:`. Stack
`.border(_:sides:)` modifiers for different side colors. The last applied
border supplies the color at a shared corner. For a rotating gradient use
`.conicGradient(colors:angle:)`. The angle starts at three o’clock and
increases clockwise. One turn is 360 degrees.

## Native scene lifetime

[NativeSceneHost](../Sources/SwiftTUIRuntime/Scenes/NativeSceneHost.swift)
validates the ordered window selections and creates one state store and focus
tracker for each window. The terminal and standalone web runners both use this
package-internal owner. A browser connection or an attached terminal can leave
and return while the window keeps running.

- [TerminalLaunch](../Platforms/CLI/Sources/SwiftTUITerminalHost/TerminalLaunch.swift)
  answers discovery queries without evaluating the app body. For a run it
  captures the available companion factory once. The first window owns the
  process terminal. The reader and companion use the same endpoint for each
  interactive window. POSIX discovery remains available with the companion off.
- [WebHostRunner](../Platforms/WebHost/Sources/SwiftTUIWebHost/WebHostRunner.swift)
  prepares a standalone server and one web transport per window. Choosing the
  initial browser window preserves the declaration order. The server can run
  with no connected browsers and no terminal.

The primary terminal reaching EOF, an explicit quit, server shutdown, a fatal
service error or cancellation ends the corresponding launch. The owner stops
admission and unblocks reads, joins the scene and service tasks, then releases
owned handles. A partial startup unwinds just the resources already acquired.
The run loop pairs each successful terminal entry with its exit. Crash recovery
uses the primary terminal's emergency reset independently of asynchronous cleanup.

## Maintainer notes

- **Wire contract.** The normative converged host-wire record, state,
  capability, delivery, and consumer contract is
  [HOST-WIRE-CONTRACT.md](HOST-WIRE-CONTRACT.md). The browser client
  in `swift-tui-web` mirrors the wire fixtures byte for byte (see
  [DEVELOPMENT.md](https://github.com/SwiftTUI/swift-tui-org/blob/main/docs/swift-tui/DEVELOPMENT.md)).
- **Platform declarations.** The package declares `macOS 15` and `iOS 18`
  platforms unless the build sets `DISABLE_EXPLICIT_PLATFORMS=1` (Linux CI
  does, to skip the Apple platform restriction).
- **Embedding.** Each embedded pane negotiates keyboard reporting with its
  own child program. See [SwiftTUITerminalView](https://github.com/SwiftTUI/swift-tui-terminal-view)
  for supported reports, Sixel and Kitty graphics subsets, and
  host-controlled OSC 99 notifications.
- **CI floors.** GitHub `macos-26` is the macOS CI floor. iOS CI builds
  host-compatible products but does not run tests.
- **Windows CI.** `.github/workflows/windows-build.yml` builds all targets +
  test bundles on `windows-11-arm` (arm64) and `windows-2022` (amd64) via
  `compnerd/gha-setup-swift`. It runs on pull requests, on every release tag,
  on dispatch, and nightly (the nightly run skips itself when `main` has not
  moved since its last green run). It does not run on a push to `main`. It is
  deliberately **not** wired into the org-root gates (per-repo
  version drift is planned). Windows test runners need
  `swift test -Xlinker /STACK:16777216` — the default 1 MiB runner stack
  kills deep-descent suites.
- **Windows checkouts are LF.** The committed `.gitattributes`
  (`* text=auto eol=lf`) exists because `core.autocrlf=true` checkouts append
  `\r` to the lines of rendered-text goldens and wire fixtures, and break
  byte-compare and parser tests. Never remove it; a CRLF-smudged working tree
  is the first suspect when one of these files fails on Windows only.
- **Windows dev workflow.** The macOS→Parallels-VM loop (prlctl exec, the
  `\\Mac\Home` share, the no-console trap, exit-code capture) is documented in
  the appendix of the org repo's
  `docs/plans/2026-08-16-001-windows-support-module-recut-plan.md`.

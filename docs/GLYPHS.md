# Drawing with terminal glyphs

The host supplies `glyphTier` before layout. Override it on a subtree to preview
`.ascii`, `.basic`, `.standard` or `.legacy`. A terminal's support can vary by
font and cell size. Always leave enough space for the ASCII alternative.

See the [full glyph reference](GLYPH-REFERENCE.md) for every host tier, spinner and fill ladder.

## Frames and rails

```swift
Text("hi")
  .border(style: .init(borderSet: .dashedTriple), placement: .outset)
Text("Focus")
  .border(.tint, style: .init(borderSet: .accentBar),
          placement: .outset, sides: .leading)
```

The dashes count strokes per cell. `.dashedDouble` and `.dashedDoubleHeavy`
are also spelled `.dashed` and `.dashedHeavy`. A round join rounds light corners.

```text
Double   Triple   Quadruple    Heavy double   Heavy triple   Heavy quadruple
┌╌╌┐     ┌┄┄┐     ┌┈┈┐         ┏╍╍┓           ┏┅┅┓           ┏┉┉┓
╎hi╎     ┆hi┆     ┊hi┊         ╏hi╏           ┇hi┇           ┋hi┋
└╌╌┘     └┄┄┘     └┈┈┘         ┗╍╍┛           ┗┅┅┛           ┗┉┉┛

hairline   hairlineOuter   thick   reinforced   quarter   ASCII
 ▁▁         ▔▔             █▀▀█    ┏──┓         ▛▆▆▜      +--+
▕hi▏       ▏hi▕            █hi█    │hi│         ▎hi▊      |hi|
 ▔▔         ▁▁             █▄▄█    ┗──┛         ▙▂▂▟      +--+

accentBar   accentBarThin   accentBarHeavy   ASCII
▌Focus      ▎Focus          ┃Focus           >Focus
```

Give the hairline panel its own fill. The corner pieces U+1FB7C–U+1FB7F
require the legacy tier (C). The four cells are blank at basic and standard
tiers. In ASCII the whole frame uses plus signs, hyphens and pipes. An
eighth-block edge makes a visible step against a centred rule. Use a centred
box-drawing stroke at a junction. The thick preset assumes cells twice as tall
as they are wide.

The quarter frame uses the `reversed` slots of `BorderSet`. With opaque border
ink and an opaque fill below it, the rasterizer exchanges the two colours on
the top and right. Both the terminal and browser receive the same painted
cells. Without both opaque colours it leaves the original glyph and ink intact.

## Table borders

The automatic table draws a rounded frame and a rule under the header.
Use `.tableStyle(.grid)` to restore the rounded grid with rules between
body rows, or `.tableStyle(.bordered)` for a square grid.

For a custom style, replace the fifteen strings in `TableBorderGlyphs` with
`BorderSet` values. Pass the result as `borderGlyphs` to `ResolvedTableStyle`.
This example keeps the rounded grid and makes the header rule heavier.

```swift
let rules = TableBorderGlyphs(
  outline: .rounded, columns: .single, headerRule: .heavy, rowRule: .single)
```

`outline` replaces the outer edges and corners. Use `columns` for the
vertical dividers and split the old middle rule into `headerRule` and
`rowRule`. The renderer joins intersecting strokes, so remove explicit
junctions on the top, middle and bottom edges. An optional `headerFrame`
overrides the top edge and the verticals above the header rule.

`TableBorderGlyphs()` uses a square frame and omits body rules.
`TableBorderGlyphs.plain` adds them. Set a rule to `.none` to release its
row. Setting `columns` to `.none` leaves a one-cell gap between columns.

## Cards and buttons

```swift
Text("Card").background(Color.blue)
  .border(Color.blue, style: .init(borderSet: .cardPadding),
          placement: .outset, sides: [.top, .bottom])
Text("OK").padding(1).background(Color.blue)
  .bevel(.blue, state: configuration.isPressed ? .pressed : .raised)
```

Draw the top and bottom of the card with its fill colour. The half rows
continue the fill. ASCII keeps the padding as blank rows. A button style can
swap its light and dark edges without moving its content. The bevel uses the
same colour as the surface to derive both tones.

```text
Card     Raised     Pressed    ASCII bevel
▄▄▄▄     ┌──┐       ┌──┐       +--+
Card     │OK│       │OK│       |OK|
▀▀▀▀     └──┘       └──┘       +--+
```

## Tile patterns and outline guides

Use `Rectangle().fill(TileStyle(.diamond, foreground: .blue))` to repeat a
pattern. Each column below shows two rows and the ASCII equivalent.

```text
hatchForward   hatchBackward   crosshatch   diamond   horizontalLines   verticalLines   grid
╱╱ //          ╲╲ \\            ╳╳ xx        ╱╲ /\     ── --             ││ ||           ┼┼ ++
╱╱ //          ╲╲ \\            ╳╳ xx        ╲╱ \/     ── --             ││ ||           ┼┼ ++

.outlineStyle(.heavy)   .outlineStyle(.dashed)   .outlineStyle(.ascii)
┣━ src                  ├╌ src                   |- src
┃ ┗━ main               ┆ ╰╌ main                | '- main
┗━ tests                ╰╌ tests                 '- tests
```

The default outline and both decorative guide styles use the ASCII
connectors on an ASCII host.

## Rows and navigation

Use `Chip("Preview", tone: .accent)` for a short filled label. A chip uses
the theme's badge paint with half-block ends. It keeps visible brackets on an
ASCII host or at 16 colours and below. `Text("Inbox").badge(3)` adds a trailing
row count. The same modifier on a `Tab` preserves the tab declaration. Zero
hides a count, and nil or an empty string hides a text badge.

Use `.listSelectionIndicator(.bar)` for the shared focus rail. The other
choices are `.chevron`, `.smallChevron`, `.triangle` and `.ascii`. A
`TranscriptRow("Ready", kind: .result, streaming: true)` adds a result elbow
and cursor. Use `.continuation` for a hanging rail in a list or scrolling log.

`Breadcrumb(["Home", "Builds", "Today"])` keeps the end of the path visible.
Use `.inset` between filled segments. Choose `.powerline` only when the user's
font has the Powerline arrow at U+E0B0. The default chevron requires no patched
font. `PageIndicator(count: 5, selection: $page)` accepts the same zero-based
binding as a paged tab view. It scrolls a window of dots in a narrow row
and exposes the full page number and count to assistive technology.

## Bars

```swift
let copy = KeyPress(.character("c"), modifiers: .ctrl)
KeyHintBar([KeyHint(copy, "Copy", priority: 2), KeyHint(.init(.escape), "Close")])
  .onKeyPress(copy.key, modifiers: copy.modifiers) { _ in
    copySelection()
    return .handled
  }
StatusBar { Text("Build") } middle: { Text("Compiling") } trailing: { Text("73%") }
MenuBar([.init("View", commands: [
  .init("Grid", isChecked: showsGrid) { showsGrid.toggle() }
])])
```

Higher-priority hints stay visible first. Equal priorities keep the earlier
hint. The middle of a status bar yields first, then the leading slot. The
trailing slot keeps its width longest. Use left and right to focus a menu,
Return to open it and Escape to dismiss it. A command's optional chord shows
the app's binding at the right of its row. Register the binding in the app.

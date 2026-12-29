# Drawing with terminal glyphs

The host supplies `glyphTier` before layout. Override it on a subtree to preview
`.ascii`, `.basic`, `.standard` or `.legacy`. A terminal's support can vary by
font and cell size. Always leave enough space for the ASCII alternative.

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

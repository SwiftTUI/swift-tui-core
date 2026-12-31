# Presenting a view

Use `.presentation` when an editor, inspector or message needs its own position,
interaction or paint. Keep one declaration in the view tree and change its
arguments while the panel is open. The editor below keeps its draft as it
moves between a bottom sheet and a cover.

```swift
import SwiftTUIRuntime

struct Files: View {
  struct File: Identifiable, Sendable { let id: String }
  @State private var file: File?
  @State private var expanded = false

  var body: some View {
    Button("Edit") { file = File(id: "Notes") }
      .presentation(
        "File editor", item: $file,
        layout: expanded ? .fill : .container(pinned: .bottom, width: .cells(52)),
        backdrop: .dim(0.35),
        onDismiss: { expanded = false }
      ) { selection in
        Editor(name: selection.id, expanded: $expanded)
      }
  }
}

private struct Editor: View {
  let name: String
  @Binding var expanded: Bool
  @State private var draft = ""
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack {
      Text(name)
      TextField("Draft", text: $draft)
      Button(expanded ? "Shrink" : "Expand") { expanded.toggle() }
      Button("Close") { dismiss() }
    }
  }
}
```

Use a Boolean if there is no selected value. Here the panel stays open while the
user works elsewhere. A press outside closes it and consumes the click.

```swift
struct Filters: View {
  @State private var showing = false
  @State private var query = ""

  var body: some View {
    Button("Filters") { showing = true }
      .presentation(
        "Filters", isPresented: $showing,
        layout: .besideSource(.bottom, width: .fit(max: 32)),
        interaction: .modeless, dismissOn: [.escape, .outsidePress]
      ) {
        TextField("Name", text: $query)
      }
  }
}
```

A dismissal writes `false` or `nil`. The item and its ID must be sendable.
A value with the same ID refreshes the content in place. A different ID starts
a fresh editor. A dismissal captured by the previous editor cannot clear that
different selection. Each committed removal, including removal of the presenter,
calls `onDismiss` once. The scene behind a cover stays mounted.

## Choose a rectangle

The **source** is the view you modify. The **viewport** is the scene's available
rectangle. A container layout uses the viewport even if the source is a zero-size
view. For the last row, define the right half with
`let region = UnitRect(origin: .top, size: .init(width: 0.5, height: 1))`.
Both binding forms accept every layout.

| Use | `layout` | Interaction |
| --- | --- | --- |
| Cover | `.fill` | Modal |
| Search panel | `.container(pinned: [.top, .horizontal], height: .fit(max: 10))` | Modal |
| Bottom sheet | `.container(pinned: .bottom, width: .cells(30))` | Modal |
| Detached prompt | `.container(width: .fit(max: 36))` | Modal |
| Source popover | `.besideSource(.bottom, gap: 1)` | Modal or modeless |
| Regional notice | `.container(in: region, alignment: .bottomTrailing)` | Passive |

The default `.container()` centers the content with one cell of inset where
space permits. On each axis, two pins fill the available length, one pin fixes
that edge and no pins use alignment. A fixed length or cap on a doubly pinned
axis produces a diagnostic and the pins win. Only free edges get insets. An odd
spare cell goes on the trailing or bottom side. Width resolves first, so wrapped
text determines height at the actual width. Lengths include padding and borders
and shrink to fit. Oversized children are clipped. Keep a close action visible
and put long content in a `ScrollView`.

A source layout reads the current visible position during placement. Attach it
to the actual row or button. Use `anchor: .point(.bottomTrailing)` for a corner
or `.rect(...)` for a fraction of that view. These coordinates refer to the
unclipped source. A separate caret or selection needs geometry supplied by its
owner. The requested edge names the side where the panel appears. The panel
slides along that edge, tries its opposite and then checks unused sides in
trailing, bottom, leading, top order. If nothing fits or the anchor scrolls out
of view, interactive content centers and a passive hint hides. Both recover
without reopening. An entirely offscreen container region falls back to the
viewport for interactive content and hides passive feedback.

An overlay takes no space from its source. Use a stack or `safeAreaInset` for a
dock that must resize the editor. A region changes placement only. It cannot
isolate input to one pane or avoid collisions between independent panels.

## Input and appearance

- `.modal` is the default. It confines focus and assistive actions. Dismissing
  restores a valid focus target. A modeless child cannot expose a blocked layer.
- `.modeless` allows traversal between the panel and the presenter. The panel
  consumes pointer input inside its rectangle, including empty cells.
- `.passive` contributes a polite status and takes no focus, Escape or pointer
  input. Use a modeless panel for an actionable message such as Undo.

Interactive panels accept Escape by default. Add `.outsidePress` to consume
the closing press. Pass `dismissOn: []` for programmatic dismissal only.
The title labels the surface for accessibility. Draw any visible title, border,
padding and controls in the builder. The default `.terminalSurfaceBackground`
fills the panel, including empty cells. Override it with `surfaceBackground:`.
The independent backdrop defaults to `.unchanged`. Use `.dim(0.35)` or
`.fill(Color.blue)` to paint over lower layers. None of these paint choices
changes input routing.

## Motion

Opening and closing are immediate by default. Pass a standard transition to
move the measured panel. For example, add this argument before `onDismiss:`
in the editor above.

```swift
transition: .asymmetric(
  insertion: AnyTransition.move(edge: .bottom).combined(with: .opacity)
    .animation(.easeOut(duration: .milliseconds(180))),
  removal: .identity
)
```

For content-only motion, apply `.transition(...)` to the builder's single root
and omit the panel transition. The frame stays still. A panel choice, including
explicit `.identity`, wins over the root. A modifier on the source describes
the source's own insertion and removal. Conditionals inside an open panel use
ordinary view transitions.

An attached animation supplies timing on a plain write and on dismissal by
Escape or expiry. A bare effect needs timing on that particular change.
Opening with `withAnimation` does not animate a later Escape. Explicit
suppression and reduced motion settle immediately. Input, tasks, accessible
actions and dismissal callbacks follow logical removal, even during a visual exit.

The same opt-in applies to `sheet`, `paletteSheet`, `fullScreenCover`, `alert`,
`confirmationDialog` and `toast`. Attach timing to the transition to include
prompt actions, Escape and automatic dismissal.

```swift
let fade = AnyTransition.opacity.animation(.linear(duration: .milliseconds(200)))

Button("Review") { reviewing = true }
  .alert("Save changes?", isPresented: $reviewing, transition: fade) {
    Button("Save") { save() }
  } message: {
    Text("The file has changed.")
  }
  .toast("Saved", isPresented: $saved, duration: 2, transition: fade)
```

A prompt or sheet fades its configured dimming in place on the panel's timing.
A palette stays pinned to the top and a cover fills the viewport at rest.
Closing during entry or reopening during exit continues from the visible sample.
A queued prompt starts its transition when it becomes visible.

Each toast owns its transition and deadline. A whole-toast transition also
moves older notices between their measured rows as the toast enters or leaves.
A content-only transition affects the message inside the toast. Without a
panel effect, stack changes are immediate. Changing row positions preserves
the surviving notices' tasks and dismissal callbacks.

## Migrating an existing application

Use Core `1.0.0-alpha.12` directly or select launcher `1.0.0-alpha.11`, which
includes it. Core releases through `1.0.0-alpha.5` predate the modifier.
Keep existing helper calls on those releases.

| Existing declaration | What to keep or change |
| --- | --- |
| `sheet`, `sheetStyle` | The standard sheet remains centered. Keep its header, close control and scrolling through the helper. Use a bottom pin for a new bottom sheet. |
| `fullScreenCover` | Keep it for the standard cover. Use `.fill` for one editor that can also appear at another size. |
| `popover`, `popoverStyle` | Keep the helper's arrow and styling. For an unstyled panel, name the panel side in `.besideSource`. |
| `alert`, `confirmationDialog`, `promptStyle` | Keep default actions, roles and independent first-in, first-out queues. The selected action runs before the original prompt closes. A replacement stays open. |
| `paletteSheet`, `paletteStyle` | Apply the style outside the sheet. The nearest palette consumes ordered commands even while closed and creates no focus boundary until opened. Use a three-sided panel for ordinary search content. |
| `toast`, `ToastStyle` | Keep the helper for stacking and individual deadlines. Use one passive presentation for a separately positioned notice. Independent presentations can overlap. |
| `popoverTip`, menus | Keep tip eligibility, dismissal memory, and action handling with the helper. Keep selection and submenu navigation with the menu. |

Specialized styles govern their own helpers. A general presentation uses its
explicit placement and paint and adds no helper chrome. Apply an ordinary
background to the child for custom drawing. A custom backdrop view, draggable
detents and automatic collision avoidance are outside this API.

## Built-in modal weight and depth

Alerts, confirmation dialogs and standard sheets draw a double rule and dim
the underlying view by 35 percent toward the terminal background. The
background text stays in place. Reduce Transparency substitutes a light shade
tile (a period on ASCII hosts). Set `backdropOpacity` to zero to leave the
underlying view unchanged, or choose `borderStroke = .single` in a custom
style to restore the lighter rule.

Ordinary panels use light or rounded rules. Heavy accented rules identify
focus. A dropdown sheet reaches the edge of the terminal and uses its existing
bottom divider in place of a closed frame. A popover uses rounded corners.
A menu uses an inner half block to keep the floating edge distinct from the
trigger while preserving the compact insets. Neither anchored surface dims
the rest of the window. The general-purpose presentation modifier keeps its
independent backdrop policy.

The optional `shadow` field of a resolved sheet, prompt, menu or popover style
uses the same values as the view modifier. A standard sheet draws its shadow
outside the panel. The full-width dropdown has no side margin.

```swift
Text("Review").padding(1).background(Color.blue).shadow(.dimmed)
Text("Menu").shadow(.halfBlock)
Text("Options").shadow(.shade(.light))
```

The dimmed shadow tints underlying cells two columns to the right and one row
down. It preserves their text. The block edge and shade variations draw
glyphs, so the shade remains distinct at 16 colours. On ASCII hosts the
block edge disappears and the shade uses a period. Shadows leave measurement
and pointer targets unchanged and stop at the viewport edge.

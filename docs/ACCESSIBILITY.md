# Accessibility (internal notes)

This file describes how one semantic snapshot feeds each accessibility consumer.

## The extraction pipeline

Authored `.accessibility*` modifiers write `SemanticMetadata`. During the
semantics phase of the pipeline, `SemanticExtractor` walks the placed tree and
produces a `SemanticSnapshot` whose `accessibilityNodes` is a flat array of
`AccessibilityNode` values. Parent links are stored, so the array
reconstructs a tree.

The extractor puts no focus state into the snapshot, and the two kinds of focus
then take different ways to a consumer. Keyboard focus stays outside: a
`SemanticFrame` carries the focused identity beside the snapshot, so a focus
move needs no new extraction. Assistive focus goes into the snapshot that the
run loop presents: `AccessibilityFocusCoordinator.present` sets
`isAccessibilityFocused` on the nodes and fills `accessibilityFocusRequest`.

## Snapshot consumers and their limits

Browser wire frames have a bounded accessibility representation.
When an oversized tree would reject a visual frame, the encoder retries without
the tree and reports `accessibility.budgetExceeded` through the standard runtime
diagnostic channel. The host clears its previous tree; the complete tree returns
when it fits again. No labels or editable values are shortened, and the original
semantic snapshot used by terminal consumers is unchanged. See the
[wire admission policy](HOST-WIRE-CONTRACT.md#allocation-budgets) for limits and
diagnostic delivery.

The built-in companion paints the scene on a canvas and places native
semantic elements over it. An app can serve a custom page through
`RuntimeConfiguration.browserAssetsPath`.

| Consumer | Current behavior | Evidence boundary |
| --- | --- | --- |
| Terminal cursor mode | Uses focus and cursor anchors to position the hardware cursor. Off by default; text input retains its caret. | Emits terminal bytes, not a semantic tree or spoken announcement. Reader compatibility requires testing. |
| Terminal reader | Sequential committed semantic chunks, independent review/history, bounded updates, text editing and typed actions in the existing scene owners. `--reader`, `SWIFTTUI_READER=1`, or F12 activates it. | PTY and runtime tests establish state/routing; actual terminal, screen-reader and remote profiles require separate qualification. |
| Canvas browser | An ARIA sidecar receives semantic nodes; supported controls route typed actions back to Swift. | Names, roles and unit assertions do not prove complete assistive task access. |
| Test support | `renderLinearAccessibilityOutput(_:)` produces a reading-order string using `LinearAccessibilityRenderer`. | A snapshot assertion utility, not a shipped interactive terminal reader or screen-reader output capture. |

The reader's implementation is in `SwiftTUIRuntime/Accessibility/TerminalReader*`.
Its in-process action acknowledgements are correlated separately from the
browser wire acknowledgement, so either input can follow the other before a
frame commits. It does not reuse the test-support linear snapshot renderer.

### Reviewing a text draft

Start with `--reader`. At a text control, `edit` makes a private draft.
`read` gives its text and position. `select START END` uses zero-based Swift
Character offsets in either direction. Use `insert TEXT`, `replace TEXT`,
`append-line TEXT` or `delete` to edit. `commands` lists enabled command
IDs. Try `do move.rowStart`, `do startSelection`, `do move.rowEnd`, `read`,
`do finishSelection` and `do copyWithinApp`. The reader uses the committed
content width when available and describes logical lines without a viewport.
`do undo` and `do redo` operate on draft history. `save` checks the live
target and sends one directed edit or selection. `cancel` discards the draft.
Protected input withholds draft text and commands. Ctrl+C retains its reader
exit behavior.

The focused nonsecure editor also advertises named actions for the Edit
menu and available commands. The visual panel shares the editor focus stop.
Status announcements report selection mode, failed clipboard operations and
history actions. Caret position, clipped selection rectangles, visual row
ranges and pointer hits come from the same placed layout. The public
selection binding uses Character offsets. Host and accessibility requests
use UTF-16. See [Text editing](TEXT-EDITING.md) for a keyboard walkthrough.

## Differentiate Without Color

Set `accessibilityDifferentiateWithoutColor` on a subtree to request non-color
cues. A style receives the choice in
`styleEnvironment.accessibilityPreferences.differentiateWithoutColor`. The
built-ins keep their normal paints. A focus cue respects `focusEffectDisabled()`.
Text decorations on control labels follow the usual inheritance rules, so a
label that explicitly sets or clears its own decoration takes precedence.

The style audit below covers the states that change paint, including the
cases where an existing glyph or a change of shape already carries the state.

| Built-in style family | State and cue |
| --- | --- |
| Button | Automatic and bordered-prominent use fill for focus. Bordered-prominent also uses bold text in every state. The preference adds an underline. Bordered also thickens its outline, and plain and link have a leading rail. A held press gets a double underline. Role colors reinforce the action named by the author, such as Delete or Cancel. Roles do not change on activation. |
| Toggle | Automatic and checkbox have distinct off, on and mixed glyphs. Button adds `[ ]`, `[x]` or `[-]` to the highlighted row. The rail marks focus. |
| Picker | Segmented adds brackets around the selection and spaces around the other options to keep their routes fixed. Inline and menu mark selection with a rail. Radio group uses the same selected and unselected marks as the automatic Toggle. Focus thickens the container border or adds a rail to the menu trigger. The collapsed trigger names the value and its arrow indicates expansion. |
| Slider and Stepper | The slider thumb, track and value show position. The stepper prints the value, and its arrows turn hollow at a bound. Compact uses `x` in place of an unavailable sign. Focus uses the rail or an underline in compact. |
| Menu and DisclosureGroup | Arrows change direction on expansion. Automatic and inline menu triggers and standard disclosure rows have a focus rail. Button and borderless menu triggers and compact disclosure rows underline on focus. |
| Shared control rows | A held press adds a double underline to toggle, slider, stepper, menu and disclosure rows. Disabled controls use the theme’s placeholder color at full opacity. Their labels, button labels and disabled picker choices also get a strike. |
| Link, including inline links | A focused link becomes bold and a held link becomes italic. This preserves the distinction between underlined and plain links. Disabled links use placeholder ink. The underlined style also changes to a dotted line. |
| TabView | An underline marks the focused label independently of the selected tab's rule, open bottom edge or powerline separator. Powerline also bolds the selection, including the last tab without a trailing separator. The overflow trigger changes glyph on expansion and selection. Overflow rows use a rail and a focus underline. |
| List and Table | Lists keep the selection rail and add `>` in its gutter for the active selected row. Tables thicken the top and bottom rules on focus, even without a selection. They use the first column's padding for row markers. `+` marks the active selected row, `*` another selected row and `>` an unselected cursor. Neither marker moves row content. |
| ScrollView | A focused indicator uses a full block in place of a partial block, on both reserved and overlaid tracks. Position and extent are geometric. |
| TextField, SecureField and TextEditor | Italics distinguish prompt text from a value. The caret, reverse video, explicit line-break marks and spelling underlines already distinguish editing states. Rounded borders thicken on focus. Disabled fields use placeholder ink. Protected document text keeps its contrast for reading. |
| Toast | Info, success, warning and danger have different icons. The preference replaces each icon with the tone name so the meaning remains explicit in a limited glyph set. Custom styles own their icon and message. |
| ProgressView and Spinner | Values, tracks and glyphs distinguish progress and activity. These controls have no focus, press or selection state. |
| Outline, palette and ControlGroup | Disclosure arrows show expansion. The palette marks the current command with `>`. The contained buttons and menu use their own interaction cues. |
| GroupBox, Label, LabeledContent, toolbar and presentation surfaces | The containers have no independent selection or press state. A visible sheet, prompt, cover or popover conveys presentation by its presence. Titles, commands and actions retain their own labels and control styles. |

`AccessibilityColorPolicyTests` checks these cues on the rendered surface,
including the off state of the preference and suppressed focus effects. The
tests inspect text, glyphs and decorations before terminal capability fallback.
They cannot guarantee that every terminal font displays every decoration.

## Assistive action contract

`AccessibilityNode.actionTarget` identifies one live control in one scene. It
is opaque: adapters must echo the published token, never derive it from the
public authored identity, and discard tokens when the scene ends. A recreated
control gets a new token even if its authored identity is reused. A request
resolves against the semantic snapshot of the last frame that a host was given
(`RunLoop.presentedSemanticSnapshot`) and against the active focus regions.
They do not synthesize keyboard events or invoke ancestor key handlers.
WebSocket ingress attaches its connection token to requests in process. The run
loop drops queued requests from a retired host session before state mutation or
acknowledgement, including when a new page reuses the same request ID. This
provenance is package-only and does not change the wire format. Untagged requests
from other host adapters retain their existing behavior.

`control.actions` advertises focus, activate, increment, decrement, and/or
setValue, editText and selectText. `control.value` is boolean, number, or text. Numeric controls publish
optional minimum, maximum and step. SecureField omits its value entirely.
The runtime rejects stale, disabled, hidden/out-of-scope and unsupported targets,
wrong value types, nonfinite numbers and numbers outside published bounds.
The owning control compares against its live binding so value echoes are inert,
including multiple requests before the next render. Focus echoes are also inert.

Supported primitive routes:

| Control | Actions besides focus | Published value |
| --- | --- | --- |
| Button and activating controls | activate | none |
| Toggle, DisclosureGroup | activate, setValue | boolean |
| Slider, Stepper | increment, decrement, setValue | number |
| TextField, TextEditor | setValue, editText, selectText and focused custom actions | text |
| Selectable-only TextField, TextEditor | selectText and permitted focused custom actions | text |
| SecureField | setValue, editText | omitted |

Text edits carry a replacement string and directed UTF-16 anchor/head offsets.
Selection-only requests carry the expected current string and never write the
application binding. Both endpoints must be valid grapheme boundaries. The
runtime rejects stale expected text and out-of-range/split-grapheme selections.
Read-only nonsecure editors permit selection review while rejecting value mutations.
Ordinary keyboard commands reuse the resulting caret. Secure fields do not
publish their value or selection. They neither
advertise nor accept `selectText`: every selection-only request is unsupported,
without comparing the supplied text to the secret. Secure `editText` and
`setValue` remain replacement operations and acknowledge valid values identically
whether or not the replacement equals the previous value.

### Wire compatibility

Full and delta records add optional node fields `actionTarget`, `actions`,
`isEnabled`, `value` (`{type: "boolean"|"number"|"text", value: ...}`),
`valueMin`, `valueMax`, `valueStep`, and nonsecure editor `textSelection`
(`[anchor, head]` in UTF-16 code units). Presentation-only nodes omit these
fields, except that any node under a disabled environment carries
`isEnabled: false`, control or not; hosts read an absent `isEnabled` as
enabled. A host must require an action token and advertised action before
sending a request; this also detects older runtimes without action support.
Unknown optional fields remain ignorable by older hosts.

Picker nodes can carry `selection`, with `presentation` (`menu`, `list`,
`radioGroup`, or `segmented`) and ordered `options` containing opaque `id`,
`label`, and `isEnabled`. Radio/segmented options with placed style routes also
carry optional `rect: [x, y, width, height]` in scene cell coordinates. These
bounds exclude the Picker's label, border and padding and remain available for
disabled options. Missing or clipped-out routes omit `rect`; older producers
also omit it. Hosts must not infer exact option geometry by dividing the whole
Picker rectangle. Selection commands still echo the opaque option ID through
text `setValue`; geometry is display metadata, never an action token.

The shared WASI/WebSocket input parser accepts newline-terminated records
introduced by RS (`0x1e`):

```text
accessibility:<percent-encoded-target>:focus
accessibility:<percent-encoded-target>:activate
accessibility:<percent-encoded-target>:increment
accessibility:<percent-encoded-target>:decrement
accessibility:<percent-encoded-target>:setValue:<boolean|number|text>:<percent-encoded-value>
accessibility:<percent-encoded-target>:editText:text:<percent-encoded-text>:<anchor>:<head>
accessibility:<percent-encoded-target>:selectText:text:<percent-encoded-expected-text>:<anchor>:<head>
```

Encode UTF-8 bytes using URI-component escaping, including colons, newlines,
percent signs, and RS. Invalid or oversized records are discarded under the
existing input budget. A host can insert a decimal request ID immediately after `accessibility:`.
The next presented frame includes `accessibilityActionResponse` with that ID
(as a decimal string), target token, and result. The response is a persistent
watermark for the last processed request, including rejections and no-ops;
coalesced or polled frames therefore acknowledge every earlier request on the
same ordered scene channel. It never repeats submitted values. Hosts use it
to keep an unacknowledged edit from being overwritten by an older frame and to
restore authoritative state after rejection. IDs belong to one scene session
and, on WebHost, to one connection: a reconnected page numbers its requests
afresh, so no frame it receives, including the keyframe replayed on reconnect,
carries the previous connection's watermark.
Values and focus in subsequent frames remain runtime-authoritative; adapters
must suppress callbacks while reflecting them.
In tests, `HostedSceneSession.send(.accessibility(request))` exercises the same channel.
The request has no authority outside its owning scene and must use that scene's
input channel. Host-specific adapters and actual assistive acceptance are
separate from this shared dispatch implementation.

## Known gaps

Semantic snapshots and runtime tests alone cannot establish WCAG conformance
or screen-reader listening results.

The manual screen-reader listening review protocol lives in
`Tests/SwiftTUIRuntimeTests/Accessibility/README.md`.

## Optional widget properties

`AccessibilityProperties` is shared semantic metadata for control authors and
host integrations. Attach it with `View.accessibilityProperties(_:)` or set
`SemanticMetadata.accessibilityProperties`; extracted nodes expose `properties`.
The payload supplies selected, expanded, required, invalid, busy and read-only
states; descriptions and value descriptions; language and authored text kind;
heading/tree levels; table indexes/counts/spans and sort direction; set position
and size; and same-scene label, description, error, control, ownership, reading
flow and active-descendant relationships. Relations use semantic `Identity`
values. Authors can attach `.accessibilityProperties(.init(identifier: anchor))`
to a target and use that same `Identity` anchor in a relationship. The extractor
resolves unique visible anchors to current node IDs; missing, hidden, self and
ambiguous targets are removed. Anchors are scene-unique and do not alter graph
identity. Public `.id(...)` values are scoped graph IDs, not semantic anchors.

Composition merges specified fields individually. `nil` preserves an earlier
value; `false`, `""` and `[]` explicitly override it. Positions, levels and spans
must be positive. Counts admit zero and `-1` for unknown. Invalid or non-JavaScript
safe integers become unspecified. Supply properties appropriate to the role;
metadata does not implement a widget's interaction pattern or validation logic.

```swift
TextField("Email", text: $email)
  .accessibilityProperties(.init(
    required: true,
    invalid: emailIsInvalid,
    description: emailIsInvalid ? "Enter a complete email address." : ""
  ))

Text("Bonjour le monde.")
  .accessibilityProperties(.init(language: "fr", textKind: .paragraph))
```

The browser presents authored paragraphs, code and quotations as text nodes.
Headings expose their level. Relationship references resolve only to present, nonhidden elements in
the same scene and clear when a target disappears. A read-only control remains
focusable, but the runtime rejects assistive mutation with `unsupported`.
This is an assistive routing policy, not a general keyboard/pointer editing lock;
control authors must apply their own editing policy to those paths.

The shared WASI/WebSocket surface encoder emits an optional `properties` object
on each accessibility node in full frames and deltas. Deltas replace the complete
semantic tree, so absence removes previous properties. The existing action
kinds and opaque committed target tokens are unchanged. Adapters accept the
absence of `properties` and ignore unknown optional object keys. Malformed known
fields reject the frame. Secure-field control values
are omitted at the wire boundary even if an integration supplies one.

These are shared contracts and authoring primitives, not completion of default
semantics for every built-in widget, general custom action APIs, terminal
semantic reading or new screen-reader task qualification.
The browser mappings follow [WAI-ARIA 1.2](https://www.w3.org/TR/wai-aria-1.2/).

### Public custom actions

An optional `opensLink: true` on a link control permits the presentation host to
open its textual destination instead of sending a second Swift activation. The
primitive sets it only for the default opener. Authored `OpenLinkAction` and
default `accessibilityAction` callbacks keep Swift authoritative. Browser hosts
honor their configured link callback, otherwise use a native safe-scheme anchor.
Disabled/read-only links cannot open. Older nodes omit this flag.

An optional `customActions` array lists nonempty operation names on an actionable
node. Its `actions` array includes `custom`. Hosts submit
`accessibility:<requestID>:<target>:custom:name:<percent-encoded-name>` using the
existing record framing. Names are exact per-control identifiers; the committed
list must contain the requested name. Unicode, delimiters and newlines use the
same UTF-8 percent encoding as text values. Unsupported names have no effect.
Older hosts can ignore the additive field; they cannot operate those actions.
The browser adapter presents named operations as associated native buttons.


### Browser prose and native editing

Independent ordinary `Text` carries `textKind: plain`; authored paragraphs use
`paragraph`, and heading roles retain their level. Supporting browser adapters
render semantic source strings as real text, preserving the text node on an
unchanged frame. Inline links and surrounding text remain in authored order
without repeating the parent string. Language inherits through structural
wrappers and explicit child language takes precedence. Primitive label chrome
and authored aggregate names retain their existing ownership rules.

Native editors retain composition while frames arrive and commit the final text
and directed caret once. An unchanged acknowledged value does not reset the
native editor or undo history. Late events from a removed/replaced editor cannot
mutate its replacement. These source contracts do not establish actual reader
text-unit navigation or universal browser undo support.

## Correlated input admission

Accessibility request IDs admit one through twenty ASCII decimal digits within
UInt64, including bounded legacy zero padding. Signs, separators, non-ASCII
digits and overflow are rejected before dispatch. An opaque nonempty action
target is independent of the host element's identity and the request ID. Text and targets
are percent-encoded so LF and RS cannot split a valid command. The WASI stream
parser preserves exactly one action across arbitrary input fragmentation.

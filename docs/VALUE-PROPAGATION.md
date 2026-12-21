# Choosing how a value travels

Start with the reader. A layout needs one child's metadata. A toolbar needs
items from an entire subtree. A pointer handler needs a placed target. The
lifetime of each value follows the object that can answer that question.

| Reader | Producer and precedence | Boundary and removal |
| --- | --- | --- |
| A descendant | An [environment edit](../Sources/SwiftTUIViews/Environment/ResolveContext.swift) changes the context before descent. Outer edits run first. A nearer write replaces its field, while a transform edits the inherited value. | The edit covers only that subtree. Removing it exposes the parent value or key default. [Appearance tests](../Tests/SwiftTUIRuntimeTests/AppearancePropagationTests.swift) |
| The immediate container | Each child supplies its own [container values](../Sources/SwiftTUIViews/Layout/ContainerValues.swift). A group distributes writes to its elements. The nearest write to a field wins. | Geometry wrappers preserve the entry. Even a one-child stack stops it. Removing the write restores the group value or default. [Container tests](../Tests/SwiftTUIRuntimeTests/ContainerValuesTests.swift) |
| An ancestor | A [preference modifier](../Sources/SwiftTUIViews/Modifiers/Preference.swift) replaces or transforms the output at its position. Parents [reduce siblings](../Sources/SwiftTUIGraph/Preferences/PreferenceValues.swift) in tree order. | A host consumes the keys it owns. Removing a child removes its contribution. An enclosing transform still acts on the default. [Preference tests](../Tests/SwiftTUIRuntimeTests/PreferenceSurfaceTests.swift) |
| A scene command or focus reader | The first publisher in active scene tree order supplies each default. The [focused value registry](../Sources/SwiftTUIGraph/Registries/FocusedValuesRegistry.swift) selects the nearest publisher on the focused path per key. | Leaving that path restores the scene value or nil. Covered and unmounted publishers lose authority. [Scene tests](../Tests/SwiftTUIRuntimeTests/FocusedSceneValueTests.swift) |
| A routed event | A [handler declaration](../Sources/SwiftTUIViews/State/HandlerDescriptorIntake.swift) names a target. A [located drop](../Sources/SwiftTUICore/Semantics/DropDestinationRoutes.swift) uses placed bounds. An unlocated drop uses focused ancestry or an unambiguous visible destination. | The accepted frame installs the eligible routes. Replacement retires departed targets. A discarded candidate cannot install a handler. [Drop tests](../Tests/SwiftTUIRuntimeTests/DropDestinationDispatchTests.swift) |

## Preserve the modifier's position

Suppose a geometry reader contributes its width to a sum. An observer inside
a write of 77 sees 30, then 20 after a resize, then 0 when the child writer
disappears. An observer outside that write receives 77 once. Replacing the
write with a transform that adds 5 yields 35, 25 and 5. An observer reads a
value without consuming it. See the [live resize tests](../Tests/SwiftTUIRuntimeTests/GeometryReaderSurfaceTests.swift).

[Layout realization](../Sources/SwiftTUIGraph/Resolve/LayoutDependentContent.swift)
rebuilds affected children and replays the enclosing operations in order.
Keep the replay free of effects such as reporting an issue or installing a
handler. Record the observer's input where the observer occurs, even when
several modifiers share one resolved node. A late child can change a host's
output under a different key, as when a title creates a toolbar item.

## Keep reads, reuse and drawing together

[Environment values](../Sources/SwiftTUIViews/Environment/Environment.swift)
feed the typed reuse snapshot and the style snapshot. An edit to
`\.terminalAppearance.tintColor` or a transform of `\.self` can change the
same appearance as a whole-value write. Reuse the heavy style storage only
when both immutable inputs, appearance and explicit theme, survive. Recompute
the lightweight fields on every edit. An explicit theme takes precedence over
the palette synthesized from appearance.

A retained subtree can skip a change to an eligible unread key. On re-entry,
repair its inherited values using writer provenance before evaluating a new
read. A nearer writer must still win. The host refreshes geometry, appearance,
capabilities and services for the frame. Focus and press are live inputs with
their own dependencies. Reapply the current inputs unless an author overrode
them. See [reader reuse](../Tests/SwiftTUIRuntimeTests/ReaderScopedEnvironmentReuseTests.swift)
and [portal snapshots](../Tests/SwiftTUIRuntimeTests/PresentationPortalForceQueueTests.swift).

A builder retains the declaring state owner. A pushed view reads the stack's
environment with its own dismissal and local edits. A sheet inherits at its
attachment, then the portal supplies live hosting and focus. Detached content
must dismiss its own presentation. Moving the render site cannot transfer
ownership of captured state.

## Prepare a scope before dispatch

[Submit scope](../Sources/SwiftTUIViews/Input/SubmitModifiers.swift) clears
inherited actions when blocking. Return runs the captured eligible chain
outermost first, once per author. If a handler replaces the editor, the next
submission targets the replacement. A [gesture attachment](../Sources/SwiftTUIViews/Gestures/GestureViewModifier.swift)
prepares the suppression chain for dynamic properties and reuse. It can only
install a recognizer once its route resolves. Masks control eligibility for
the attachment and strict descendants. Among competing ordinary taps of the
same count on one route the inner tap wins. A simultaneous tap can join it.
See [submit tests](../Tests/SwiftTUIRuntimeTests/TextInputSubmitTests.swift)
and [gesture tests](../Tests/SwiftTUIRuntimeTests/GestureViewModifierTests.swift).

## Who owns the 13 private preference keys?

| Keys | What the owner keeps and when it ends | Coverage |
| --- | --- | --- |
| [Toolbar items](../Sources/SwiftTUIViews/Commands/ToolbarItem.swift) and [palette commands](../Sources/SwiftTUIViews/Commands/PaletteCommandModifier.swift) | Each nearest host takes its own ordered list, even for a closed palette. Rebuild from mounted contributions. Collection gives no focus authority. | [Toolbar](../Tests/SwiftTUIRuntimeTests/ToolbarTests.swift) and [nested palettes](../Tests/SwiftTUIRuntimeTests/PaletteSheetAbsorptionTests.swift) |
| [Title](../Sources/SwiftTUIViews/NavigationViews/NavigationTitle.swift), [binding declarations, typed declarations and pop entries](../Sources/SwiftTUIViews/NavigationViews/NavigationDestinationPreferences.swift) | The nearest stack consumes titles and declarations. Only the visible title labels the region and leads the toolbar as a disabled item. Removing it restores the generic Navigation label. Pop entries carry ordered scopes until pop or teardown. | [Typed paths](../Tests/SwiftTUIRuntimeTests/TypedNavigationPathTests.swift) and [pop routing](../Tests/SwiftTUIRuntimeTests/FrameworkStressNavigationPresentationTests.swift) |
| [Menu usage](../Sources/SwiftTUIViews/Controls/MenuStyles.swift) | Union usage markers by identity. Each menu checks for its own content on each resolution. A neighboring menu cannot supply a missing marker. | [Menu styles](../Tests/SwiftTUIRuntimeTests/MenuStyleRuntimeTests.swift) |
| [Presentation declarations](../Sources/SwiftTUIViews/Presentation/PresentationCoordinator.swift) and [toast ordinals](../Sources/SwiftTUIViews/Presentation/ToastPresentation.swift) | The portal reconciles mounted declarations. Count attachments per source, including inactive ones, to distinguish chained toasts. Retire each departed attachment independently. | [Presentations](../Tests/SwiftTUIRuntimeTests/GeometryReaderPresentationTests.swift) and [toasts](../Tests/SwiftTUIRuntimeTests/FrameworkStressToastLifecycleTests.swift) |
| [Declared and active captured subview owners](../Sources/SwiftTUIViews/Resolution/CapturedSubviewRetention.swift) | Union each set separately. A declared owner without a host can retain persistent slots. Tasks, focus and routes require a live host. Removing the declaration ends retention. | [Captured content](../Tests/SwiftTUIRuntimeTests/CapturedSubviewStateTests.swift) |
| [Dormant tab refreshes](../Sources/SwiftTUIViews/TabViews/TabDormancy.swift) | Append one request per departing selection, including independently mounted nested controls. Capture final writes at completion. Only an accepted frame can update a matching owner, key and token. Inactive tabs stay lazy. | [Suspension and discard](../Tests/SwiftTUIRuntimeTests/DormantTabStateTests.swift) |
| [View diagnostics](../Sources/SwiftTUIViews/Resolution/RuntimeIssuePreferences.swift) | Keep each equal issue's first occurrence, even in the first batch. Return only new additions to reporting callers. Recompute when contributors disappear. | [Issue reporting](../Tests/SwiftTUIRuntimeTests/RuntimeIssueReportingTests.swift) |

After [two pushes](../Tests/SwiftTUIRuntimeTests/LateNavigationTests.swift)
an ordered preference above a [stack](../Sources/SwiftTUIViews/NavigationViews/NavigationStack.swift)
can contain `[root, 1, 2]`. Only 2 supplies the visible scene publisher,
toolbar, palette and input targets. Popping restores 1. Typed lookup takes
the first matching builder at the root-most level. For competing active
Boolean destinations the last wins and earlier bindings reset. A missing
typed builder leaves the path intact and withdraws the unresolvable detail.
A state binding with a live owner can outlast its declaring branch. Reattaching
the same binding ends that detached activation and clears the Boolean or item
when the frame is accepted. A plain getter and setter provide no stable owner
for detached retention. Environment dismissal follows a live presentation.
An Escape route expires on the next accepted frame, even when a replacement
binding has the same scope path.

The view issue list has one lifetime among several. The graph buffers reports
during evaluation, including from detached content. The imperative mailbox
can receive events between frames and recover undelivered reports after a
discard. Layout diagnostics describe a particular pass. The session tally
separately groups repeats by code, reason and view. Reducing a preference
cannot decide which frame or pass to accept.

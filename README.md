# SwiftTUI Core

Build SwiftTUI views, render frames and host scenes without adopting a command-line parser.
For an executable that uses `@main` with `import SwiftTUI`, start with the
[SwiftTUI launcher](https://github.com/SwiftTUI/swift-tui) instead. It supplies
`SwiftTUI`, `SwiftTUIArguments`, `SwiftTUICLI`, `SwiftTUIWebHostCLI` and `swifttui-dev`.

**macOS compatibility for this alpha**

Use Swift 6.4.3 on macOS 26 or 27. Starting with 1.0.0-alpha.3, string
identity checks compile into the client. This keeps the fast path for
shared text without requiring the macOS 27 Swift runtime. Apps built
with an earlier core alpha need to update their dependencies and rebuild.

## Install

The 1.0.0 alpha requires Swift 6.4. Pin this version exactly. Package boundaries
and APIs can change between alphas.

```swift
.package(url: "https://github.com/SwiftTUI/swift-tui-core.git", exact: "1.0.0-alpha.13")
```

Add the appropriate product to the target.

```swift
.product(name: "SwiftTUIViews", package: "swift-tui-core")
```

| Product | Purpose |
| --- | --- |
| `SwiftTUIViews` | Author reusable views and controls |
| `SwiftTUIRuntime` | Own scenes, rendering and the run loop |
| `SwiftTUIAnimatedImage` | Decode and display animated images |
| `SwiftTUIProfiling` | Measure frame performance |
| `SwiftTUIPTYPrimitives` | Host a child process on a pseudo-terminal |
| `SwiftTUIWASI` | Run a scene in WebAssembly |
| `SwiftTUIWebHost` | Serve a browser session with bundled assets |
| `SwiftTUITestSupport` | Drive rendering and virtual time in tests |

`SwiftTUITerminalHost` connects the launcher to terminal sessions. Its Launch SPI
is for the launcher. For application startup, launcher `1.0.0-alpha.12`
selects Core `1.0.0-alpha.13` automatically.
The runtime depends on Swift Collections 1.7.5. The library graph has no dependency on
Swift Argument Parser.

The [authoring macros](docs/PUBLIC-API.md#authoring-macros) are optional.
The default build uses the `State` property wrapper and skips SwiftSyntax.
Enable the `Macros` package trait for `@Entry`, `@Animatable`,
`@AnimatableIgnored` and deferred private `@State` initializers.

Use `.terminalPlacement(.inline(rows: 3))` on the primary `WindowGroup` for a
prompt at the shell cursor, or `.bottom(rows: 6)` for the physical bottom.
See [terminal placement](docs/HOSTS-AND-PLATFORMS.md#terminal-placement)
for resize behavior, scrollback and terminal requirements.

## Development

Run `swift build` and `swift test --no-parallel` from this directory.
The repository gate uses `bun install --frozen-lockfile` and `bun run test`.
See the [architecture](docs/ARCHITECTURE.md), [API inventory](docs/PUBLIC_API_BASELINE.md)
and [license](LICENSE). Vendored components retain their notices under `Vendor/`.

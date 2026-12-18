# SwiftTUI Core

Build SwiftTUI views, render frames and host scenes without adopting a command-line parser.
For an executable that uses `@main` with `import SwiftTUI`, start with the
[SwiftTUI launcher](https://github.com/SwiftTUI/swift-tui) instead. It supplies
`SwiftTUI`, `SwiftTUIArguments`, `SwiftTUICLI`, `SwiftTUIWebHostCLI` and `swifttui-dev`.

**macOS compatibility for this alpha**

Use macOS 27 with Swift 6.4.3. On macOS 26 the system Swift runtime can
fail to load the app or its tests because it lacks
the Swift standard library method String.isTriviallyIdentical(to:). The package deployment target alone
does not guarantee that this alpha runs on an older system.

## Install

The 1.0.0 alpha requires Swift 6.4. Pin this version exactly. Package boundaries
and APIs can change between alphas.

```swift
.package(url: "https://github.com/SwiftTUI/swift-tui-core.git", exact: "1.0.0-alpha.2")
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
is for the launcher 1.0.0-alpha.1. Use the launcher products for application startup.
The runtime depends on Swift Collections 1.7.5. The library graph has no dependency on
Swift Argument Parser.

## Development

Run `swift build` and `swift test --no-parallel` from this directory.
The repository gate uses `bun install --frozen-lockfile` and `bun run test`.
See the [architecture](docs/ARCHITECTURE.md), [API inventory](docs/PUBLIC_API_BASELINE.md)
and [license](LICENSE). Vendored components retain their notices under `Vendor/`.

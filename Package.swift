// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import CompilerPluginSupport
import Foundation
import PackageDescription

let explicitPlatforms = ProcessInfo.processInfo.environment["DISABLE_EXPLICIT_PLATFORMS"] != "1"

// Warnings-as-errors is opt-in (`SWIFTTUI_WARNINGS_AS_ERRORS=1`), not
// unconditional, and the reason is that `.treatAllWarnings(as: .error)` leaks
// into other people's builds.
//
// SE-0480 specifies that warning-control settings are stripped for targets a
// package consumes as a dependency. Two holes make that unsafe to lean on:
//
//   * The stripping does not cover `path:` dependencies, which SwiftPM treats
//     as local rather than remote. Verified on Swift 6.3.1: a consumer with a
//     `path:` dependency inherits `-warnings-as-errors` and fails on the
//     dependency's warnings. `path:` is exactly how this repo's coordination
//     overlay consumes swift-tui, and how Xcode's "Add Local Package…" does.
//     Unconditionally, every swift-tui warning would become a hard build
//     failure in those builds, for code the consumer cannot edit.
//   * Even for tagged dependencies the stripping has shipped broken: the
//     substituted `-suppress-warnings` collided with `-warnings-as-errors` as
//     `error: conflicting options '-warnings-as-errors' and
//     '-suppress-warnings'` (swiftlang/swift-package-manager#9517, reported
//     against Swift 6.3.0 and fixed only in March 2026 snapshots). Consumers
//     on a slightly older toolchain than ours would not build at all.
//
// Gating on an environment variable keeps the policy where it belongs: on for
// the repo gate (Scripts/test_all.sh) and CI, off for every consumer and for a
// plain `swift build`. New warnings fail the gate; nobody downstream inherits
// the policy, and a future toolchain's new diagnostics cannot break consumers.
let warningsAsErrors = ProcessInfo.processInfo.environment["SWIFTTUI_WARNINGS_AS_ERRORS"] == "1"

let warningSwiftSettings: [PackageDescription.SwiftSetting] =
  warningsAsErrors ? [.treatAllWarnings(as: .error)] : []

let warningCSettings: [PackageDescription.CSetting] =
  warningsAsErrors ? [.treatAllWarnings(as: .error)] : []

// The Release Soundness Lane compiles SwiftTUIRuntimeTests per file, in batches,
// rather than as one whole module (`SWIFTTUI_RELEASE_TESTS_PER_FILE=1`, set
// by Scripts/release_soundness_lane.sh; STUI-1539).
//
// A release build type-checks a whole module in ONE compiler process, and the
// Swift 6.4.0 compiler re-sorts its source-buffer table after every macro
// expansion (`SourceManager::findBufferContainingLocInternal`), so that
// process's type-checking time grows with the square of the module's macro
// uses. SwiftTUIRuntimeTests holds about 26,000 `#expect`/`#require` uses. Its one
// process took 28 to 46 minutes on the hosted runner when it finished, and
// the kernel killed it for memory in three of the ten release builds of 14
// and 15 November 2026; reproduced, it held 14.6 GiB when a 15 GiB container
// killed it. Per file, no process sees more than one batch's expansions, and
// the whole bundle builds inside 5.0 GiB. The framework targets keep their
// whole-module release build: the lane observes THEIR release-only arms, and
// the test module's cross-file optimization was never part of what it
// measures.
//
// Opt-in because Swift Build, the default build system, plans a release
// target as whole-module from its own setting and fails the target when a
// flag contradicts that. The flag is usable only with `--build-system
// native`, which the lane passes; a plain `swift build -c release
// --build-tests` is unaffected.
// swift-tui-org/docs/swift-tui/KNOWN-TEST-FLAKES.md entry 26 has the record.
let releaseTestsPerFile =
  ProcessInfo.processInfo.environment["SWIFTTUI_RELEASE_TESTS_PER_FILE"] == "1"

let perFileReleaseSwiftSettings: [PackageDescription.SwiftSetting] =
  releaseTestsPerFile
  ? [
    .unsafeFlags(
      ["-no-whole-module-optimization", "-enable-batch-mode"], .when(configuration: .release))
  ] : []

let packagePlatforms: [SupportedPlatform]? = {
  if !explicitPlatforms {
    return nil
  }

  return [
    .macOS(.v15),
    .iOS(.v18),
  ]
}()

let packageDependencies: [Package.Dependency] = [
  .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
  .package(
    url: "https://github.com/swiftlang/swift-docc-plugin.git",
    from: "1.5.0"
  ),
  .package(
    url: "https://github.com/apple/swift-collections.git",
    // 1.7.6 through 1.7.8 trap on empty Deque initialization
    // in _swift_stdlib_immortalize on the Swift 6.4.3 WASI SDK.
    "1.7.5"..<"1.7.6"
  ),
]

let swiftTUIRuntimeDependencies: [Target.Dependency] = [
  .product(name: "DequeModule", package: "swift-collections"),
  "SwiftTUICore",
  "SwiftTUIViews",
  "SwiftTUIPlatformIO",
  "SwiftTUIVendorGIF",
  "SwiftTUIVendorJPEG",
  "SwiftTUIVendorPNG",
]

let swiftTUITestDependencies: [Target.Dependency] = [
  "SwiftTUIRuntime",
  "SwiftTUIProfiling",
  "SwiftTUICore",
  "SwiftTUIViews",
  "SwiftTUITestSupport",
  "SwiftTUIAnimatedImage",
  "SwiftTUIVendorFiglet",
  "SwiftTUIVendorFigletEmbeddedFonts",
  "SwiftTUIVendorJPEG",
  "SwiftTUIVendorPNG",
]

func swiftSettings(_ settings: PackageDescription.SwiftSetting...) -> [PackageDescription
  .SwiftSetting]
{
  [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .defaultIsolation(.none),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("ImmutableWeakCaptures"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  ] + warningSwiftSettings + settings
}

let packageProducts: [Product] = [
  .library(name: "SwiftTUIViews", targets: ["SwiftTUIViews"]),
  .library(name: "SwiftTUIRuntime", targets: ["SwiftTUIRuntime"]),
  .library(name: "SwiftTUIProfiling", targets: ["SwiftTUIProfiling"]),
  .library(name: "SwiftTUIAnimatedImage", targets: ["SwiftTUIAnimatedImage"]),
  .library(name: "SwiftTUIPTYPrimitives", targets: ["SwiftTUIPTYPrimitives"]),
  .library(name: "SwiftTUIWASI", targets: ["SwiftTUIWASI"]),
  .library(name: "SwiftTUIWebHost", targets: ["SwiftTUIWebHost"]),
  .library(name: "SwiftTUITestSupport", targets: ["SwiftTUITestSupport"]),
  .library(name: "SwiftTUITerminalHost", targets: ["SwiftTUITerminalHost"]),
]

let package = Package(
  name: "swift-tui-core",
  platforms: packagePlatforms,
  products: packageProducts,
  traits: [
    .trait(
      name: "Macros",
      description: "Enable the SwiftSyntax plug-in for @Entry, @State and @Animatable."
    )
  ],
  dependencies: packageDependencies,
  targets: [
    .macro(
      name: "SwiftTUIMacros",
      // SwiftPM also builds this target directly when building the whole package.
      // Condition every product edge so default builds can skip resolution too.
      dependencies: [
        "SwiftCompilerPlugin", "SwiftSyntax", "SwiftSyntaxBuilder", "SwiftSyntaxMacros",
      ]
      .map { .product(name: $0, package: "swift-syntax", condition: .when(traits: ["Macros"])) },
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIPrimitives",
      dependencies: [
        "SwiftTUIPlatformIO"
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIGraph",
      dependencies: [
        "SwiftTUIPrimitives"
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUICore",
      dependencies: [
        "SwiftTUIPrimitives",
        "SwiftTUIGraph",
        .product(name: "DequeModule", package: "swift-collections"),
        "SwiftTUIVendorFiglet",
        "SwiftTUIVendorFigletEmbeddedFonts",
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIViews",
      dependencies: [
        "SwiftTUICore",
        .target(name: "SwiftTUIMacros", condition: .when(traits: ["Macros"])),
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIAnimatedImage",
      dependencies: [
        "SwiftTUICore",
        "SwiftTUIViews",
        "SwiftTUIVendorGIF",
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIRuntime",
      dependencies: swiftTUIRuntimeDependencies,
      path: "Sources/SwiftTUIRuntime",
      resources: [],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIProfiling",
      dependencies: [
        "SwiftTUICore",
        "SwiftTUIRuntime",
      ],
      path: "Sources/SwiftTUIProfiling",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIPTYCPrimitives",
      path: "Platforms/Embedding/Sources/SwiftTUIPTYCPrimitives",
      cSettings: warningCSettings
    ),
    .target(
      name: "SwiftTUIPTYPrimitives",
      dependencies: [
        "SwiftTUICore",
        "SwiftTUIPlatformIO",
        .target(
          name: "SwiftTUIPTYCPrimitives",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
      ],
      path: "Platforms/Embedding/Sources/SwiftTUIPTYPrimitives",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIPlatformIO",
      path: "Sources/SwiftTUIPlatformIO",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUITerminalCrashSupport",
      path: "Platforms/CLI/Sources/SwiftTUITerminalCrashSupport",
      cSettings: warningCSettings
    ),
    .target(
      name: "SwiftTUICLIAttach",
      dependencies: [
        "SwiftTUIPlatformIO",
        "SwiftTUIPrimitives",
        .target(
          name: "SwiftTUIPTYPrimitives",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
        .target(
          name: "SwiftTUIVendorUnixSignals",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
      ],
      path: "Platforms/CLI/Sources/SwiftTUICLIAttach",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIWASIHostWireBridge",
      dependencies: [
        "SwiftTUIRuntime"
      ],
      path: "Platforms/WASI/Sources/WASIHostWireBridge",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIWASI",
      dependencies: [
        "SwiftTUIRuntime",
        "SwiftTUIWASIHostWireBridge",
      ],
      path: "Platforms/WASI/Sources/SwiftTUIWASI",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIWebHost",
      dependencies: [
        "SwiftTUIPlatformIO",
        "SwiftTUIRuntime",
        "SwiftTUIWASIHostWireBridge",
        .target(name: "SwiftTUIWebHostEmbedded", condition: .when(platforms: [.linux])),
        .target(
          name: "SwiftTUIWebHostBundle",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .windows])),
      ],
      path: "Platforms/WebHost/Sources/SwiftTUIWebHost",
      exclude: ["Resources"],
      swiftSettings: swiftSettings(),
      linkerSettings: [
        .linkedLibrary("Ws2_32", .when(platforms: [.windows])),
        .linkedLibrary("Shell32", .when(platforms: [.windows])),
      ]
    ),
    // Both targets own the same source assets. The destination selects exactly one accessor.
    .target(
      name: "SwiftTUIWebHostEmbedded",
      path: "Platforms/WebHost/Sources/SwiftTUIWebHost/Resources",
      exclude: ["BrowserBundle.swift"],
      sources: ["EmbeddedBrowser.swift"],
      resources: [.embedInCode("browser")],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIWebHostBundle",
      path: "Platforms/WebHost/Sources/SwiftTUIWebHost/Resources",
      exclude: ["EmbeddedBrowser.swift"],
      sources: ["BrowserBundle.swift"],
      resources: [.copy("browser")],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUITestSupport",
      dependencies: [
        // Lets the shared poll-free harness (recording surface + keep-open
        // input readers) drive a real RunLoop via the public/@_spi(Testing)
        // runtime surface instead of each test target re-declaring private
        // doubles. Runtime transitively pulls Core+Views; Core is named
        // directly for its public IR types (RasterSurface, CellSize, KeyPress…).
        // RunLoopTestHarness also reaches the run loop's package-level seams
        // (the frame clock and the synchronous frame driver), which is why
        // it lives in this package and not in a package of its own.
        "SwiftTUICore",
        "SwiftTUIRuntime",
      ],
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorUnixSignals",
      dependencies: [
        "SwiftTUITerminalCrashSupport",
        "SwiftTUIPlatformIO",
      ],
      path: "Vendor/UnixSignals/Sources/UnixSignals",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorFiglet",
      path: "Vendor/swift-figlet/Sources/SwiftFiglet",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorFigletEmbeddedFonts",
      dependencies: ["SwiftTUIVendorFiglet"],
      path: "Vendor/swift-figlet/Sources/EmbeddedFonts",
      swiftSettings: swiftSettings()
    ),
    .executableTarget(
      name: "SwiftTUIVendorFigletCLI",
      dependencies: ["SwiftTUIVendorFiglet", "SwiftTUIVendorFigletEmbeddedFonts"],
      path: "Vendor/swift-figlet/Sources/figlet",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorGIF",
      path: "Vendor/swift-gif/Sources/GIF",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorJPEG",
      path: "Vendor/swift-jpeg/Sources/JPEG",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUIVendorPNG",
      path: "Vendor/swift-png/Sources/PNG",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      // The reconciliation-engine unit suites (F108): depends on
      // SwiftTUIGraph ONLY, so the engine's tests build and run without the
      // render stack — the compiler-enforced proof that the Phase 2b
      // boundary holds. Graph tests that need render types belong in
      // SwiftTUICoreTests (e.g. RetainedFrameStructuralIndexTests).
      name: "SwiftTUIGraphTests",
      dependencies: [
        "SwiftTUIGraph"
      ],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUICoreTests",
      dependencies: [
        "SwiftTUICore",
        // A few Core suites still exercise graph-engine internals alongside
        // render types (RetainedFrameStructuralIndexTests, the legacy
        // source-parsing suites); depend on the module so
        // `@testable import SwiftTUIGraph` stays available. Engine-only
        // suites live in SwiftTUIGraphTests.
        "SwiftTUIGraph",
      ],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIViewsTests",
      dependencies: [
        "SwiftTUICore",
        "SwiftTUIViews",
      ],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIProfilingTests",
      dependencies: [
        "SwiftTUIProfiling",
        "SwiftTUIRuntime",
        "SwiftTUICore",
      ],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIRuntimeTests",
      dependencies: swiftTUITestDependencies,
      exclude: [
        "Accessibility/README.md",
        "Fixtures",
      ],
      swiftSettings: swiftSettings() + perFileReleaseSwiftSettings,
      linkerSettings: [
        // Debug reload images resolve against the test executable's sole
        // framework copy, just like swifttui-dev's initial application link.
        .unsafeFlags(
          ["-Xlinker", "--export-dynamic"], .when(platforms: [.linux], configuration: .debug))
      ]
    ),
    .testTarget(
      name: "SwiftTUIPTYPrimitivesTests",
      dependencies: [
        "SwiftTUIRuntime",
        "SwiftTUITestSupport",
        .target(
          name: "SwiftTUIPTYPrimitives",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
      ],
      path: "Platforms/Embedding/Tests/SwiftTUIPTYPrimitivesTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIWASIHostWireBridgeTests",
      dependencies: [
        "SwiftTUIRuntime",
        "SwiftTUITestSupport",
        "SwiftTUIWASIHostWireBridge",
      ],
      path: "Platforms/WASI/Tests/WASIHostWireBridgeTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIWASITests",
      dependencies: [
        "SwiftTUIRuntime",
        "SwiftTUIWASI",
      ],
      path: "Platforms/WASI/Tests/SwiftTUIWASITests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIWebHostTests",
      dependencies: [
        "SwiftTUIRuntime",
        "SwiftTUIWASIHostWireBridge",
        "SwiftTUITerminalHost",
        "SwiftTUIWebHost",
        "SwiftTUITestSupport",
      ],
      path: "Platforms/WebHost/Tests/SwiftTUIWebHostTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIAnimatedImageTests",
      dependencies: [
        "SwiftTUIAnimatedImage",
        "SwiftTUIRuntime",
        "SwiftTUITestSupport",
      ],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIVendorUnixSignalsTests",
      dependencies: [
        .target(
          name: "SwiftTUIVendorUnixSignals",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        )
      ],
      path: "Vendor/UnixSignals/Tests/UnixSignalsTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIVendorFigletTests",
      dependencies: ["SwiftTUIVendorFiglet", "SwiftTUIVendorFigletEmbeddedFonts"],
      path: "Vendor/swift-figlet/Tests/SwiftFigletTests",
      exclude: ["Fixtures"],
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIVendorGIFTests",
      dependencies: ["SwiftTUIVendorGIF"],
      path: "Vendor/swift-gif/Sources/GIFTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIVendorJPEGTests",
      dependencies: ["SwiftTUIVendorJPEG"],
      path: "Vendor/swift-jpeg/Sources/JPEGTests",
      swiftSettings: swiftSettings()
    ),
    .testTarget(
      name: "SwiftTUIVendorPNGTests",
      dependencies: ["SwiftTUIVendorPNG"],
      path: "Vendor/swift-png/Sources/PNGTests",
      swiftSettings: swiftSettings()
    ),
    .target(
      name: "SwiftTUITerminalHost",
      dependencies: [
        "SwiftTUIRuntime",
        .target(
          name: "SwiftTUITerminalCrashSupport",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux, .windows])
        ),
        .target(
          name: "SwiftTUICLIAttach",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
        .target(
          name: "SwiftTUIVendorUnixSignals",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
      ],
      path: "Platforms/CLI/Sources/SwiftTUITerminalHost",
      swiftSettings: swiftSettings(),
      linkerSettings: [.linkedLibrary("Advapi32", .when(platforms: [.windows]))]
    ),
    .testTarget(
      name: "SwiftTUITerminalHostTests",
      dependencies: [
        "SwiftTUITerminalHost",
        "SwiftTUITestSupport",
        // POSIX-only edges stay conditional: an unconditional test edge
        // builds the (whole-file-guarded) module EMPTY on Windows, and the
        // stale swiftmodule flips every `canImport` gate on it — the Stage 5
        // build-history trap, measured live at Stage 6 item 3.
        .target(
          name: "SwiftTUICLIAttach",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
        .target(
          name: "SwiftTUIPlatformIO",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
        .target(
          name: "SwiftTUIPTYPrimitives",
          condition: .when(platforms: [.macOS, .macCatalyst, .iOS, .linux])
        ),
      ],
      path: "Platforms/CLI/Tests/SwiftTUITerminalHostTests",
      swiftSettings: swiftSettings()
    ),
  ]
)

#!/usr/bin/env bash
# Build external packages using only each supported product dependency.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"
scratch_root="${repo_root}/.build/public-import-consumers"
mkdir -p "${scratch_root}"
# STUI-1107: a Swift 6.4 skipped-job reporter stall cleared with fresh state.
# Each invocation proves the import contract from fresh consumer state, including
# when two gates share a checkout. Keep failed state for compiler diagnosis.
scratch="$(mktemp -d "${scratch_root}/run.XXXXXX")"
cleanup() {
  result=$?
  if [ "$result" -eq 0 ]; then
    rm -rf "${scratch}"
  else
    echo "[check_public_import_consumers] Failed consumer state retained: ${scratch}" >&2
  fi
  exit "$result"
}
trap cleanup EXIT
echo "[check_public_import_consumers] Fresh consumer state: ${scratch}"

for product in SwiftTUIViews SwiftTUIRuntime; do
  consumer="${scratch}/${product}"
  mkdir -p "${consumer}/Sources/Consumer"
  # JSON string quoting also handles spaces/backslashes in the local package path.
  # Exercise the opt-in API through Views and the full default graph through Runtime.
  bun -e '
    const [root, product, consumer] = process.argv.slice(1);
    const traits = product === "SwiftTUIViews" ? ", traits: [\"Macros\"]" : "";
    await Bun.write(`${consumer}/Package.swift`, `// swift-tools-version: 6.4
import PackageDescription
let package = Package(
  name: "ImportConsumer",
  platforms: [.macOS(.v15), .iOS(.v18)],
  dependencies: [.package(name: "swift-tui-core", path: ${JSON.stringify(root)}${traits})],
  targets: [.executableTarget(
    name: "Consumer",
    dependencies: [.product(name: ${JSON.stringify(product)}, package: "swift-tui-core")],
    swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("InternalImportsByDefault"), .enableUpcomingFeature("MemberImportVisibility")]
  )]
)
`);
  ' "${repo_root}" "${product}" "${consumer}"
  cp "${repo_root}/Scripts/data/public-import-consumers/${product}.swift" \
    "${consumer}/Sources/Consumer/Consumer.swift"
  echo "[check_public_import_consumers] Building ${product}-only consumer"
  # Separate scratch directories prevent unrelated products from making an
  # accidental import succeed. Never inherit the producer's package identity.
  swiftly run swift build --package-path "${consumer}" --jobs "${SWIFTTUI_PUBLIC_API_SWIFT_JOBS:-4}"
  # A successful link does not prove the system Swift runtime can load the binary.
  echo "[check_public_import_consumers] Running ${product}-only consumer"
  "${consumer}/.build/debug/Consumer"
  # SwiftPM can resolve an unused dependency without compiling its module.
  bun -e '
    const lock = await Bun.file(process.argv[1]).json();
    if (lock.pins.some(pin => ["swift-async-algorithms", "swift-argument-parser", "swift-tui"].includes(pin.identity))) {
      throw new Error("Unexpected launcher, parser or async algorithms dependency in " + process.argv[1]);
    }
    if (process.argv[2] === "SwiftTUIRuntime" && lock.pins.some(pin => pin.identity === "swift-syntax")) {
      throw new Error("Default consumer unexpectedly resolved swift-syntax");
    }
  ' "${consumer}/Package.resolved" "${product}"
done
echo "[check_public_import_consumers] ok"

#!/usr/bin/env bash
# Exercise the production comparison at the package floor. Never put the
# macOS 27 reference implementation in a binary intended to run on macOS 26.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/string-identity.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
flags=(-O -swift-version 6 -warnings-as-errors -parse-as-library -package-name StringIdentity
  -target "$(uname -m)-apple-macosx15.0"
  Sources/SwiftTUICore/Content/StringIdentity.swift Scripts/data/StringIdentityBenchmark.swift)

check_imports() {
  nm -um "$1" > "$scratch/imports"
  if grep -F '_$sSS20isTriviallyIdentical2toSbSS_tF' "$scratch/imports"; then
    echo "Unexpected macOS 27 String import in $1" >&2
    exit 1
  fi
}

if [[ $# -gt 0 ]]; then
  # Swift Build produces one bundle per suite, the native driver just one.
  shopt -s nullglob
  tests=()
  for binary in "$1"/*.xctest/Contents/MacOS/*; do
    if [[ -f "$binary" ]]; then tests+=("$binary"); fi
  done
  if [[ -z "${tests[0]:-}" ]]; then
    echo "No test bundles under $1" >&2
    exit 1
  fi
  for binary in "${tests[@]}"; do check_imports "$binary"; done
  echo "Verified String imports in ${#tests[@]} test binaries"
fi

swiftly run swiftc "${flags[@]}" -o "$scratch/check"
check_imports "$scratch/check"
if (( $(sw_vers -productVersion | cut -d. -f1) >= 27 )); then
  swiftly run swiftc "${flags[@]}" -D NATIVE_REFERENCE -o "$scratch/compare"
  "$scratch/compare"
else
  "$scratch/check"
fi

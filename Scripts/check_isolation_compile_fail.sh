#!/usr/bin/env bash
# Compile-fail harness for caller-chosen session isolation.
#
# Compiles every Tests/IsolationCompileFail/*.swift fixture against the built
# SwiftTUIRuntime module and checks the outcome declared in its header:
#
#   // ISOLATION: MainActor | nonisolated   default isolation for the fixture
#   // EXPECT-ERROR: <substring>            must fail; output must contain it
#   // EXPECT-COMPILES                      must compile (positive control)
#
# Fixtures are compiled to SIL (`-emit-sil`), not just type-checked: region
# isolation ("sending ... risks causing data races") is diagnosed on SIL, so
# `-typecheck` silently accepts those cases.
#
# Modes:
#   (default)   EXPECT-AFTER fixtures are informational: a mismatch prints
#               "PENDING" and does not fail the run; a match prints
#               "PASS (already holds)".
#   --strict    EXPECT-AFTER fixtures must match too.
#   -v          print compiler diagnostics for every fixture.
#
# Usage: Scripts/check_isolation_compile_fail.sh [--strict] [-v] [name-filter]
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

strict=0
verbose=0
filter=""
for arg in "$@"; do
  case "$arg" in
    --strict) strict=1 ;;
    -v) verbose=1 ;;
    *) filter="$arg" ;;
  esac
done

export SWIFTTUI_WARNINGS_AS_ERRORS="${SWIFTTUI_WARNINGS_AS_ERRORS:-1}"
export DISABLE_EXPLICIT_PLATFORMS="${DISABLE_EXPLICIT_PLATFORMS:-1}"

swiftly run swift build --target SwiftTUIRuntime -j "${JOBS:-8}" >/dev/null
bin_path="$(swiftly run swift build --show-bin-path)"

features=(
  -enable-upcoming-feature ExistentialAny
  -enable-upcoming-feature ImmutableWeakCaptures
  -enable-upcoming-feature InternalImportsByDefault
  -enable-upcoming-feature MemberImportVisibility
  -enable-upcoming-feature NonisolatedNonsendingByDefault
)

# C-language dependency modules (PTY primitives, ...) are found through the
# modulemaps SwiftPM generates for them.
cmodule_flags=()
for map in "$bin_path"/../../Intermediates.noindex/GeneratedModuleMaps-*/SwiftTUIPTYCPrimitives.modulemap \
  "$bin_path"/../../Intermediates.noindex/GeneratedModuleMaps-*/CEntryPointImageLocator.modulemap; do
  [[ -f "$map" ]] && cmodule_flags+=(-Xcc "-fmodule-map-file=$map")
done

pass=0
fail=0
pending=0
for file in Tests/IsolationCompileFail/*.swift; do
  name="$(basename "$file" .swift)"
  if [[ -n "$filter" && "$name" != *"$filter"* ]]; then
    continue
  fi

  isolation="$(sed -n 's|^// ISOLATION: *||p' "$file" | head -1)"
  case "$isolation" in
    MainActor | nonisolated) isolation_flag=(-default-isolation "$isolation") ;;
    *)
      echo "FAIL $name: missing or bad // ISOLATION: header"
      fail=$((fail + 1))
      continue
      ;;
  esac
  expect_error="$(sed -n 's|^// EXPECT-ERROR: *||p' "$file" | head -1)"
  expect_after="$(sed -n 's|^// EXPECT-AFTER: *||p' "$file" | head -1)"
  expect_compiles=0
  if grep -q '^// EXPECT-COMPILES' "$file"; then
    expect_compiles=1
  fi

  set +e
  output="$(swiftly run swiftc -emit-sil -o /dev/null -parse-as-library \
    -swift-version 6 "${isolation_flag[@]}" "${features[@]}" \
    -I "$bin_path" "${cmodule_flags[@]}" -module-name "Case_${name}" "$file" 2>&1)"
  status=$?
  set -e

  ok=0
  if [[ $expect_compiles -eq 1 ]]; then
    [[ $status -eq 0 ]] && ok=1
  elif [[ -n "$expect_error" ]]; then
    [[ $status -ne 0 ]] && printf '%s\n' "$output" | grep -E '^[^ |].*: error: ' | grep -qF -- "$expect_error" && ok=1
  fi

  if [[ $expect_compiles -eq 1 ]]; then
    want="compiles"
  else
    want="rejected: \"$expect_error\""
  fi

  if [[ $ok -eq 1 ]]; then
    pass=$((pass + 1))
    echo "PASS $name ($want${expect_after:+; already holds before $expect_after})"
  elif [[ -n "$expect_after" && $strict -eq 0 ]]; then
    pending=$((pending + 1))
    echo "PENDING $name (holds after $expect_after; $want)"
  else
    fail=$((fail + 1))
    echo "FAIL $name (exit $status; $want)"
    printf '%s\n' "$output" | grep -E '^[^ |].*: error: ' | sort -u | sed 's/^/    /' || true
  fi
  if [[ $verbose -eq 1 ]]; then
    { printf '%s\n' "$output" | grep -E '^[^ |].*: (error|warning|note): ' || true; } \
      | sed "s|$PWD/||; s/^/    | /" | sort -u
  fi
done

echo
echo "isolation compile-fail checks: $pass passed, $pending pending, $fail failed"
[[ $fail -eq 0 ]]

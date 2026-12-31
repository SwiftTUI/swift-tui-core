#!/usr/bin/env sh
# Counts concurrency escape hatches and isolation annotations per module.
#
# Usage: Scripts/count_concurrency_escape_hatches.sh [--json] [--include-platforms]
#
# A module is each directory under Sources/ (Sources/Vendor excluded). With
# --include-platforms, each Platforms/<platform>/Sources/<module> directory is
# also counted as a module. Whole-line `//` comments (including `///` doc
# comments) are ignored; trailing comments and string literals are not.
# Counts are lexical (ripgrep), so treat them as a ratchet signal, not as a
# compiler-accurate census.
#
# Default output is a human-readable table. --json emits one JSON object:
#   {"schema":1,"scope":"sources"|"sources+platforms","metrics":[...],
#    "modules":{"<module>":{"<metric>":n,...},...},
#    "totals":{"<metric>":n,...},"files":{"<metric>":n,...}}
# where "files" is the number of files with at least one match.

set -eu

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
cd "$repo_root"

format=table
include_platforms=0
for arg in "$@"; do
  case "$arg" in
    --json) format=json ;;
    --include-platforms) include_platforms=1 ;;
    -h | --help)
      sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

command -v rg >/dev/null 2>&1 || {
  echo "error: ripgrep (rg) is required" >&2
  exit 1
}

work=$(mktemp -d "${TMPDIR:-/tmp}/swifttui-escape-hatches.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
corpus="$work/corpus"
mkdir -p "$corpus"

# Module directories, one per line: "<module name> <path>".
{
  for dir in Sources/*/; do
    dir=${dir%/}
    name=${dir##*/}
    [ "$name" = Vendor ] && continue
    [ -d "$dir" ] && printf '%s %s\n' "$name" "$dir"
  done
  if [ "$include_platforms" -eq 1 ]; then
    for dir in Platforms/*/Sources/*/; do
      dir=${dir%/}
      [ -d "$dir" ] && printf '%s %s\n' "${dir##*/}" "$dir"
    done
  fi
} | LC_ALL=C sort > "$work/modules.txt"

# Build a comment-stripped copy of every module under $corpus/<module>/.
while read -r name dir; do
  mkdir -p "$corpus/$name"
  (cd "$dir" && find . -type d \( -name .build -o -name .swiftpm \) -prune -o -type d -print) \
    | (cd "$corpus/$name" && xargs mkdir -p)
  find "$dir" \( -name .build -o -name .swiftpm \) -prune -o -type f -name '*.swift' -print \
    | LC_ALL=C sort \
    | awk -v src="$dir/" -v dst="$corpus/$name/" '
        {
          out = dst substr($0, length(src) + 1)
          while ((getline line < $0) > 0) {
            if (line ~ /^[ \t]*\/\//) print "" > out
            else print line > out
          }
          close($0)
          close(out)
        }'
done < "$work/modules.txt"

# metric key <TAB> table header <TAB> ripgrep regex
cat > "$work/metrics.tsv" <<'EOF'
main_actor	MainActor	@MainActor\b
main_actor_closure_types	MA-closure	@MainActor(\s+@\w+(\([\w ]*\))?)*\s+\(
with_checked_main_actor_access	wCMAA	\bwithCheckedMainActorAccess\b
main_actor_confined_content	MAConfined	\.confine\(
assume_isolated	assumeIso	\bassumeIsolated\b
nonisolated	nonisol	\bnonisolated(\s|$)
nonisolated_nonsending	nonsending	\bnonisolated\(nonsending\)
preconcurrency	precon	@preconcurrency\b
unstructured_tasks	Task	\bTask(<[^>]*>)?(\.(detached|immediate))?\s*[({]
dispatch	Dispatch	\bDispatch(Queue|Source|Semaphore|Group|Time|WallTime|WorkItem|QoS|Data|IO|SpecialPredicate)\w*|\bimport\s+Dispatch\b
unsafe_expressions	unsafe	(^|[^@\w.])unsafe\s+[\w&(\[.]
sendable_attribute	@Sendable	@Sendable\b
mutable_statics	mutStatic	-
EOF

: > "$work/counts.txt" # module <TAB> metric <TAB> count
: > "$work/files.txt"  # metric <TAB> files-with-matches

while IFS='	' read -r key _header regex; do
  if [ "$key" = mutable_statics ]; then
    # Stored `static var` declarations: no `{` on the line, or an initializer
    # `=` before the first `{`. @TaskLocal statics are task-scoped, not shared.
    (cd "$corpus" && rg --no-config --with-filename --no-line-number --no-heading \
      --glob '*.swift' --sort path -e '\bstatic\s+var\s' . || true) \
      | awk -v key="$key" '
          {
            sep = index($0, ":")
            path = substr($0, 1, sep - 1)
            line = substr($0, sep + 1)
            if (line ~ /@TaskLocal/) next
            rest = line
            sub(/.*static[ \t]+var[ \t]+/, "", rest)
            brace = index(rest, "{")
            eq = index(rest, "=")
            if (brace == 0 || (eq > 0 && eq < brace)) {
              sub(/^\.\//, "", path)
              split(path, parts, "/")
              counts[parts[1]]++
              files[path] = 1
            }
          }
          END {
            for (m in counts) printf "%s\t%s\t%d\n", m, key, counts[m] >> "'"$work/counts.txt"'"
            n = 0
            for (f in files) n++
            printf "%s\t%d\n", key, n >> "'"$work/files.txt"'"
          }'
    continue
  fi
  (cd "$corpus" && rg --no-config --count-matches --with-filename --no-heading \
    --glob '*.swift' --sort path -e "$regex" . || true) \
    | awk -v key="$key" '
        {
          sep = 0
          for (i = length($0); i > 0; i--) if (substr($0, i, 1) == ":") { sep = i; break }
          path = substr($0, 1, sep - 1)
          sub(/^\.\//, "", path)
          split(path, parts, "/")
          counts[parts[1]] += substr($0, sep + 1)
          if (substr($0, sep + 1) + 0 > 0) n++
        }
        END {
          for (m in counts) printf "%s\t%s\t%d\n", m, key, counts[m] >> "'"$work/counts.txt"'"
          printf "%s\t%d\n", key, n + 0 >> "'"$work/files.txt"'"
        }'
done < "$work/metrics.tsv"

awk -v format="$format" -v include_platforms="$include_platforms" '
  FILENAME == ARGV[1] { modules[++nmod] = $1; next }
  FILENAME == ARGV[2] { keys[++nkey] = $1; headers[nkey] = $2; next }
  FILENAME == ARGV[3] { count[$1 SUBSEP $2] = $3; total[$2] += $3; next }
  FILENAME == ARGV[4] { files[$1] = $2; next }
  END {
    scope = include_platforms ? "sources+platforms" : "sources"
    if (format == "json") {
      printf "{\"schema\":1,\"scope\":\"%s\",\"metrics\":[", scope
      for (k = 1; k <= nkey; k++) printf "%s\"%s\"", (k > 1 ? "," : ""), keys[k]
      printf "],\"modules\":{"
      for (m = 1; m <= nmod; m++) {
        printf "%s\"%s\":{", (m > 1 ? "," : ""), modules[m]
        for (k = 1; k <= nkey; k++)
          printf "%s\"%s\":%d", (k > 1 ? "," : ""), keys[k], count[modules[m] SUBSEP keys[k]] + 0
        printf "}"
      }
      printf "},\"totals\":{"
      for (k = 1; k <= nkey; k++) printf "%s\"%s\":%d", (k > 1 ? "," : ""), keys[k], total[keys[k]] + 0
      printf "},\"files\":{"
      for (k = 1; k <= nkey; k++) printf "%s\"%s\":%d", (k > 1 ? "," : ""), keys[k], files[keys[k]] + 0
      printf "}}\n"
      exit
    }
    width = 6
    for (m = 1; m <= nmod; m++) if (length(modules[m]) > width) width = length(modules[m])
    printf "%-" width "s", "module"
    for (k = 1; k <= nkey; k++) printf " %10s", headers[k]
    printf "\n"
    for (m = 1; m <= nmod; m++) {
      printf "%-" width "s", modules[m]
      for (k = 1; k <= nkey; k++) printf " %10d", count[modules[m] SUBSEP keys[k]] + 0
      printf "\n"
    }
    printf "%-" width "s", "TOTAL"
    for (k = 1; k <= nkey; k++) printf " %10d", total[keys[k]] + 0
    printf "\n"
    printf "%-" width "s", "(files)"
    for (k = 1; k <= nkey; k++) printf " %10d", files[keys[k]] + 0
    printf "\n\nscope: %s\n", scope
    for (k = 1; k <= nkey; k++) printf "  %-10s = %s\n", headers[k], keys[k]
  }
' "$work/modules.txt" "$work/metrics.tsv" "$work/counts.txt" "$work/files.txt"

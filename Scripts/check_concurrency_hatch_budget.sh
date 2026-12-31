#!/usr/bin/env sh
# Ratchet gate for concurrency escape hatches.
#
# Usage: Scripts/check_concurrency_hatch_budget.sh [--update [--allow-increase]]
#
# Compares the per-module counts from Scripts/count_concurrency_escape_hatches.sh
# (scope: Sources/ plus Platforms/*/Sources/) against the budgets in
# Scripts/concurrency-hatch-budget.json.
#
#   - A count above its budget fails the check.
#   - A count below its budget passes with a hint to lower the budget.
#   - A module missing from the budget file has a budget of 0 for every metric.
#
# --update rewrites the budget file to the current counts. It refuses to raise
# any budget (or add a new nonzero module) unless --allow-increase is passed.

set -eu

repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
cd "$repo_root"

mode=check
allow_increase=0
for arg in "$@"; do
  case "$arg" in
    --update) mode=update ;;
    --allow-increase) allow_increase=1 ;;
    -h | --help)
      sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [ "$allow_increase" -eq 1 ] && [ "$mode" != update ]; then
  echo "error: --allow-increase requires --update" >&2
  exit 2
fi

command -v python3 >/dev/null 2>&1 || {
  echo "error: python3 is required" >&2
  exit 1
}

budget_file=${SWIFTTUI_HATCH_BUDGET_FILE:-Scripts/concurrency-hatch-budget.json}
counts=$(sh Scripts/count_concurrency_escape_hatches.sh --json --include-platforms)

python3 -I -c '
import json
import sys

mode, allow_increase, budget_path, counts_text = sys.argv[1:5]
allow_increase = allow_increase == "1"

# Metrics under budget. Keys match count_concurrency_escape_hatches.sh --json.
METRICS = [
    "main_actor",
    "main_actor_closure_types",
    "with_checked_main_actor_access",
    "main_actor_confined_content",
    "assume_isolated",
    "unstructured_tasks",
    "dispatch",
    "mutable_statics",
]

counts = json.loads(counts_text)
missing = [m for m in METRICS if m not in counts["metrics"]]
if missing:
    sys.exit("error: counter does not report metrics: " + ", ".join(missing))
current = {
    module: {m: values[m] for m in METRICS}
    for module, values in counts["modules"].items()
}

try:
    with open(budget_path, encoding="utf-8") as f:
        budget = json.load(f)
except FileNotFoundError:
    if mode != "update":
        sys.exit(f"error: {budget_path} not found; run with --update --allow-increase")
    budget = {"modules": {}}
budgets = budget.get("modules", {})

over = []
under = []
for module in sorted(set(current) | set(budgets)):
    for metric in METRICS:
        have = current.get(module, {}).get(metric, 0)
        allowed = budgets.get(module, {}).get(metric, 0)
        if have > allowed:
            over.append((module, metric, have, allowed))
        elif have < allowed:
            under.append((module, metric, have, allowed))

if mode == "update":
    if over and not allow_increase:
        for module, metric, have, allowed in over:
            print(f"  {module}.{metric}: {allowed} -> {have}", file=sys.stderr)
        sys.exit(
            "error: --update would raise the budgets above; fix the code or pass "
            "--allow-increase with a justification in the commit message"
        )
    document = {
        "schema": 1,
        "scope": counts["scope"],
        "metrics": METRICS,
        "modules": {
            module: current[module]
            for module in sorted(current)
            if any(current[module].values())
        },
    }
    with open(budget_path, "w", encoding="utf-8") as f:
        json.dump(document, f, indent=2)
        f.write("\n")
    changed = len(over) + len(under)
    print(f"[hatch-budget] wrote {budget_path} ({changed} budget(s) changed)")
    sys.exit(0)

for module, metric, have, allowed in under:
    print(
        f"[hatch-budget] hint: {module}.{metric} is {have}, below its budget of "
        f"{allowed}; lower the budget to {have} "
        "(sh Scripts/check_concurrency_hatch_budget.sh --update)"
    )

if over:
    print(f"Concurrency escape-hatch budget exceeded ({budget_path}):",
          file=sys.stderr)
    for module, metric, have, allowed in over:
        print(f"  {module}.{metric}: {have} > budget {allowed}", file=sys.stderr)
    print(
        "Remove the new escape hatch. Run sh Scripts/count_concurrency_escape_hatches.sh "
        "--include-platforms to locate counts per module.",
        file=sys.stderr,
    )
    sys.exit(1)
' "$mode" "$allow_increase" "$budget_file" "$counts"

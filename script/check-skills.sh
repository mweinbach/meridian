#!/usr/bin/env bash
# Run every ```jsonl recipe in the bundled skills. The blocks of one file run
# in order as a single script inside a fresh project.
#   script/check-skills.sh [--keep] [SKILL...]
set -euo pipefail
cd "$(dirname "$0")/.."
bin="${MERIDIAN_BIN:-$PWD/.build/release/meridian}"
[[ -x "$bin" ]] || { echo "Build it first: swift build -c release --product meridian" >&2; exit 2; }
keep=false
if [[ "${1:-}" == --keep ]]; then keep=true; shift; fi
work="$(mktemp -d)"
$keep || trap 'rm -rf "$work"' EXIT
failed=0
for file in plugins/meridian/skills/*/SKILL.md plugins/meridian/skills/*/references/*.md; do
    [[ -f "$file" ]] || continue
    skill="${file#plugins/meridian/skills/}"
    if [[ $# -gt 0 && " $* " != *" ${skill%%/*} "* ]]; then continue; fi
    label="$(echo "${skill%.md}" | tr '/' '-')"
    mkdir "$work/$label"
    awk '/^```jsonl$/ {on = 1; next} /^```/ {on = 0} on' "$file" > "$work/$label/recipe.jsonl"
    [[ -s "$work/$label/recipe.jsonl" ]] || continue
    "$bin" project create Project --workspace "$work/$label" > /dev/null
    start=$SECONDS
    if "$bin" run "$work/$label/recipe.jsonl" --workspace "$work/$label" --project Project > "$work/$label/out.jsonl" 2> "$work/$label/err.txt"; then
        echo "ok    $skill  $(wc -l < "$work/$label/recipe.jsonl" | tr -d ' ') commands  $((SECONDS - start)) s"
    else
        failed=1
        echo "FAIL  $skill"
        tail -1 "$work/$label/out.jsonl" | cut -c1-600
        cat "$work/$label/err.txt"
    fi
done
if $keep; then echo "Projects and renders: $work"; fi
exit $failed

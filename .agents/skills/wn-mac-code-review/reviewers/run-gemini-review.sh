#!/usr/bin/env bash
# Usage: run-gemini-review.sh <brief.md> <output.md> [dir ...]
# One fresh, read-only Gemini reviewer through Antigravity CLI
# (default gemini-4-neon-high, plan mode, sandboxed). Extra dirs are readable; headless
# runs cannot read outside the workspace otherwise.
# If the first answer is only a progress note, it resumes that same
# conversation (by ID, so parallel runs never cross) and asks for the review.
# Environment: GEMINI_MODEL, GEMINI_EFFORT override the defaults (gemini-4-neon-high, high);
# Antigravity model names carry the effort, so change both together.
# Exits non-zero unless agy exits 0 and returns a non-empty review.
set -uo pipefail
brief="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
output="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
shift 2
adds=()
for d in "$@"; do
  [ -d "$d" ] || { echo "gemini: readable folder not found: $d"; exit 2; }
  abs="$(cd -- "$d" && pwd -P)" && [ -n "$abs" ] || { echo "gemini: can't resolve folder: $d"; exit 2; }
  adds+=(--add-dir "$abs")
done
model="${GEMINI_MODEL:-gemini-4-neon-high}"; effort="${GEMINI_EFFORT:-high}"
rm -f "$output" "$output.json"
cd "$(dirname "$output")"
common=(--model "$model" --effort "$effort" --mode plan --sandbox --output-format json)

field() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2]) or "")' "$1" "$2" 2>/dev/null; }
nonempty() { [ -f "$1" ] && grep -q '[^[:space:]]' "$1"; }
fail() { echo "gemini: $1 (conversation ${conv:-unknown}), see $output.log"; rm -f "$output"; exit 1; }

conv=""
agy "${common[@]}" ${adds[@]+"${adds[@]}"} --print "$(cat "$brief")" > "$output.json" 2> "$output.log"
code=$?
conv="$(field "$output.json" conversation_id)"
[ "$code" -eq 0 ] || fail "failed (exit $code)"
field "$output.json" response > "$output"

# A finished review has review structure: a heading or bold label for findings or a verdict, an
# "F<n> ·" finding line (the format every brief asks for), or a line saying there are no findings.
# A plain numbered list ("1. Read the diff") is a plan, not a review. A short answer without
# it is a progress note ("I'll start by reading the files…"): ask the same conversation to finish.
# GEMINI_COMPLETE_PATTERN overrides the check for briefs with another reply format.
complete='^[[:space:]]*((#+|[*][*])[[:space:]]*(Findings|Verdict|Review)|F[0-9]+[[:space:]]*·|(No|Zero) (supported |actionable )?(findings|issues))'
complete="${GEMINI_COMPLETE_PATTERN:-$complete}"
if ! grep -qiE "$complete" "$output"; then
  [ -n "$conv" ] || fail "no complete review and no conversation to resume"
  mv "$output" "$output.progress"  # kept for diagnostics
  agy --conversation "$conv" "${common[@]}" ${adds[@]+"${adds[@]}"} --print \
    "Finish the review now. Reply with the complete final review in the requested format, not a progress update. Stay read-only." \
    > "$output.json" 2>> "$output.log"
  code=$?
  [ "$code" -eq 0 ] || fail "finishing request failed (exit $code); progress note in $output.progress"
  field "$output.json" response > "$output"
  grep -qiE "$complete" "$output" || fail "still no complete review after finishing; see $output.progress"
  rm -f "$output.progress"
fi
nonempty "$output" || fail "empty review"
echo "gemini model=$model conversation=$conv review=$output"

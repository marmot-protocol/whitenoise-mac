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
  adds+=(--add-dir "$(cd "$d" && pwd)")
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

if [ "$(wc -c < "$output")" -lt 2000 ] && [ -n "$conv" ]; then
  agy --conversation "$conv" "${common[@]}" ${adds[@]+"${adds[@]}"} --print \
    "Finish the review now. Reply with the complete final review in the requested format, not a progress update. Stay read-only." \
    > "$output.json" 2>> "$output.log"
  code=$?
  [ "$code" -eq 0 ] || fail "resume failed (exit $code)"
  field "$output.json" response > "$output"
fi
nonempty "$output" || fail "empty review"
echo "gemini model=$model conversation=$conv review=$output"

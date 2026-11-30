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

# A short answer that names no findings or verdict is a progress note ("I'll start by reading…"):
# ask the same conversation to finish. A short complete review ("No findings") is kept as is, and
# if finishing fails the first answer is kept rather than lost.
if [ "$(wc -c < "$output")" -lt 2000 ] && [ -n "$conv" ] \
  && ! grep -qiE 'finding|verdict|no issues|score' "$output"; then
  cp "$output" "$output.first"
  agy --conversation "$conv" "${common[@]}" ${adds[@]+"${adds[@]}"} --print \
    "Finish the review now. Reply with the complete final review in the requested format, not a progress update. Stay read-only." \
    > "$output.json" 2>> "$output.log"
  code=$?
  if [ "$code" -eq 0 ]; then field "$output.json" response > "$output"; fi
  nonempty "$output" || cp "$output.first" "$output"
  [ "$code" -eq 0 ] || echo "gemini: finishing request failed (exit $code); kept the first answer" >&2
  rm -f "$output.first"
fi
nonempty "$output" || fail "empty review"
echo "gemini model=$model conversation=$conv review=$output"

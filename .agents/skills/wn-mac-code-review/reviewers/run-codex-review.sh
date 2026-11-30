#!/usr/bin/env bash
# Usage: run-codex-review.sh <brief.md> <output.md> [repo-or-snapshot-dir]
# One fresh, read-only Codex reviewer (default GPT-6.2 Astra, high reasoning).
# The brief names the snapshot, base/head and diff; Codex reads files itself.
# Takes several minutes: run it in the background.
# Environment: CODEX_MODEL, CODEX_EFFORT override the defaults (gpt-6.2-astra, high).
# Exits non-zero unless Codex exits 0 and writes a non-empty review.
set -uo pipefail
brief="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
output="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
dir="${3:-$(git rev-parse --show-toplevel)}"
model="${CODEX_MODEL:-gpt-6.2-astra}"; effort="${CODEX_EFFORT:-high}"
rm -f "$output"
cd "$dir" || { echo "codex: cannot enter $dir"; exit 1; }
codex exec -s read-only --ephemeral --skip-git-repo-check \
  -m "$model" -c model_reasoning_effort="$effort" \
  --output-last-message "$output" - < "$brief" > "$output.log" 2>&1
code=$?
if [ "$code" -ne 0 ]; then echo "codex: failed (exit $code), see $output.log"; exit 1; fi
if [ ! -f "$output" ] || ! grep -q '[^[:space:]]' "$output"; then
  echo "codex: empty review, see $output.log"; exit 1
fi
echo "codex model=$model effort=$effort review=$output"

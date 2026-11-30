#!/bin/zsh
# Usage: capture-sol.sh <surface> <round-dir> <worktree> <start-state>
# Builds White Noise Dev from <worktree>, then a Codex computer-use agent (default GPT-6.2 Sol, medium)
# clicks through the app and captures every state in ../surfaces/<surface>.md into <round-dir>/states,
# following ../capture-agent.md. Use it for states that need clicks; capture.sh covers states the
# launcher opens by id. <round-dir> must be outside the repo or git-ignored.
#
# Environment:
#   APPEARANCE=dark          capture Dark instead of Light (files named <id>--dark.png)
#   CAPTURE_MODEL, CAPTURE_EFFORT   override the agent (defaults gpt-6.2-sol, medium)
#   CAPTURE_UNSANDBOXED=1    REQUIRED opt-in. Computer use has to click and run screencapture
#                            outside Codex's sandbox, so the agent runs with
#                            --dangerously-bypass-approvals-and-sandbox. Only set it when you accept
#                            an unsandboxed agent on this Mac for the run; nothing else enables it.
# Extra per-round notes for the agent: <round-dir>/capture-extra.md. Run only inside a requested
# council (see ../SKILL.md).
[ $# -ge 4 ] || { sed -n '2,17p' "$0"; exit 2; }
surface=$1; OUT=$2; wt=$3; start=$4
S=${0:A:h:h}
if [ "${CAPTURE_UNSANDBOXED:-}" != 1 ]; then
  echo "capture-sol.sh needs CAPTURE_UNSANDBOXED=1: the computer-use agent runs without Codex's sandbox"
  echo "and approvals. Set it only if you accept that for this run, or capture with capture.sh."
  exit 2
fi
mkdir -p "$OUT/states"; OUT=${OUT:A}; wt=${wt:A}
cd "$wt" || exit 1
xcodebuild build -project whitenoise-mac.xcodeproj -scheme "whitenoise-mac (Production)" -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build CODE_SIGNING_ALLOWED=NO -quiet > "$OUT/build.log" 2>&1 \
  || { echo "BUILD FAILED"; grep -E "error:" "$OUT/build.log" | head -20; exit 1; }
APP="$wt/build/Build/Products/Debug/White Noise Dev.app"
# Literal replacement: paths may contain sed metacharacters such as & or #.
prompt=$(<"$S/capture-agent.md")
prompt=${prompt//'{{APP}}'/$APP}
prompt=${prompt//'{{STATES_FILE}}'/$S/surfaces/$surface.md}
prompt=${prompt//'{{OUT}}'/$OUT}
prompt=${prompt//'{{START_STATE}}'/$start}
print -r -- "$prompt" > "$OUT/capture-prompt.md"
[ -f "$OUT/capture-extra.md" ] && cat "$OUT/capture-extra.md" >> "$OUT/capture-prompt.md"
if [ "${APPEARANCE:-light}" = dark ]; then
  sed -i '' -e 's/--light/--dark/g' -e 's/councilAppearance light/councilAppearance dark/g' -e 's/Light mode/Dark mode/g' \
    -e 's/Light appearance only/Dark appearance only/g' "$OUT/capture-prompt.md"
  printf '\n- Appearance for this run: DARK. Name every file `<id>--dark.png` (and `--dark-overlay.png`).\n' >> "$OUT/capture-prompt.md"
fi
codex exec --dangerously-bypass-approvals-and-sandbox --ephemeral -m "${CAPTURE_MODEL:-gpt-6.2-sol}" \
  -c model_reasoning_effort="${CAPTURE_EFFORT:-medium}" -C "$wt" \
  --output-last-message "$OUT/capture-last.md" "$(cat "$OUT/capture-prompt.md")" > "$OUT/capture.log" 2>&1
rc=$?
pkill -x "White Noise Dev" 2>/dev/null
echo "capture rc=$rc"; ls "$OUT/states" | wc -l; head -40 "$OUT/capture-notes.md" 2>/dev/null
exit $rc

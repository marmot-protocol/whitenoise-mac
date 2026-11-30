#!/bin/zsh
# Usage: capture-all.sh <worktree> <output-root> <round> [surface:start-state ...]
# Captures every listed surface with capture-sol.sh, one at a time (one White Noise Dev instance), in
# Light into <output-root>/<surface>/rounds/<round> and in Dark into .../rounds/<round>-dark.
# Default: every Mac surface plus the clean-account pass. <output-root> must be outside the repo or
# git-ignored. Needs CAPTURE_UNSANDBOXED=1 (see capture-sol.sh). Stops at the first surface that
# fails and exits non-zero. A full round like this can be reviewed on the offline board in the
# private marmot-protocol/app-design-review repo.
[ $# -ge 3 ] || { sed -n '2,8p' "$0"; exit 2; }
K=${0:A:h}; wt=$1; root=$2; rnd=$3; shift 3
if [ "${CAPTURE_UNSANDBOXED:-}" != 1 ]; then
  echo "capture-all.sh needs CAPTURE_UNSANDBOXED=1 (capture-sol.sh runs an unsandboxed computer-use agent)."
  exit 2
fi
if [ $# -gt 0 ]; then
  pairs=("$@")
else
  pairs=(fresh:onb onboarding:onb sidebar:list chat:info composer:info chat-info:info settings:set)
fi
quit() { if pgrep -x "White Noise Dev" >/dev/null; then osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'; while pgrep -x "White Noise Dev" >/dev/null; do sleep 0.5; done; fi; }
for look in light dark; do
  for pair in $pairs; do
    s=${pair%%:*}; st=${pair#*:}; r=$rnd; [ $look = dark ] && r=$rnd-dark
    out=$root/$s/rounds/$r
    if ls $out/states/*.png >/dev/null 2>&1; then
      echo "FAILED: $out already has screenshots; use a new round name"; exit 1
    fi
    mkdir -p $out; quit
    echo "=== $s $look ($(date +%H:%M))"
    log=$out/capture-all.log
    APPEARANCE=$look $K/capture-sol.sh $s $out $wt $st 2>&1 | tee $log
    rc=${pipestatus[1]}
    agent_rc=$(sed -n 's/^capture rc=\([0-9]*\).*/\1/p' $log | tail -1)
    # One base screenshot per listed state (menu states add an -overlay file on top).
    shots=$(ls $out/states/*--$look.png 2>/dev/null | wc -l | tr -d ' ')
    want=$(grep -cE '^\| *[0-9]+[a-z]? *\| *`?[a-z0-9-]+`? *\|' $K/../surfaces/$s.md)
    if [ $rc -ne 0 ] || [ "${agent_rc:-1}" != 0 ] || [ $shots -lt $want ]; then
      echo "FAILED: $s $look (script rc=$rc, agent rc=${agent_rc:-none}, $shots of $want states); see $out"
      exit 1
    fi
  done
done
echo "DONE $(date +%H:%M)"

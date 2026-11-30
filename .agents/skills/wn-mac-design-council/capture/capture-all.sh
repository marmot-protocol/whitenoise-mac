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
quit() {
  pgrep -x "White Noise Dev" >/dev/null || return 0
  osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'
  for _ in {1..60}; do pgrep -x "White Noise Dev" >/dev/null || return 0; sleep 0.5; done
  echo "FAILED: White Noise Dev didn't quit within 30 s; quit it and run again"; exit 1
}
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
    # Every listed state needs its own base screenshot (menu states add an -overlay file on top).
    missing=()
    for id in $(awk -F'|' '/^\| *[0-9]+[a-z]? *\|/ && $0 !~ /Dropped/ { gsub(/[ `]/, "", $3); print $3 }' \
      $K/../surfaces/$s.md); do
      [ -f "$out/states/$id--$look.png" ] || missing+=($id)
    done
    if [ $rc -ne 0 ] || [ "${agent_rc:-1}" != 0 ] || [ ${#missing} -gt 0 ]; then
      echo "FAILED: $s $look (script rc=$rc, agent rc=${agent_rc:-none}); missing: ${missing[*]:-none}; see $out"
      exit 1
    fi
  done
done
echo "DONE $(date +%H:%M)"

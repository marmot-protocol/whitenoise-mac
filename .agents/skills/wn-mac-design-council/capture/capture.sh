#!/usr/bin/env bash
# Usage: capture.sh <worktree> <round-dir> <states-file> [state-id ...]
# Builds White Noise Dev from <worktree> once, then launches the demo once per state and captures the
# app's own window by window id (never screen rectangles). <states-file> is a surfaces/<surface>.md
# file; ids given on the command line override its table. Works for states the launcher opens by id
# (-councilState); states that need clicks are captured with capture-sol.sh instead.
# Needs the DEBUG council launcher in <worktree> and Screen Recording granted to the process running
# this script. Light only; LOOKS="light dark" for both. <round-dir> must be outside the repo or
# git-ignored. Exits non-zero, listing them, when any state's window or menu couldn't be captured.
# Run only inside a requested council (see ../SKILL.md).
set -uo pipefail
[ $# -ge 3 ] || { sed -n '2,10p' "$0"; exit 2; }
worktree="$1"; round="$2"; states_file="$3"; shift 3
mkdir -p "$round/states"
round="$(cd "$round" && pwd)"
states_file="$(cd "$(dirname "$states_file")" && pwd)/$(basename "$states_file")"
STATES=("$@")
if [ ${#STATES[@]} -eq 0 ]; then
  [ -r "$states_file" ] || { echo "can't read $states_file"; exit 2; }
  # The surface file's state table: | # | id | State | How |; "Dropped" rows are skipped.
  while IFS= read -r id; do STATES+=("$id"); done < <(
    awk -F'|' '/^\| *[0-9]+[a-z]? *\|/ && $0 !~ /Dropped/ { gsub(/[ `]/, "", $3); print $3 }' "$states_file")
  [ ${#STATES[@]} -gt 0 ] || { echo "no states found in $states_file"; exit 2; }
fi
cd "$worktree"
xcodebuild build -project whitenoise-mac.xcodeproj -scheme "whitenoise-mac (Production)" -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build CODE_SIGNING_ALLOWED=NO -quiet \
  > "$round/build.log" 2>&1 || { echo "build failed, see $round/build.log"; exit 1; }
APP="build/Build/Products/Debug/White Noise Dev.app"

quit_dev() {
  # Only the development app; never the installed White Noise. The demo runs on in-memory fixture
  # data, so terminating it loses nothing (a quit Apple event would wait out an open menu).
  if pgrep -x "White Noise Dev" >/dev/null; then
    pkill -x "White Noise Dev" 2>/dev/null
    for _ in $(seq 50); do pgrep -x "White Noise Dev" >/dev/null || break; sleep 0.2; done
    sleep 0.5
  fi
}

missing=()
for state in "${STATES[@]}"; do
  wait=5; case "$state" in *menu*) wait=6 ;; *highlight*) wait=9 ;; *results*) wait=7 ;; esac
  for look in ${LOOKS:-light}; do
    quit_dev
    idfile="$PWD/build/council-window-id"; rm -f "$idfile" "$idfile.windows"
    open -a "$PWD/$APP" --args -uiFixture showcase -councilState "$state" -councilAppearance "$look" \
      -councilWindowIdFile "$idfile"
    sleep "$wait"
    wid=""; read -r wid _ < "$idfile" 2>/dev/null
    if [ -z "${wid:-}" ]; then echo "no window: $state $look"; missing+=("$state--$look (no window)"); continue; fi
    main="$round/states/$state--$look.png"
    case "$state" in
      # Menus are their own windows: the launcher lists the app's on-screen windows (main first,
      # then the menu). Capture both: the main window (<id>--<look>.png) and the menu window over it
      # (<id>--<look>-overlay.png), as capture-agent.md names them.
      *menu*)
        for _ in $(seq 60); do [ -s "$idfile.windows" ] && break; sleep 0.5; done
        menu=$(awk 'NR > 1 { id = $1 } END { print id }' "$idfile.windows" 2>/dev/null)
        if [ -z "$menu" ]; then echo "menu not open: $state $look"; missing+=("$state--$look (menu not open)"); continue; fi
        if screencapture -x -o -l"$wid" "$main" &&
           screencapture -x -o -l"$menu" "$round/states/$state--$look-overlay.png"; then
          echo "captured $state--$look (+ overlay)"
        else
          missing+=("$state--$look (screencapture failed)")
        fi ;;
      *)
        if screencapture -x -o -l"$wid" "$main"; then echo "captured $state--$look"
        else missing+=("$state--$look (screencapture failed)"); fi ;;
    esac
  done
done
quit_dev
if [ ${#missing[@]} -gt 0 ]; then
  echo "INCOMPLETE: ${#missing[@]} state(s) not captured:"
  printf '  %s\n' "${missing[@]}"
  exit 1
fi
echo "all states captured"

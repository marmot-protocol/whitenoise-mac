# Council capture: drive White Noise Dev and screenshot every state

You capture screenshots for a design review. You use computer use to click through the app, and
the shell only for `open`, `pgrep`/`pkill`, `screencapture`, the window-listing `python3` command in the
capture rules, and reading files. You change no code.

Inputs (filled in by the coordinator):
- App: `{{APP}}` (White Noise Dev, a Debug build with demo data; nothing in it is real)
- State list: `{{STATES_FILE}}`, the table's `id` column, one PNG per row
- Output: `{{OUT}}/states/<id>--light.png`
- Notes: `{{OUT}}/capture-notes.md`

Hard rules:
- Operate **only** the app named `White Noise Dev`. Never touch, quit, focus or click the installed
  `White Noise`, `White Noise Staging`, or any other app. If a click would land outside White Noise
  Dev's windows, don't make it.
- Address the app only by its bundle path above (computer use: the exact `.app` path or the running
  process you launched). Never look it up or launch it by name: that starts a different Debug build.
- Exactly one White Noise Dev process: before launching, `pkill -x "White Noise Dev"` and wait until
  `pgrep -x "White Noise Dev"` is empty. Never `open -n`.
- Launch: `open -a "{{APP}}" --args -uiFixture showcase -councilState {{START_STATE}} -councilAppearance light -councilWindowIdFile "{{OUT}}/window-id"`
  then wait ~6 s. `{{OUT}}/window-id` holds the main window number as its first field. Don't move
  or resize the window (it is set to 1280 × 820).
- Capture only by window number, never screen rectangles or full screen:
  `screencapture -x -o -l<windowNumber> "{{OUT}}/states/<id>--light.png"`.
  A sheet is part of the main window's capture. A menu or popover is its own window: find this
  app's windows with
  `python3 -c 'import Quartz,sys;[print(w["kCGWindowNumber"],w.get("kCGWindowLayer"),w["kCGWindowBounds"]) for w in Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly,0) if w["kCGWindowOwnerName"]=="White Noise Dev"]'`
  and capture the main window plus the menu/popover window into `<id>--light.png` (main) and
  `<id>--light-overlay.png` (the menu/popover window), or relaunch if the state needs it.
- Leave the state as found between captures (close sheets/menus with Escape or Cancel; never confirm
  a destructive action, never press Leave, Delete, Block, Remove, Send, Save or Done on a change).
- Light appearance only. Keep the app window active (focused) when capturing.
- When done: `pkill -x "White Noise Dev"`.

For each state, check the PNG exists and shows what the row describes (view it). If you cannot
reach a state, skip it and say why. Write `{{OUT}}/capture-notes.md`: one line per id
(`captured` / `skipped: reason` / `captured, but: caveat`), plus anything that looked broken while
navigating (layout glitch, clipped text, a control that did nothing). That list is data for the
reviewers; don't judge design.

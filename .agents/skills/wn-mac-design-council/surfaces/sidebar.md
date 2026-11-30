# Sidebar states

Surface: the chat-list column (300 pt) and everything that opens from it: the glass toolbar pill
and its search field, chat rows, filters and their empty states, notices, New Chat / New Group,
batch selection and its bar, the profile switcher and its panel, and every menu.
Light by default (Dark on request), window 1280 × 820 pt, demo `-uiFixture showcase`.
`capture.sh` reads the state ids from the `id` column; rows marked "Dropped" are skipped.

| # | id | State | Demo / Needs |
|---|---|---|---|
| 1 | list | Chat list, no chat open | Demo |
| 2 | list-selected | Chat open (row selected), composer focused | open a chat at launch |
| 3 | list-row-kinds | Pinned, invite `+`, unread count, mention, muted, a chat marked unread by hand (dot, Trail Weather Window), no chat open | `-councilState`. Left and archived chats only appear in their own filters (rows 7, 8), never in Chats |
| 4 | long-names | Very long chat name and preview, 99+ unread | Needs fixture rows |
| 5 | filter-unread | Unread filter | filter at launch |
| 6 | filter-invites | Invites filter | filter at launch |
| 7 | filter-archived | Archived filter | filter at launch |
| 8 | filter-left | Left Chats filter | filter at launch |
| 9 | filter-empty | A filter with no chats ("No Unread Chats") | filter at launch + a profile with none |
| 10 | filter-menu | Filter menu open | menu open at launch (may need screenshot of a menu; check) |
| 11 | search-open | Search expanded, empty, focused | search expanded at launch |
| 12 | search-results | Query "trail" with Chats and Messages results | `-councilState`; the demo serves every chat's messages to message search, so the Messages section appears |
| 13 | search-none | Query with no results | search text at launch |
| 14 | new-chat | New Chat pane | pane at launch |
| 15 | new-group | New Group member picker, some selected | pane + selection at launch |
| 16 | batch-select | Batch selection mode, 2 chats selected | selection at launch |
| 17 | switcher-closed | Profile switcher bar at the foot | Demo |
| 18 | switcher-open | Switcher panel open (3 profiles, counts) | panel open at launch |
| 19 | row-menu | Right-click menu on a row (gray fill) | menu at launch (check feasibility) |
| 20 | notice-catching-up | "Catching up" row | fake recovery status |
| 21 | notice-history | "History may be incomplete" notice | fake history notice |
| 22 | notice-device | Device warning / link request banner | fake device state |
| 23 | empty-account | Profile with no chats ("No Chats") | a demo profile with none |
| 24 | narrow-window | Minimum window width | Demo (window size argument) |
| 25 | switcher-highlight | Switcher panel open, window active, keyboard highlight on the second profile | `-councilState` (app re-activated, ↓ ↓ posted in-app, window held active until captured) |
| 27 | batch-mute-menu | Batch selection, Mute duration menu open | `-councilState` (click posted in-app) |
| 28 | search-focused | Pill search field expanded and focused, empty | `-councilState` (same path as search-open) |

Every state is reached by `-councilState <id>` (the DEBUG launcher,
`whitenoise-mac/DebugSupport/CouncilStateLauncher.swift`, not on `develop` yet), never by driving the UI: menus are
opened from inside the app (clicks posted to its own event queue, or the row's context menu popped
up directly), so no Accessibility permission is needed. Menus are separate windows; the launcher
lists the app's own windows and the menu window is captured by id.

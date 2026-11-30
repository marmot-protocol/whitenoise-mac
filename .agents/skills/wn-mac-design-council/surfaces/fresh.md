# Fresh account states (clean app, no demo content)

Surface: the app as a brand-new user sees it right after creating a profile: no chats, no contacts, no
invites, empty Settings lists. Window 1280 × 820 pt, demo runtime (`-uiFixture showcase`) but signed in as a
new profile with nothing in it. Nothing real is created: the demo runtime is in memory.

How to get there (every launch): launch with `-councilState onb` (nobody signed in → Welcome), click
**Sign Up**, type the name `Noa Reyes`, click **Create Profile**. The app opens on the empty chat list as Noa.
Do not use any showcase person (Mara, Theo, June). Relaunch the same way when a state needs a clean start.

| # | id | State | How |
|---|---|---|---|
| 1 | fresh-list | Empty chat list, no chat open (both empty states visible) | after Create Profile |
| 2 | fresh-filter-menu | Filter pull-down open | click the filter control in the sidebar pill; capture main + menu window |
| 3 | fresh-filter-unread | Unread filter selected, its empty state | choose Unread |
| 4 | fresh-filter-archived | Archived filter selected, its empty state | choose Archived |
| 5 | fresh-search | Sidebar search open with "anna" typed, no results | click the search glyph in the pill, type anna |
| 6 | fresh-new-chat | New Chat pane (no people yet) | New Chat in the pill |
| 7 | fresh-new-group | New Group member picker (no people) | New Group row in New Chat |
| 8 | fresh-switcher | Profile switcher panel open (one profile, Add Profile…, Settings) | click the profile bar at the sidebar foot |
| 9 | fresh-settings-profile | Settings › Profile for the new profile | ⌘, then Profile |
| 10 | fresh-settings-privacy | Settings › Privacy & Security | sidebar |
| 11 | fresh-settings-notifications | Settings › Notifications | sidebar |
| 12 | fresh-settings-storage | Settings › Data Usage | sidebar |
| 13 | fresh-settings-relays | Settings › Relays | sidebar |
| 14 | fresh-settings-devices | Settings › Devices | sidebar |
| 15 | fresh-settings-blocked | Settings › Blocked Users (empty) | Privacy & Security › Blocked Users |
| 16 | fresh-settings-appearance | Settings › Appearance | sidebar |

Capture Settings states from the Settings window (its own window number). Close Settings before
returning to the main window states.

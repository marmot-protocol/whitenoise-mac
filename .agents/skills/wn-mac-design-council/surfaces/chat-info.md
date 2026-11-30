# Chat Info states

Surface: the trailing Chat Info inspector beside an open conversation and everything that opens
from it: the group and direct-chat panes top to bottom (hero, quick actions, identity, members,
shared media row, settings, groups in common, advanced, leave/block/delete), a member's profile
pushed over it, the Shared Media library and viewer, the Add Members and Edit Group sheets, the
disappearing-messages popover and the member row menu. Out: the conversation, its toolbar (except
the Chat Info button's on state), the sidebar.
Light only, window 1280 × 820 pt, demo `-uiFixture showcase`, viewer Mara.
Captured by a computer-use agent (GPT-6.2 Sol, medium) driving White Noise Dev only, one launch,
own window captured by window id. `-councilState info` sizes the window and opens River Loop Weekend.

| # | id | State | How |
|---|---|---|---|
| 1 | info-group-admin | River Loop Weekend (Mara admin), Chat Info open, top | Chat Info button |
| 2 | info-group-admin-bottom | Same, scrolled to the end | scroll the inspector |
| 3 | info-group-member | Orchard Cleanup Day (Mara not admin), top | open chat, Chat Info |
| 4 | info-group-member-bottom | Same, scrolled to the end | scroll |
| 5 | info-direct | Direct chat with Ivo, top | open chat, Chat Info |
| 6 | info-direct-bottom | Same, scrolled to the end | scroll |
| 7 | info-member-pushed | River Loop Weekend → another member's profile (not Mara) pushed inside the inspector | click a member row |
| 8 | info-long-name | Northern Ridge … (long name), top | open chat, Chat Info |
| 9 | info-shared-media | Contact Sheet group → Shared Media library | Shared Media row |
| 10 | info-media-viewer | A photo opened from the library | click a thumbnail |
| 11 | info-add-members | Add Members sheet from River Loop Weekend | Add Members |
| 12 | info-edit-group | Edit group profile sheet | Edit |
| 13 | info-disappearing | Disappearing messages popover | the timer row |
| 14 | info-member-menu | Right-click menu on a member row | right-click |
| 15 | info-own-profile | River Loop Weekend → your own row (Mara Vale) → your profile inside the inspector | click your row |
| 16 | info-group-invitable | Add Members sheet searched to show an invitable person selected (check) beside existing members | select one person, don't press Invite |

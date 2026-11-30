# Chat and bubbles states

Surface: the open conversation above the composer: the conversation toolbar/header (avatar, title, subtitle,
Find/Info/More), the transcript (bubbles in and out, grouping, sender names and avatars, replies, edits,
deletions, reactions, link previews, images/video/files/voice/GIF/sticker/poll messages, mentions, system
messages, date headers and the pinned date, unread divider, delivery marks, failed sends), hover and
right-click message menus with the reaction bar, message selection mode, the Find bar, the jump-to-latest
button, empty and loading conversations, and the sheets that open from a message (edit history, report,
poll votes, delete confirmation). Out: the composer, the sidebar, Chat Info.
Light only, window 1280 × 820 pt, demo `-uiFixture showcase`, viewer Mara. Captured by GPT-6.2 Sol
(computer use) driving White Noise Dev only. `-councilState info` opens River Loop Weekend.

| # | id | State | How |
|---|---|---|---|
| 1 | chat-group-top | River Loop Weekend, scrolled to the latest messages (header + transcript) | open chat |
| 2 | chat-group-scrolled | Same, scrolled up into history (pinned date, header over content) | scroll up |
| 3 | chat-dm | Direct chat with Ivo Linden | open chat |
| 4 | chat-media | A chat with images/files (Contact Sheet or East Trail Recon) | open chat |
| 5 | chat-mixed | Messages with reactions, replies, edited, deleted, link previews (find the richest demo chat) | browse chats |
| 6 | chat-poll | A poll message, if present in the demo | browse |
| 7 | chat-voice-msg | A voice message bubble, if present | browse |
| 8 | chat-system | System messages (group updated, member joined/left) — Trail Weather Window / Trail Crew Roster | open chat |
| 9 | chat-unread | Unread divider (East Trail Recon or Ivo Linden with unread count) | open chat with unread |
| 10 | chat-hover | Hovering an incoming message (hover actions / reaction bar) | hover |
| 11 | chat-menu-in | Right-click menu on someone else's message | right-click |
| 12 | chat-menu-out | Right-click menu on your own message | right-click |
| 13 | chat-reactions | Reaction picker / quick reaction bar open | from the menu or hover |
| 14 | chat-select | Message selection mode with 2 messages selected | menu → Select |
| 15 | chat-find | Find bar open with a query that has matches | ⌘F, type "bridge" or similar |
| 16 | chat-find-none | Find with no matches | type "zzqx" |
| 17 | chat-jump | Scrolled up with the jump-to-latest button visible | scroll up far |
| 18 | chat-edit-history | Edit history sheet of an edited message | menu → edit history, if available |
| 19 | chat-delete | Delete message confirmation | own message → Delete…; Cancel after |
| 20 | chat-report | Report message sheet | someone else's message → Report…; Cancel after |
| 21 | chat-empty | A conversation with no messages | Orchard Cleanup Day or empty chat if any |
| 22 | chat-narrow | Minimum window width in River Loop Weekend | `-councilState narrow-window` relaunch |
| 23 | chat-long-name | Long group name in the header | `-councilState long-names` relaunch, open Northern Ridge… |

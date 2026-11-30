# Composer states

Surface: the message composer at the bottom of an open conversation and everything that opens from it:
the field (empty, text, multi-line growth), the + attachment menu, attachments staged in the composer
(image, file, rejected), the reply and edit banners, the mention picker, the emoji / custom emoji /
sticker / GIF pickers, voice message recording, dictation, the send control, composer notices and
the states that replace the composer (pending invite, left or blocked chat). Out: the transcript
above it, the toolbar, the sidebar, Chat Info.
Light only, window 1280 × 820 pt, demo `-uiFixture showcase`, viewer Mara. Captured by GPT-6.2 Sol
(computer use) driving White Noise Dev only. `-councilState info` opens River Loop Weekend.

| # | id | State | How |
|---|---|---|---|
| 1 | comp-empty | River Loop Weekend, composer empty and focused | click the field |
| 2 | comp-text | One line typed | type |
| 3 | comp-multiline | Long text over several lines (field grown) | type / paste a long paragraph with line breaks (Option-Return) |
| 4 | comp-plus-menu | The + attachment menu open | click + |
| 5 | comp-attach-image | An image staged in the composer | + → photo/file → choose a PNG inside the run worktree (see notes) |
| 6 | comp-attach-file | A non-image file staged | + → file → choose a .md or .txt inside the run worktree |
| 7 | comp-attach-multi | Two or more attachments staged with text | add another |
| 8 | comp-reply | Replying to someone's message (reply banner) | message context menu → Reply |
| 9 | comp-edit | Editing your own message (edit banner) | your message's context menu → Edit |
| 10 | comp-mention | Typing "@" → mention picker | type @ |
| 11 | comp-emoji | Emoji picker open | the smiley button |
| 12 | comp-emoji-custom | Custom emoji / sticker / GIF tab in the picker, if present | picker tabs |
| 13 | comp-voice | Voice message recording UI (if it can start without a permission prompt; else skip) | + → Voice Message or the mic |
| 14 | comp-dm | Composer in a direct chat (Ivo Linden) with text | open DM, type |
| 15 | comp-pending-invite | Orchard Cleanup Day (pending invite): what replaces the composer | open chat |
| 16 | comp-disabled | A chat where you can't send (left / blocked / ended, if any in the demo) | Left filter or similar |
| 17 | comp-narrow | Minimum window width with text typed | `-councilState narrow-window` relaunch |

# Changelog

All notable changes to White Noise for macOS are documented here.

## 2026.12.27

### Added
- Upgraded to Stable MarmotKit 0.25.0.
- Lock White Noise with macOS authentication (Touch ID or system password).
- Account-wide Media & Files window to browse shared attachments across chats.
- Filter sidebar message search by chat, sender, and date.
- Translate composer drafts on-device with an editable preview and searchable language picker.
- Edit captions on messages with media.
- macOS Lockdown Mode support and hardened received-media decoding.

### Fixed
- Clear notifications when a chat is read or deleted, or when a profile is deleted, and clear the open transcript when a notification switches profiles.
- Ask before quitting with unsent messages, explain why a message failed to deliver or a forward was only partially sent, and note when a group change was superseded by a concurrent update.
- Reopen existing direct chats instead of opening duplicates, stop sending in direct chats the other person has left, and keep their name visible.
- Keep deleted messages deleted across chat refreshes, follow live group changes in open chats, and open chats at the first unread message after switching profiles.
- Prioritize on-screen photo loading, keep video stills when scrolling back, retry failed file downloads on demand, and send GIFs as replies when a reply draft is open.
- Improve Read Aloud for links, translations, and recordings, flatten Markdown in reply quotes, and reduce transcript redraw overhead.

## 2026.12.21

### Added
- Direct DMG distribution (`whitenoise-mac-direct`) with Developer ID notarization and Sparkle 2 automatic updates.
- Read messages aloud from the transcript, and play consecutive voice notes automatically in a conversation.
- Reply and Mark as Read actions directly from macOS notifications.
- Local encrypted disk caching for link previews.

### Fixed
- Evict shared media and link-preview caches on sign-out, unlink, and account removal.
- Keep a Show Translation link under the original message after tapping Show Original.
- Reliably dismiss the chat-list filter popover and stabilize toolbar host sizing.

## 2026.12.18

### Added
- On-demand message translation with Show Original, and on-device transcription for received audio attachments.
- Global message search powered by MDK's timeline query, plus Settings search to jump directly to controls.
- Quantum-safe readiness badge, key package details, chat encryption status, readable MLS components, and NIP-46 remote signer support.
- Double-click-to-react on message bubbles, Appearance setting, Official badges for Marmot/White Noise accounts, and Delete From This Device / Delete for Everyone on bulk message delete.
- Copy group member list as CSV in the developer section, and clearer guidance that offline recipients can miss disappearing messages.
- Upgraded to Stable MarmotKit 0.24.0.

### Fixed
- Enforce encryption-time audience for secret agent answers, harden handling of untrusted message content, and guard avatar caches against wipe repopulation.
- Restore native text selection in the composer, render Markdown `<details>` disclosure blocks (including in translations), keep the composer visible when a reply draft wraps, and keep dictation settling into its own draft across chat switches.
- Enlarge device-link confirmation buttons, make the recently-linked notice dismissible, name who ended a group on the disband row, and draw reply quotes on pending media sends.
- Fix concurrency isolation, scoped async locking, and lifecycle races across conversations, chat list search, account recovery status, and restored account scopes.
- Keep refused attachment tiles across later picks, preserve run timestamps after failed sends, start no-default confirmation alerts on Cancel, and don't treat named two-member groups as blocked DMs.

## 2026.12.09

### Added
- Native macOS UI redesign across the shell, chat list, transcript, composer, inspector, Settings, and onboarding.
- Marmot agents-in-chats v0.1.0-rc.1/rc.2 support and composer polish.
- Notifications and recovery guidance for unknown account sign-ins and compromise next steps.
- Upgraded to Stable MarmotKit 0.23.0 with external ratchet-tree references, Recovery Key v2, NIP-13 proof-of-work Welcome delivery, and multi-suite ciphersuite support.

### Fixed
- Harden device-link approval flows, stop auto-opening sheets, and keep the Chat Info panel open for its own sheets.
- Report attachment downloads in a toast with Show in Finder regardless of the selected chat, and let single-edit messages open their edit history.
- Name mentioned people in notification banners, apply nicknames across chat-list system previews, and show unnamed accounts as shortened npubs rather than hex IDs.
- Publish profiles via MDK account relays, load profile pictures through MDK only, and close decoded-cache and async task cancellation races.
- Isolate SwiftUI observation in conversations and rows, guard chat list and GIF view lifecycle races, and keep New Chat visible within sidebar width bounds.
- Localize the admin Reports sheet in the app language, open email support from Settings, and take Return off Sign Out.

## 2026.12.06

### Added
- Edit a group's image, name, and description together in one sheet.
- Collapse long message bubbles behind a Read more expander.
- Upgraded to Stable MarmotKit 0.22.0 with durable invite plans, improved preview sharing, and updated storage migrations.

### Fixed
- Mint a fresh client token when retrying a send that was refused for new members.
- Keep selectable text and Back navigation enabled in Manage Storage while an operation is running.
- Create separate direct chats with both peers as initial admins.

## 2026.12.04

### Added
- Shared web image search sheet across profile and group avatar pickers.
- Copy action in agent disclosure sheets for full output and diffs.
- Upgraded to Stable MarmotKit 0.21.0 for faster relay discovery, improved recovery pacing, and preflighted media uploads.

### Fixed
- Stop Notifications settings from hanging the app when clicked.
- Stop double-uploading outgoing media attachments to Blossom and reconcile pending outgoing bubbles smoothly.
- Create new groups with their disappearing-message timer applied in one step.
- Keep a named group's title when its other member has a custom nickname, and apply nicknames across chat-list system previews.
- Never show a sender's raw hex ID on notification banners.
- Flatten Markdown and localize system events in chat-list previews, and show the file kind rather than the raw MIME type on document bubbles.

## 2026.12.01

### Added
- Support for AI agent chats, including tool-call activity, approval and question prompts, and nested subagent threads.
- Multi-device readiness indicators and post-link chat sync status, with automatic multi-device activation powered by MarmotKit 0.20.0.

### Fixed
- Sync account profiles on sign-in, update both name fields, and hydrate linked chat peers.
- Clear delivered and pending notifications when this Mac is unlinked from an account.
- Cache decoded remote image sources and bound per-host fetch concurrency for smoother media loading.
- Remember unsupported GIF results across transcript reloads and clear cached GIFs when removing an account.
- Serialize composer draft saves per chat to prevent revision conflicts on restore.
- Keep sidebar callouts and readiness banners from expanding the split view vertically.
- Re-select a valid chat when switching accounts reopens a chat you previously left.

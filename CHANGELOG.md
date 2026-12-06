# Changelog

All notable changes to White Noise for macOS are documented here.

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

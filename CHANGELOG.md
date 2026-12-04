# Changelog

All notable changes to White Noise for macOS are documented here.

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

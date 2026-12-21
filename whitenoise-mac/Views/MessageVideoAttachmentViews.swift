import AVFoundation
import AVKit
import AppKit
import MarmotKit
import SwiftUI

enum MessageVideoAttachmentPlayerAccessibility {
    static func label(isPreparingPlayback: Bool, didFail: Bool) -> String {
        if didFail {
            return L10n.string("Retry video")
        }
        if isPreparingPlayback {
            return L10n.string("Cancel video loading")
        }
        return L10n.string("Play video")
    }
}

/// A passive first frame for both playable tiles and gallery overflow tiles.
struct MessageVideoPoster: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mediaAutoDownloadPolicy) private var autoDownloadPolicy
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let size: CGSize

    @State private var frame: NSImage?
    @State private var isVisible = false

    var body: some View {
        Group {
            if let frame {
                Image(nsImage: frame)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                WNColor.overlayTertiary
            }
        }
        .accessibilityHidden(true)
        .onTranscriptVisibilityChange { isVisible = $0 }
        .task(id: isVisible && !autoDownloadPolicy.isLockdownModeEnabled) { await loadPoster() }
    }

    /// Reads the first frame from a scratch copy of the video made for it alone, deleted as soon
    /// as the frame is read (or the read is cancelled), so the poster leaves no plaintext behind.
    private func loadPoster() async {
        guard isVisible, !autoDownloadPolicy.isLockdownModeEnabled, frame == nil else { return }
        guard let url = await MessageMediaPlaybackFileStore.fileURL(attachment: attachment, download: download)
        else { return }
        defer { MessageMediaPlaybackFileStore.remove(at: url) }
        guard !Task.isCancelled else { return }
        let maxPixelSize = max(size.width, size.height) * max(1, displayScale) * mediaThumbnailOversample
        let frame = await RetainedVideoPoster.firstFrame(of: url, maxPixelSize: maxPixelSize)
        guard !Task.isCancelled else { return }
        self.frame = frame
    }
}

#Preview("Video poster before a frame is available") {
    let attachment = MessageMediaAttachment(
        id: "preview",
        reference: MediaAttachmentReferenceFfi(
            locators: [], ciphertextSha256: "", plaintextSha256: "", nonceHex: "", fileName: "clip.mp4",
            mediaType: "video/mp4", version: .v2, sourceEpoch: 0, dim: nil, thumbhash: nil))
    MessageVideoPoster(
        download: MessageMediaDownload(data: Data(), fileName: "clip.mp4", mediaType: "video/mp4", sizeBytes: 0),
        attachment: attachment, size: CGSize(width: 180, height: 112)
    )
    .frame(width: 180, height: 112)
}

struct MessageVideoAttachmentPlayer: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let size: CGSize
    /// Opens the video in the full-window viewer. Nil draws no Full Screen button.
    var onOpenViewer: ((AVPlayer?) -> Void)? = nil

    @State private var player: AVPlayer?
    @State private var playbackURL: URL?
    @State private var isLoading = false
    @State private var didFail = false
    @State private var playbackPreparationID: UUID?
    @State private var playbackTask: Task<Void, Never>?
    @State private var endOfPlaybackObserver: NSObjectProtocol?
    @State private var isHovering = false

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        ZStack {
            // Keep the first frame mounted while AVKit is playing. Scrolling the player off and
            // back on screen can then restore the poster without reading the video a second time.
            MessageVideoPoster(download: download, attachment: attachment, size: size)
                .id(download.payload.id)
            if let player {
                VideoPlayer(player: player)
                    .frame(width: size.width, height: size.height)
                    .background(WNColor.shadow)
                VideoHoverPlayPauseButton(player: player, isHovering: isHovering)
            } else {
                Button(action: activatePlayback) {
                    playbackPlaceholder
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .accessibilityLabel(
                    MessageVideoAttachmentPlayerAccessibility.label(
                        isPreparingPlayback: isPreparingPlayback,
                        didFail: didFail
                    )
                )
            }
        }
        .frame(width: size.width, height: size.height)
        // Top-right, opposite where AVKit's own buttons start, and shown with them on hover.
        .overlay(alignment: .topTrailing) {
            if let onOpenViewer {
                MessageVideoFullScreenButton {
                    if player == nil { tearDownPlayback() }
                    onOpenViewer(player)
                }
                .padding(8)
                .opacity(isHovering ? 1 : 0)
                .allowsHitTesting(isHovering)
                .animation(.easeOut(duration: 0.12), value: isHovering)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        // Transcript rows are intentionally eager, so scrolling this tile out of the viewport
        // does not trigger onDisappear. Tear down here as well to release the player and delete
        // its decrypted playback scratch file as soon as the tile is no longer visible.
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
            guard !isVisible else { return }
            tearDownPlayback()
        }
        .onDisappear {
            tearDownPlayback()
        }
        // If this view's identity outlives a change of the attachment it renders (e.g. a
        // media grid slot flips to a different attachment, or the download's decrypted
        // payload changes), tear the player down so playback and the scratch-file cleanup
        // can never target the previous attachment's `playbackURL`. See #339.
        .onChange(of: attachment.id) { _, _ in
            resetForAttachmentChange()
        }
        .onChange(of: download.payload.id) { _, _ in
            resetForAttachmentChange()
        }
    }

    // Chrome that sits over a video frame, so it follows the other clients' media pairing rather
    // than the app surface's: the first frame where it has been read, else `overlayTertiary` for
    // the scrim (black at 50% in both appearances, since a video frame is not light or dark in a
    // way the palette can know), and `fillContentQuaternary` for everything drawn on it.
    private var playbackPlaceholder: some View {
        ZStack {
            VideoPlaybackDisc(systemName: didFail ? "arrow.clockwise" : "play.fill")

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(WNColor.fillContentQuaternary)
                    .frame(width: 42, height: 42)
                    .background(WNColor.overlayTertiary, in: Circle())
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
    }

    private func activatePlayback() {
        if isPreparingPlayback {
            tearDownPlayback()
        } else {
            playbackTask?.cancel()
            playbackTask = Task { await togglePlayback() }
        }
    }

    private func tearDownPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        stopPlayback()
    }

    private func resetForAttachmentChange() {
        didFail = false
        tearDownPlayback()
    }

    @MainActor
    private func togglePlayback() async {
        guard !Task.isCancelled else { return }

        if isPreparingPlayback {
            stopPlayback()
            return
        }

        await startPlayback()
    }

    @MainActor
    private func startPlayback() async {
        guard !Task.isCancelled else { return }

        let nextPreparationID = UUID()
        playbackPreparationID = nextPreparationID
        isLoading = true
        didFail = false
        defer {
            if playbackPreparationID == nextPreparationID {
                playbackPreparationID = nil
                isLoading = false
            }
        }

        let resolvedURL: URL?
        if let playbackURL {
            resolvedURL = playbackURL
        } else {
            resolvedURL = await MessageMediaPlaybackFileStore.fileURL(
                attachment: attachment,
                download: download
            )
        }
        guard playbackPreparationID == nextPreparationID, !Task.isCancelled else {
            // Preparation was superseded or cancelled after `fileURL` materialized a fresh
            // decrypted scratch file. `playbackURL` is still unset on this path, so the
            // teardown paths can't reclaim it — delete it here to avoid leaking plaintext.
            if let resolvedURL, resolvedURL != playbackURL {
                MessageMediaPlaybackFileStore.remove(at: resolvedURL)
            }
            return
        }
        guard let url = resolvedURL else {
            didFail = true
            return
        }
        playbackURL = url
        let next = AVPlayer.attachmentPlayer(url: url)
        player = next
        observeEndOfPlayback(for: next)
        next.play()
    }

    /// Seeks the playhead back to the start when the item plays to completion so the next tap
    /// restarts playback instead of no-op-ing on the final frame. Mirrors the audio replay fix
    /// (#118) for the separate `AVPlayer` video code path.
    private func observeEndOfPlayback(for player: AVPlayer) {
        removeEndOfPlaybackObserver()
        endOfPlaybackObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: player.currentItem,
            queue: .main
        ) { _ in
            player.seek(to: .zero)
        }
    }

    private func removeEndOfPlaybackObserver() {
        if let endOfPlaybackObserver {
            NotificationCenter.default.removeObserver(endOfPlaybackObserver)
            self.endOfPlaybackObserver = nil
        }
    }

    /// Cancels in-flight preparation, releases the player, and deletes the decrypted scratch
    /// file. Ordered so `AVPlayer` no longer references the file before it is removed.
    private func stopPlayback() {
        playbackPreparationID = nil
        isLoading = false
        removeEndOfPlaybackObserver()
        player?.pause()
        player = nil
        if let url = playbackURL {
            MessageMediaPlaybackFileStore.remove(at: url)
            playbackURL = nil
        }
    }
}

/// A bubble video's Full Screen button: opens the video in the full-window viewer, not the
/// window's native full screen. A small dark glass disc like AVKit's own inline buttons.
struct MessageVideoFullScreenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WNColor.fillContentQuaternary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .wnFloatingGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
        .help(L10n.string("Full Screen"))
        .accessibilityLabel(L10n.string("Full Screen"))
    }
}

#Preview("Video Full Screen button") {
    MessageVideoFullScreenButton {}
        .padding(24)
        .background(Color.gray)
}

enum MessageMediaPlaybackFileStore {
    /// Materializes decrypted attachment plaintext into the sandboxed playback scratch
    /// directory. Callers own the returned URL and must delete it via `remove(at:)` once
    /// the consuming action (open/playback) finishes.
    @MainActor
    static func fileURL(attachment: MessageMediaAttachment, download: MessageMediaDownload) async -> URL? {
        await materialize(attachment: attachment, download: download, forHandoff: false)
    }

    /// Like `fileURL`, but for a file handed to another app: it lives in its own directory,
    /// which the caller deletes with `MediaPlaybackTempStore.removeHandoff(at:)`.
    @MainActor
    static func handoffFileURL(attachment: MessageMediaAttachment, download: MessageMediaDownload) async -> URL? {
        await materialize(attachment: attachment, download: download, forHandoff: true)
    }

    @MainActor
    private static func materialize(
        attachment: MessageMediaAttachment,
        download: MessageMediaDownload,
        forHandoff: Bool
    ) async -> URL? {
        let resolvedFileName = download.fileName.nilIfBlank ?? attachment.fileName
        let resolvedMediaType = download.mediaType.nilIfBlank ?? attachment.mediaType
        let attachmentID = attachment.id
        let data = download.payload.data
        // Playback and posters hand the file to AVFoundation, which picks its parser from the
        // bytes, not the sender's declared type: only the containers the app plays get one.
        if !forHandoff, MediaContentSniffer.audioVisualFormat(of: data) == nil { return nil }

        return await Task.detached(priority: .utility) {
            do {
                let directory = try MediaPlaybackTempStore.directoryURL()
                if forHandoff {
                    return try MediaPlaybackTempStore.materializeHandoff(
                        data: data,
                        id: attachmentID,
                        mediaType: resolvedMediaType,
                        fileName: resolvedFileName,
                        directory: directory
                    )
                }
                return try MediaPlaybackTempStore.materialize(
                    data: data,
                    id: attachmentID,
                    mediaType: resolvedMediaType,
                    fileName: resolvedFileName,
                    directory: directory
                )
            } catch {
                return nil
            }
        }.value
    }

    static func remove(at url: URL) {
        MediaPlaybackTempStore.remove(at: url)
    }
}

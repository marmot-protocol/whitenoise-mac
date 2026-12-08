import AVFoundation
import AVKit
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

struct MessageVideoAttachmentPlayer: View {
    let download: MessageMediaDownload
    let attachment: MessageMediaAttachment
    let isOutgoing: Bool
    let sideLength: CGFloat

    @State private var player: AVPlayer?
    @State private var playbackURL: URL?
    @State private var isLoading = false
    @State private var didFail = false
    @State private var playbackPreparationID: UUID?
    @State private var playbackTask: Task<Void, Never>?
    @State private var endOfPlaybackObserver: NSObjectProtocol?

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .frame(width: sideLength, height: sideLength)
                    .background(WNColor.shadow)
            } else {
                Button(action: activatePlayback) {
                    MessageVideoPlaybackPlaceholder(
                        fileName: download.fileName.nilIfBlank ?? attachment.fileName,
                        didFail: didFail,
                        isLoading: isLoading,
                        sideLength: sideLength
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    MessageVideoAttachmentPlayerAccessibility.label(
                        isPreparingPlayback: isPreparingPlayback,
                        didFail: didFail
                    )
                )
            }
        }
        .frame(width: sideLength, height: sideLength)
        .contentShape(Rectangle())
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
        let next = AVPlayer(url: url)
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

/// Chrome that sits over a video frame, following the other clients' media pairing rather than
/// the app surface's: `overlayTertiary` for the scrim (black at 50% in both appearances, since
/// a video frame is not light or dark in a way the palette can know) and `fillContentQuaternary`
/// for everything drawn on it.
private struct MessageVideoPlaybackPlaceholder: View {
    let fileName: String
    let didFail: Bool
    let isLoading: Bool
    let sideLength: CGFloat

    var body: some View {
        ZStack {
            WNColor.overlayTertiary
            Image(systemName: didFail ? "arrow.clockwise" : "play.fill")
                .font(.title2.weight(.bold))
                .foregroundStyle(WNColor.fillContentQuaternary)
                .frame(width: 48, height: 48)
                .background(WNColor.overlayTertiary, in: Circle())

            VStack {
                Spacer()
                Text(fileName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentQuaternary.opacity(0.86))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(WNColor.fillContentQuaternary)
                    .frame(width: 42, height: 42)
                    .background(WNColor.overlayTertiary, in: Circle())
            }
        }
        .frame(width: sideLength, height: sideLength)
        .contentShape(Rectangle())
    }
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

#if DEBUG
    #Preview("Video playback placeholder") {
        HStack(spacing: 12) {
            MessageVideoPlaybackPlaceholder(fileName: "clip.mp4", didFail: false, isLoading: false, sideLength: 160)
            MessageVideoPlaybackPlaceholder(fileName: "clip.mp4", didFail: false, isLoading: true, sideLength: 160)
            MessageVideoPlaybackPlaceholder(fileName: "clip.mp4", didFail: true, isLoading: false, sideLength: 160)
        }
        .padding()
        .background(WNColor.backgroundPrimary)
    }
#endif

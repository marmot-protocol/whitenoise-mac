import Foundation
import MarmotKit
import OSLog

/// A failed download can have two causes that need different
/// fixes — a fetch that never resolved (core/relay) versus a write the sandbox refused. Both are
/// logged so a report of "it says it couldn't download" is diagnosable from Console. Which of the
/// two it was is public; the error text itself is private, since neither the core nor Foundation
/// promises to keep a file name out of it.
private let mediaDownloadLogger = Logger(subsystem: "com.whitenoise.media", category: "MediaDownload")

/// What one finished download gesture saved and how many of its attachments it could not.
///
/// The saved files themselves rather than a count, so the notice that reports them can reveal them
/// in Finder.
nonisolated struct MediaDownloadResult: Equatable {
    let savedFileURLs: [URL]
    let failedCount: Int

    var savedCount: Int { savedFileURLs.count }
    var hasFailures: Bool { failedCount > 0 }
}

@MainActor
extension WorkspaceState {
    /// Re-read the stored folder for the Storage settings row. Mirrors `refreshMediaCacheFootprint()`:
    /// the value is only needed while that pane is open.
    func refreshMediaDownloadDestinationPath() {
        mediaDownloadDestinationPath = mediaDownloadDestinationStore.defaultFolderURL?
            .path(percentEncoded: false)
    }

    /// Settings entry point for changing the folder. Cancelling leaves the previous grant alone.
    func changeMediaDownloadDestination() {
        guard let picked = mediaDownloadPanels.chooseFolder(mediaDownloadDestinationStore.defaultFolderURL)
        else { return }
        mediaDownloadDestinationStore.store(picked)
        refreshMediaDownloadDestinationPath()
    }

    /// Whether a download gesture is running on this message.
    ///
    /// Deliberately per message rather than per attachment: it is the double-click guard, and the
    /// bubble's action takes every attachment at once, so the message is the unit the gesture
    /// works in. The gallery's single-photo button shares the lock, which means saving one photo
    /// briefly disables the button for the next — the cost of never writing two copies of the same
    /// file.
    func isDownloadingMediaAttachments(for message: MessageItem) -> Bool {
        mediaDownloadingMessageIds.contains(message.id)
    }

    /// Download `attachments` to where the user says and report the outcome.
    ///
    /// Returns the files it saved and how many attachments it could not, for the control that
    /// started it and the download notice to show; `nil` when nothing ran — another gesture on this
    /// message is still going, or the user cancelled the panel.
    ///
    /// Where is the default folder — Downloads, or the one picked in Storage settings (or by the
    /// panel when the default could not be opened) — unless the user has turned on "Always ask
    /// where to save", which asks every time: Save As for one file, a folder for several.
    ///
    /// One gesture per message at a time: the gallery's single-attachment button and the bubble's
    /// download-everything button both target the same message, and a double click should not
    /// leave two copies of the same photo in that folder. Writes across *different* messages are
    /// serialized a level down, by `MediaDownloadWriter`.
    @discardableResult
    func downloadMediaAttachments(
        _ attachments: [MessageMediaAttachment], for message: MessageItem
    ) async -> MediaDownloadResult? {
        guard !attachments.isEmpty, !mediaDownloadingMessageIds.contains(message.id) else { return nil }
        mediaDownloadingMessageIds.insert(message.id)
        defer { mediaDownloadingMessageIds.remove(message.id) }

        // No destination means the user closed the panel without choosing. That is a cancelled
        // gesture, not a failure — no notice, nothing written.
        guard let destination = resolveMediaDownloadDestination(for: attachments, of: message) else { return nil }
        defer { if case .folder(let access) = destination { access.release() } }

        let accountId = activeAccountId
        var savedFileURLs: [URL] = []
        var failedCount = 0
        for attachment in attachments {
            guard let download = await resolvedMediaDownload(attachment, for: message, accountId: accountId)
            else {
                mediaDownloadLogger.error(
                    """
                    Attachment could not be fetched for download: \
                    \(self.mediaDownloadFailureDetail(attachment, for: message), privacy: .public) \
                    reason=\(self.mediaDownloadFailureReason(attachment, for: message), privacy: .private)
                    """
                )
                failedCount += 1
                continue
            }
            do {
                switch destination {
                case .file(let url):
                    try await MediaDownloadWriter.shared.replace(download.payload.data, at: url)
                    savedFileURLs.append(url)
                case .folder(let access):
                    // The core's own name for the file wins over the timeline's: it is what the
                    // sender uploaded, and the timeline reference can carry a blank one.
                    let fileName = download.fileName.nilIfBlank ?? attachment.fileName
                    savedFileURLs.append(
                        try await MediaDownloadWriter.shared.write(
                            download.payload.data, fileName: fileName, into: access.url))
                }
            } catch {
                // Private for the same reason as the fetch reason above: a write error names the
                // file it could not write, and that is the destination path and the sender's own
                // file name.
                mediaDownloadLogger.error(
                    "Attachment fetched but could not be written: \(error.localizedDescription, privacy: .private)"
                )
                failedCount += 1
            }
        }

        return MediaDownloadResult(savedFileURLs: savedFileURLs, failedCount: failedCount)
    }

    /// Where one download gesture writes. `nil` means the user cancelled.
    ///
    /// Asking happens before anything is fetched, so a cancelled panel costs no download. Save As
    /// offers the core's name for the file when the tile has already loaded it — the name the row
    /// shows and the folder path writes — and the timeline's otherwise.
    private func resolveMediaDownloadDestination(
        for attachments: [MessageMediaAttachment],
        of message: MessageItem
    ) -> MediaDownloadTarget? {
        if mediaDownloadDestinationStore.alwaysAsksWhereToSave {
            // Both panels open in the default folder, so accepting one as offered lands there.
            let defaultFolder = mediaDownloadDestinationStore.defaultFolderURL
            if attachments.count == 1 {
                let attachment = attachments[0]
                var loaded: MessageMediaDownload?
                if case .loaded(let download) = mediaDownloadStateStore(for: message, attachment: attachment).state {
                    loaded = download
                }
                let suggestedName = MediaFileDownloader.suggestedFileName(
                    loaded?.fileName.nilIfBlank ?? attachment.reference.fileName,
                    mediaType: loaded?.mediaType ?? attachment.reference.mediaType)
                return mediaDownloadPanels.chooseFile(suggestedName, defaultFolder)
                    .map(MediaDownloadTarget.file)
            }
            // A folder picked for one gesture is not remembered: the user asked to be asked. The
            // panel's grant lasts for the app's lifetime, so there is nothing to release.
            return mediaDownloadPanels.chooseFolder(defaultFolder).map {
                .folder(MediaDownloadDestinationAccess(url: $0, isSecurityScoped: false))
            }
        }
        if let stored = mediaDownloadDestinationStore.resolveDestination() {
            return .folder(stored)
        }
        guard let picked = mediaDownloadPanels.chooseFolder(mediaDownloadDestinationStore.defaultFolderURL)
        else { return nil }
        mediaDownloadDestinationStore.store(picked)
        refreshMediaDownloadDestinationPath()
        // Use the panel's URL directly rather than re-resolving the bookmark just written: the
        // panel already granted access for this launch, and a freshly picked folder is not a
        // security-scoped resource this code opened, so it must not be closed either.
        return .folder(MediaDownloadDestinationAccess(url: picked, isSecurityScoped: false))
    }

    /// Non-identifying detail for the fetch-failure log line: which terminal state the store was
    /// left in, plus whether this was our own upload, since a sender downloading their own
    /// attachment resolves the media secret through a different path in the core than a received
    /// one. No file names, no bytes, and no text the core wrote — see
    /// `mediaDownloadFailureReason`.
    func mediaDownloadFailureDetail(
        _ attachment: MessageMediaAttachment,
        for message: MessageItem
    ) -> String {
        let state = mediaDownloadStateStore(for: message, attachment: attachment).state
        return "state=\(state.logLabel) outgoing=\(message.isOutgoing) kind=\(String(describing: attachment.kind))"
    }

    /// The core's own words for why the fetch failed, which is what makes a report diagnosable —
    /// and which nothing constrains to be free of the file name or the URL it was fetched from.
    /// Logged privately for that reason; the public half of the line is
    /// `mediaDownloadFailureDetail`.
    func mediaDownloadFailureReason(
        _ attachment: MessageMediaAttachment,
        for message: MessageItem
    ) -> String {
        guard case .failed(let reason) = mediaDownloadStateStore(for: message, attachment: attachment).state
        else {
            return "none"
        }
        return reason
    }
}

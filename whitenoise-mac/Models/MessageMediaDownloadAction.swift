import Foundation

/// The "download this message's attachments" gesture, as one value the three entry points share.
///
/// The hover strip, the right-click menu and the image gallery all offer downloading, and they have
/// to agree on when it is possible, what it is called, and whether one is already running — three
/// copies of that is how they come to disagree. Failing to initialize *is* the capability check, so
/// a call site that forgets to ask cannot render a control that does nothing.
@MainActor
struct MessageMediaDownloadAction {
    /// What to call the gesture, phrased for the number of files it will actually save.
    let title: String
    /// The title in a menu: with an ellipsis when "Always ask where to save" is on, because a save
    /// panel follows the choice (M-30).
    let menuTitle: String
    /// Whether this message already has a download running. One gesture per message: a second
    /// click must not leave two copies of the same photo in the folder.
    let isInFlight: Bool
    let perform: @MainActor () -> Void
    /// The same gesture, awaited: whether every file was saved, `nil` when nothing ran (another
    /// download on this message, or a cancelled panel). The hover strip shows it briefly (E06).
    let run: @MainActor () async -> Bool?

    /// Every attachment on the message — the hover strip and the right-click menu.
    init?(message: MessageItem, workspace: WorkspaceState) {
        self.init(message: message, attachments: message.contentMediaAttachments, workspace: workspace)
    }

    /// A chosen subset: the gallery saves the photo on screen, not the whole message.
    init?(message: MessageItem, attachments: [MessageMediaAttachment], workspace: WorkspaceState) {
        guard message.canDownloadMediaAttachments, !attachments.isEmpty else { return nil }
        title = MessageItem.mediaDownloadActionTitle(forAttachmentCount: attachments.count)
        if workspace.mediaDownloadDestinationStore.alwaysAsksWhereToSave {
            menuTitle =
                attachments.count > 1
                ? L10n.string("Download attachments…")
                : L10n.string("Download…")
        } else {
            menuTitle = title
        }
        isInFlight = workspace.isDownloadingMediaAttachments(for: message)
        let download: @MainActor () async -> Bool? = {
            let accountID = workspace.activeAccountId
            return await workspace.downloadMediaAttachments(attachments, for: message) { saved, failed in
                guard workspace.activeAccountId == accountID, workspace.selection == .chat(message.groupIdHex)
                else { return }
                let failure = L10n.plural("%lld files couldn't be downloaded", Int64(failed))
                let savedCount = L10n.plural("%lld files downloaded", Int64(saved))
                workspace.chatActionAlert = ChatActionAlert(
                    title: L10n.string("Download"),
                    message: saved == 0 ? failure : [savedCount, failure].joined(separator: "\n"))
            }
        }
        run = download
        perform = { Task { await download() } }
    }
}

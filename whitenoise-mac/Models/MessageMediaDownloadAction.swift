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
    ///
    /// `notices` is the account's download toast (`\.mediaDownloadNotices`). Every entry point
    /// reports there, whatever chat is selected when the gesture finishes: the menu and the gallery
    /// have no control of their own to show the outcome in, and only the toast offers Show in
    /// Finder.
    init?(message: MessageItem, workspace: WorkspaceState, notices: MediaDownloadNoticesViewModel?) {
        self.init(
            message: message, attachments: message.contentMediaAttachments, workspace: workspace, notices: notices)
    }

    /// A chosen subset: the gallery saves the photo on screen, not the whole message.
    init?(
        message: MessageItem,
        attachments: [MessageMediaAttachment],
        workspace: WorkspaceState,
        notices: MediaDownloadNoticesViewModel?
    ) {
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
            guard let result = await workspace.downloadMediaAttachments(attachments, for: message) else { return nil }
            // Named from the account the gesture started in, looked up once it ends: a large
            // download can outlast the chat being selected, and a direct chat's peer name can
            // arrive meanwhile. `notices` belongs to that account's scope, so a switch to another
            // account discards the notice along with it.
            let chat = accountID.flatMap {
                workspace.chatItem(accountId: $0, chatId: message.groupIdHex)?.confirmationSubject
            }
            notices?.report(result, chatId: message.groupIdHex, chat: chat)
            return !result.hasFailures
        }
        run = download
        perform = { Task { await download() } }
    }
}

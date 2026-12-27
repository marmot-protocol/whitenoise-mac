import Foundation
import MarmotKit

/// What the pickers behind the composer's `+` send: a GIF, a sticker or a poll.
///
/// Each goes out on the reply that is open in its conversation and uses that reply up, as a text
/// send does. The typed draft stays.
@MainActor
struct ComposerPickerSend {
    let workspace: WorkspaceState
    let conversation: ConversationViewModel

    /// A GIF goes out as its GIPHY text envelope, so this is an ordinary durable text send.
    func gif(_ media: RemoteGiphyMedia) async throws {
        try await onOpenReply { try await conversation.sendText(media.wireText, replyingTo: $0) }
    }

    func sticker(_ sticker: StickerFfi) async throws {
        try await onOpenReply {
            try await conversation.stickers?.send(sticker, groupIdHex: conversation.groupIdHex, replyingTo: $0)
        }
    }

    func poll(_ submission: PollDraft.Submission) async throws {
        try await onOpenReply { try await conversation.createPoll(submission, replyingTo: $0) }
    }

    /// Closes the reply once it is sent, in its own conversation: another one may be selected by
    /// then. A reply opened there in the meantime stays.
    private func onOpenReply(_ send: (_ targetMessageId: String?) async throws -> Void) async throws {
        let draft = WorkspaceState.ComposerDraftKey(
            accountId: conversation.account.id, chatId: conversation.groupIdHex)
        let reply = workspace.replyDraftContextByConversation[draft]?.targetMessageId
        try await send(reply)
        guard let reply, workspace.replyDraftContextByConversation[draft]?.targetMessageId == reply else { return }
        workspace.replyDraftContextByConversation[draft] = nil
        workspace.composerDraftDidChange(for: draft)
    }
}

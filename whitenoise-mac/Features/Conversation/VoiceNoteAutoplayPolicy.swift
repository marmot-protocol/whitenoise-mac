import Foundation

/// Identifies a single audio attachment within a conversation's timeline.
nonisolated struct VoicePlaybackItemID: Hashable, Sendable {
    let messageId: String
    let attachmentId: String
}

/// Chronological classification of a timeline row for consecutive voice-note autoplay.
nonisolated enum VoiceNoteTimelineEntry: Equatable, Sendable {
    /// Group system events do not interrupt a contiguous run of voice notes.
    case system
    /// One or more eligible, non-rejected audio attachments in a voice-note message.
    case voiceNotes(messageId: String, attachmentIDs: [String])
    /// Any ordinary content, deleted, or ineligible row that terminates a voice-note run.
    case otherContent(messageId: String)
}

/// Pure chronological policy deciding which voice note, if any, plays after natural completion.
nonisolated enum VoiceNoteAutoplayPolicy {
    static func entries(
        from messages: [MessageItem],
        deletedMessageIDs: Set<String> = []
    ) -> [VoiceNoteTimelineEntry] {
        messages.map { entry(for: $0, deletedMessageIDs: deletedMessageIDs) }
    }

    static func entry(
        for message: MessageItem,
        deletedMessageIDs: Set<String> = []
    ) -> VoiceNoteTimelineEntry {
        if message.presentation == .groupSystem, !message.isDeleted, !deletedMessageIDs.contains(message.id) {
            return .system
        }
        guard
            message.presentation == .chat,
            !message.isDeleted,
            !deletedMessageIDs.contains(message.id),
            message.invalidationStatus == nil,
            message.trimmedBody.isEmpty,
            message.remoteGiphyMedia == nil,
            message.sticker == nil,
            message.poll == nil,
            !hasAgentContent(message.agent),
            message.unsupportedEvent == nil,
            !message.contentMediaAttachments.isEmpty
        else {
            return .otherContent(messageId: message.id)
        }

        let attachments = message.contentMediaAttachments
        guard attachments.allSatisfy({ $0.kind == .audio && $0.rejectionMessage == nil }) else {
            return .otherContent(messageId: message.id)
        }
        return .voiceNotes(messageId: message.id, attachmentIDs: attachments.map(\.id))
    }

    private static func hasAgentContent(_ agent: MessageAgentContext?) -> Bool {
        guard let agent else { return false }
        return agent.item != nil || agent.isUnreadableItem || agent.isAgentWords
    }

    /// Returns the next eligible voice note immediately following `current` in chronological order,
    /// skipping only `.system` rows and stopping on any `.otherContent` row or end of timeline.
    static func nextItem(
        after current: VoicePlaybackItemID,
        in entries: [VoiceNoteTimelineEntry]
    ) -> VoicePlaybackItemID? {
        for (index, entry) in entries.enumerated() {
            guard case .voiceNotes(let messageId, let attachmentIDs) = entry,
                messageId == current.messageId,
                let attachmentIndex = attachmentIDs.firstIndex(of: current.attachmentId)
            else { continue }

            let nextAttachmentIndex = attachmentIndex + 1
            if nextAttachmentIndex < attachmentIDs.count {
                return VoicePlaybackItemID(
                    messageId: messageId,
                    attachmentId: attachmentIDs[nextAttachmentIndex]
                )
            }

            for subsequent in entries.dropFirst(index + 1) {
                switch subsequent {
                case .system:
                    continue
                case .voiceNotes(let nextMessageId, let nextAttachmentIDs):
                    guard let firstAttachmentID = nextAttachmentIDs.first else { return nil }
                    return VoicePlaybackItemID(messageId: nextMessageId, attachmentId: firstAttachmentID)
                case .otherContent:
                    return nil
                }
            }
            return nil
        }
        return nil
    }
}

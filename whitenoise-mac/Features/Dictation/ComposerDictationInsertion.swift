import SwiftUI

/// The words dictation has written into one draft (M-194): where they go, how much of the field
/// they cover now, and the draft as it stood after the last write, so a change made by anyone else
/// is noticed.
struct ComposerDictationInsertion {
    let draftKey: WorkspaceState.ComposerDraftKey
    /// The draft when dictation started.
    let base: String
    /// The caret or selection the words replace, in `base`.
    let range: NSRange
    /// How much of the field, from `range.location`, holds dictation's words (the selection, until
    /// the first write).
    var writtenLength: Int
    var expectedDraft: ComposerEditorText
    var pendingID: UUID?
    var pendingLength = 0
    var waitingText: String?
    /// The final words are on their way; the write that lands them ends the insertion.
    var isFinishing = false

    let originalMentions: [ComposerMentionSelection]
    /// The message being edited when dictation started, or nil for a new message.
    let editedMessageID: String?
    /// The run these words belong to. Weak: the run's target keeps this insertion as its last
    /// state, so a strong reference back would keep every run's target, text and mentions alive.
    /// The panel and the run's result callbacks hold the target until delivery ends.
    weak var attempt: ComposerDictationSettleTarget?

    init(
        draftKey: WorkspaceState.ComposerDraftKey, base: String, range: NSRange,
        originalMentions: [ComposerMentionSelection], editedMessageID: String? = nil,
        attempt: ComposerDictationSettleTarget? = nil
    ) {
        self.originalMentions = originalMentions
        self.editedMessageID = editedMessageID
        self.attempt = attempt
        self.draftKey = draftKey
        self.base = base
        self.range = range
        writtenLength = range.length
        expectedDraft = ComposerEditorText(base)
    }
}

/// One dictation run's last insertion, kept apart from the field: when the person stops in one
/// chat and moves to another before recognition finishes, the final words still land in the draft
/// they were spoken into, with its reply or edit, never in the editor on screen.
@MainActor
final class ComposerDictationSettleTarget {
    var insertion: ComposerDictationInsertion?

    /// Puts `transcript` in place of what the run last wrote into its draft. A draft that changed
    /// since, an edit that ended or moved to another message, or an account that is no longer
    /// active leaves the draft as it is, for the person to review; nothing is ever sent.
    static func settle(_ transcript: String, insertion: ComposerDictationInsertion, in workspace: WorkspaceState) {
        let key = insertion.draftKey
        guard workspace.activeAccountId == key.accountId,
            workspace.editingMessageContextByConversation[key]?.targetMessageId == insertion.editedMessageID,
            let outcome = DictationDraftSettlement.settle(
                transcript,
                base: insertion.base,
                range: insertion.range,
                writtenLength: insertion.writtenLength,
                expectedDraft: insertion.expectedDraft.string,
                storedDraft: workspace.draftTextByConversation[key] ?? "",
                mentions: workspace.composerMentionSelectionsByConversation[key] ?? [],
                originalMentions: insertion.originalMentions
            )
        else { return }
        workspace.draftTextByConversation[key] = outcome.text.isEmpty ? nil : outcome.text
        workspace.composerMentionSelectionsByConversation[key] =
            outcome.text.isEmpty || outcome.mentions.isEmpty ? nil : outcome.mentions
        workspace.composerDraftDidChange(for: key)
    }
}

import MarmotKit
import SwiftUI

/// Shared mutable state between `ConversationComposerControls` (inside the footer) and
/// `ConversationComposerOverlays` (floating over the transcript). Observed only by those two leaf
/// scopes so composer interactions never invalidate `ConversationView.body`.
@MainActor
@Observable
final class ComposerPanelState {
    var isComposerEmojiPickerPresented = false
    /// The words dictation has written into the field so far; nil while not dictating.
    var dictationInsertion: ComposerDictationInsertion? {
        didSet {
            // The last state of the run, kept for words that finish settling after the chat has
            // gone away; clearing the field's insertion leaves it as it was.
            if let dictationInsertion, dictationInsertion.attempt === dictationSettleTarget {
                dictationSettleTarget?.insertion = dictationInsertion
            }
        }
    }
    /// Where the current run's words land if the chat goes away while they settle.
    @ObservationIgnored private var dictationSettleTarget: ComposerDictationSettleTarget?
    var composerEmojiInsertion: ComposerEmojiInsertion?
    var composerMentionContext: ComposerMentionContext?
    /// The picker row Tab or Return would take. Back to the top whenever the "@query" changes.
    var mentionHighlightIndex = 0
    var composerMentionInsertion: ComposerMentionInsertion?
    var composerSlashContext: ComposerSlashCommandContext?
    /// The slash-command row Tab or Return would take. Resets whenever the "/query" changes.
    var slashHighlightIndex = 0
    /// Whether the emoji panel opened from the + menu's Custom Emoji, scrolled to them.
    var composerEmojiPickerStartsAtCustom = false
    var emojiButtonAnchor = ComposerControlAnchor()
    var attachmentButtonAnchor = ComposerControlAnchor()
    var isComposerExpanded = false
    var isHoveringComposerField = false
    /// The pointer over the draft's text, which SwiftUI's hover cannot see (an AppKit text view).
    var isHoveringComposerText = false
    /// The pointer is on the expand pill, which stands over the field's top edge: it keeps the
    /// pill up while the pointer moves from the field onto it.
    var isHoveringExpandPill = false
    /// The pill stays up a moment after the pointer leaves the field and the pill, so it survives
    /// the strip between the text and the field's top edge that neither hover sees.
    var isExpandPillShown = false
    /// The macOS 26 `+` menu's entries while it is open (nil when closed), drawn over the whole
    /// conversation because the footer that holds the `+` clips what grows out of it.
    var attachmentMenuOptions: [ComposerAttachmentOption]?
    var attachmentMenuHighlight: ComposerAttachmentOption?
    var attachmentMenuChoice: ComposerAttachmentOption?
    /// Measured height of the composer input row (excluding `AgentActivityBar` and upper notices),
    /// so completion pickers float directly above the text input.
    var composerFieldHeight: CGFloat = MessagesLayout.composerControlSize
    /// Where the field's caret is, read when dictation starts. Not observed: it changes with every
    /// caret move and nothing redraws from it.
    @ObservationIgnored let composerCaret = ComposerCaretTracker()
    let composerTextScroll = ComposerTextScroll()

    func dismissAttachmentMenu() {
        attachmentMenuOptions = nil
        attachmentMenuHighlight = nil
        attachmentMenuChoice = nil
    }

    func closeAttachmentMenu() {
        attachmentMenuHighlight = nil
        withAnimation(.snappy(duration: 0.24)) { attachmentMenuOptions = nil }
    }

    func openComposerEmojiPicker(atCustomEmoji: Bool, canShow: Bool) {
        guard canShow else { return }
        composerEmojiPickerStartsAtCustom = atCustomEmoji
        isComposerEmojiPickerPresented = true
    }

    func closeComposerEmojiPicker() {
        guard isComposerEmojiPickerPresented else { return }
        isComposerEmojiPickerPresented = false
        composerCaret.focusPreservingSelection()
    }

    func reset(in workspace: WorkspaceState, model: ConversationViewModel) {
        composerEmojiInsertion = nil
        cancelDictation(in: workspace, model: model, restoringDraft: false)
        isComposerEmojiPickerPresented = false
        isComposerExpanded = false
        composerCaret.reset()
        dismissAttachmentMenu()
        composerMentionContext = nil
        composerMentionInsertion = nil
        composerSlashContext = nil
        slashHighlightIndex = 0
    }

    func mentionCandidates(
        for context: ComposerMentionContext,
        in workspace: WorkspaceState,
        model: ConversationViewModel,
        avatarAssets: AvatarAssetStore
    ) -> [ComposerMentionCandidate] {
        workspace.mentionCandidates(
            matching: context.query,
            projectedIdentities: model.snapshot?.identities ?? [],
            avatarBytesByReference: avatarAssets.bytesByReference
        )
    }

    func highlightedMentionIndex(in candidates: [ComposerMentionCandidate]) -> Int {
        min(mentionHighlightIndex, max(candidates.count - 1, 0))
    }

    func highlightedSlashIndex(in candidates: [AgentSlashCommandCandidate]) -> Int {
        min(slashHighlightIndex, max(candidates.count - 1, 0))
    }

    @discardableResult
    func insertSlashCommand(
        _ candidate: AgentSlashCommandCandidate,
        for context: ComposerSlashCommandContext,
        isDirectChat: Bool,
        in workspace: WorkspaceState
    ) -> Bool {
        guard workspace.selectedComposerDraftKey != nil else { return false }
        let payload = candidate.insertion(
            isDirectChat: isDirectChat,
            followedByWhitespace: context.followedByWhitespace,
            existingMentions: workspace.composerMentionSelections,
            existingDraft: workspace.draftText
        )
        var insertion = makeInsertion(
            emoji: payload.text,
            range: context.tokenRange,
            in: workspace
        )
        insertion.requestsFocus = true
        insertion.addedMention = payload.mention
        composerEmojiInsertion = insertion
        composerSlashContext = nil
        return true
    }

    @discardableResult
    func prependSlashCommand(
        commandName: String,
        agentAccountIdHex: String,
        candidates: [AgentSlashCommandCandidate],
        isDirectChat: Bool,
        in workspace: WorkspaceState
    ) -> Bool {
        guard workspace.selectedComposerDraftKey != nil else { return false }
        let agentKey = agentAccountIdHex.lowercased()
        let candidate =
            candidates.first {
                $0.agentAccountIdHex == agentKey
                    && $0.command.name.caseInsensitiveCompare(commandName) == .orderedSame
            }
            ?? AgentSlashCommandCandidate(
                id: "\(agentKey)|\(commandName.lowercased())",
                command: AgentCommand(name: commandName),
                agentAccountIdHex: agentKey,
                agentDisplayName: "",
                agentNpub: nil,
                agentName: nil
            )
        let payload = candidate.insertion(
            isDirectChat: isDirectChat,
            followedByWhitespace: false,
            existingMentions: workspace.composerMentionSelections,
            existingDraft: workspace.draftText
        )
        var insertion = makeInsertion(
            emoji: payload.text,
            range: NSRange(location: 0, length: 0),
            in: workspace
        )
        insertion.requestsFocus = true
        insertion.addedMention = payload.mention
        composerEmojiInsertion = insertion
        composerSlashContext = nil
        return true
    }

    @discardableResult
    func insertMention(
        _ candidate: ComposerMentionCandidate,
        for context: ComposerMentionContext,
        in workspace: WorkspaceState
    ) -> Bool {
        guard let draftKey = workspace.selectedComposerDraftKey else { return false }
        composerMentionInsertion = ComposerMentionInsertion(
            scope: draftKey,
            context: context,
            candidate: candidate
        )
        composerMentionContext = nil
        return true
    }

    func makeInsertion(
        emoji: String,
        range: NSRange? = nil,
        in workspace: WorkspaceState
    ) -> ComposerEmojiInsertion {
        ComposerEmojiInsertion(
            emoji: emoji, range: range, draftKey: workspace.selectedComposerDraftKey,
            editedMessageID: workspace.editingMessageContext?.targetMessageId,
            expectedText: ComposerEditorText(workspace.draftText), requestsFocus: range == nil
        )
    }

    func validateInsertion(
        _ insertion: ComposerEmojiInsertion,
        editorText: String,
        in workspace: WorkspaceState,
        model: ConversationViewModel
    ) -> Bool {
        guard composerEmojiInsertion?.id == insertion.id else { return false }
        guard let key = insertion.draftKey, key == workspace.selectedComposerDraftKey,
            insertion.editedMessageID == workspace.editingMessageContext?.targetMessageId,
            insertion.expectedText == ComposerEditorText(workspace.draftText),
            insertion.expectedText == ComposerEditorText(editorText)
        else {
            composerEmojiInsertion = nil
            cancelDictation(in: workspace, model: model, restoringDraft: false)
            return false
        }
        return true
    }

    func startDictation(in workspace: WorkspaceState, model: ConversationViewModel) {
        guard let draftKey = workspace.selectedComposerDraftKey else { return }
        composerCaret.focusPreservingSelection()
        let base = workspace.draftText
        let target = ComposerDictationSettleTarget()
        dictationSettleTarget = target
        dictationInsertion = ComposerDictationInsertion(
            draftKey: draftKey, base: base, range: composerCaret.selection(in: base),
            originalMentions: workspace.composerMentionSelections,
            editedMessageID: workspace.editingMessageContext?.targetMessageId, attempt: target)
        let settleAway: (DictationResult) -> Void = { [weak workspace] result in
            guard let workspace, let insertion = target.insertion else { return }
            ComposerDictationSettleTarget.settle(result.text, insertion: insertion, in: workspace)
        }
        model.dictation.begin(
            localeIdentifiers: DictationLanguages.candidates,
            restoreDraft: { [weak self, weak workspace, weak model] in
                guard let self, let workspace, let model else { return }
                self.cancelDictation(in: workspace, model: model, restoringDraft: true)
            },
            settleAway: settleAway,
            onFinish: { [weak self, weak workspace, weak model] result in
                guard let workspace else { return }
                // The field may already have moved to another chat, its insertion gone with it,
                // before this chat's model was released: the words still belong to this draft.
                guard let self, let model, let insertion = self.dictationInsertion, insertion.attempt === target,
                    insertion.draftKey == workspace.selectedComposerDraftKey
                else {
                    settleAway(result)
                    return
                }
                self.writeDictation(result.text, isFinal: true, in: workspace, model: model)
            })
    }

    func writeDictation(
        _ text: String,
        isFinal: Bool = false,
        in workspace: WorkspaceState,
        model: ConversationViewModel
    ) {
        guard var insertion = dictationInsertion else { return }
        guard isFinal || (model.dictation.isActive && !insertion.isFinishing) else { return }
        if isFinal { insertion.isFinishing = true }
        guard insertion.pendingID == nil else {
            insertion.waitingText = text
            dictationInsertion = insertion
            return
        }
        guard workspace.selectedComposerDraftKey == insertion.draftKey else {
            // Another chat is selected: words the person already stopped keep settling into
            // their own draft.
            dictationInsertion = nil
            model.dictation.leave()
            return
        }
        guard ComposerEditorText(workspace.draftText) == insertion.expectedDraft else {
            dictationInsertion = nil
            model.dictation.cancel()
            return
        }
        let dictated = DictationTextMerge.insertion(of: text, into: insertion.base, replacing: insertion.range)
        let words = dictated ?? (insertion.base as NSString).substring(with: insertion.range)
        var write = makeInsertion(
            emoji: words,
            range: NSRange(location: insertion.range.location, length: insertion.writtenLength),
            in: workspace
        )
        if dictated == nil { write.restoredMentions = insertion.originalMentions }
        insertion.pendingID = write.id
        insertion.pendingLength = (words as NSString).length
        dictationInsertion = insertion
        composerEmojiInsertion = write
    }

    func dictationInsertionApplied(_ id: UUID, in workspace: WorkspaceState, model: ConversationViewModel) {
        guard var insertion = dictationInsertion, insertion.pendingID == id else { return }
        insertion.pendingID = nil
        insertion.writtenLength = insertion.pendingLength
        insertion.expectedDraft = ComposerEditorText(workspace.draftText)
        let waiting = insertion.waitingText
        insertion.waitingText = nil
        dictationInsertion = insertion
        if let waiting {
            writeDictation(waiting, isFinal: insertion.isFinishing, in: workspace, model: model)
        } else if insertion.isFinishing {
            dictationInsertion = nil
        }
    }

    func cancelDictation(in workspace: WorkspaceState, model: ConversationViewModel, restoringDraft: Bool) {
        guard var insertion = dictationInsertion else {
            if model.dictation.isActive { model.dictation.cancel() }
            return
        }
        dictationInsertion = nil
        if !restoringDraft, workspace.selectedComposerDraftKey != insertion.draftKey {
            // The chat changed: a run already stopped settles into its own draft.
            model.dictation.leave()
        } else {
            model.dictation.cancel()
        }
        if let pendingID = insertion.pendingID, composerEmojiInsertion?.id == pendingID {
            composerEmojiInsertion = nil
        }
        guard restoringDraft,
            workspace.selectedComposerDraftKey == insertion.draftKey,
            ComposerEditorText(workspace.draftText) == insertion.expectedDraft,
            insertion.expectedDraft != ComposerEditorText(insertion.base)
                || workspace.composerMentionSelections != insertion.originalMentions
        else { return }
        insertion.pendingID = nil
        insertion.waitingText = nil
        dictationInsertion = insertion
        writeDictation("", isFinal: true, in: workspace, model: model)
    }

    /// The field is going away with the chat still selected (a window closing, the conversation
    /// unmounting). A run already stopped settles into its draft; one still listening is cancelled.
    func leaveDictation(in workspace: WorkspaceState, model: ConversationViewModel) {
        dictationInsertion = nil
        model.dictation.leave()
    }

    func isFinishingDictation(in model: ConversationViewModel) -> Bool {
        model.dictation.state == .finishing || dictationInsertion?.isFinishing == true
    }
}

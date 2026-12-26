import SwiftUI

extension EnvironmentValues {
    @Entry var composerGIFKey: String? = GiphyBuildConfig.current().apiKey
}

/// Standalone composer view so high-frequency draft edits, mention/emoji pickers, dictation
/// updates, and voice-recording meter ticks invalidate only the composer instead of
/// `ConversationView.body` and the transcript table.
struct ConversationComposerControls: View {
    @Environment(\.composerGIFKey) private var composerGIFKey
    let workspace: WorkspaceState
    let chat: ChatItem
    let model: ConversationViewModel
    let avatarAssets: AvatarAssetStore
    let canUseComposer: Bool
    let isBlockedDirectPeer: Bool
    let composerFocusRequester: ComposerFocusRequester
    @Binding var attachmentRejections: ComposerAttachmentRejections?
    let onAttachFiles: () -> Void
    let onCreatePoll: () -> Void
    let onStageMediaAttachments: (@escaping () async -> AttachmentStagingResult) async -> Void
    let onJumpToNewest: () async -> Void
    var panels: ComposerPanelState = ComposerPanelState()
    var blockedUsersModel: BlockedUsersViewModel? = nil
    var composerOwnsEscape: Bool = true
    var canShowEmojiPicker: Bool = true
    var agentSlashCommands: [AgentSlashCommandCandidate] = []

    var body: some View {
        @Bindable var workspace = workspace
        @Bindable var panels = panels

        if let message = model.customEmojiSender.errorMessage {
            ComposerNotice(message: message, onDismiss: model.customEmojiSender.dismissError)
        }

        if let notice = model.dictation.notice {
            DictationNoticeView(notice: notice, controller: model.dictation)
        }

        if let notice = model.voiceRecordingNotice {
            VoiceRecordingNoticeView(notice: notice, onDismiss: model.dismissVoiceRecordingNotice)
        }

        // The draft's translation, above the field it would replace the text of.
        ComposerTranslationCard(
            model: model.composerTranslation,
            currentDraft: translationDraft,
            // As the `+` menu's Translate: not while dictation still writes into the draft.
            canUse: !model.dictation.isActive && !isFinishingDictation,
            onUse: { application in useTranslation(application, panels: panels) }
        )

        // Reply, edit and attachments sit inside the field, above the text. A recording bar takes
        // the field's place, so there they stay stacked above it. Dictation keeps the field: its
        // words arrive at the caret as they are heard.
        let showsTextField =
            !model.isSendingRecordedTake && !workspace.isRecordingVoiceMessage
            && workspace.stagedVoiceMessage == nil
        let showsDraftContext = workspace.editingMessageContext != nil || workspace.replyDraftContext != nil
        let draftContext = ComposerDraftContextView(
            editing: workspace.editingMessageContext,
            reply: workspace.replyDraftContext,
            isEmbedded: showsTextField,
            replyClaimsEscape: workspace.isRecordingVoiceMessage && composerOwnsEscape,
            onCancelReply: { workspace.cancelReply() }
        )

        // A staged recording is presented by the voice-draft bar below, not as a thumbnail.
        // Refused files sit in the same strip as failed tiles, so a selection where every file
        // was refused still shows the strip.
        let rejectedItems = attachmentRejections.flatMap { $0.chatId == chat.id ? $0.items : nil } ?? []
        let showsAttachmentStrip =
            (!workspace.pendingMediaAttachments.isEmpty || !rejectedItems.isEmpty)
            && workspace.stagedVoiceMessage == nil
        let attachmentStrip = PendingMediaDraftStrip(
            attachments: workspace.pendingMediaAttachments,
            isSending: workspace.isSending,
            onRemove: workspace.removePendingMediaAttachment,
            rejections: rejectedItems,
            onDismissRejection: { id in
                attachmentRejections?.remove(id)
                if attachmentRejections?.items.isEmpty == true {
                    attachmentRejections = nil
                }
            }
        )
        // `+` is a glass circle of its own beside the field, as on iOS (M-179). An edit can't
        // attach, so it gives way and the field takes its room.
        let showsAttachmentButton = showsTextField && workspace.editingMessageContext == nil

        if showsTextField || showsDraftContext || showsAttachmentStrip {
            HStack(alignment: .bottom, spacing: ComposerFieldLayout.attachmentButtonSpacing) {
                if showsAttachmentButton {
                    // A GIF goes out as its GIPHY text envelope, through the same durable text
                    // send the conversation model uses, so it needs no composer state of its own.
                    ComposerAttachmentMenu(
                        giphyAPIKey: canUseComposer ? composerGIFKey : nil,
                        isDisabled: workspace.isSending,
                        onAttachFiles: onAttachFiles,
                        // Not a `sendDraft()`, so the send signal never moves; scroll to it here.
                        sendGIF: { media in
                            try await model.sendText(media.wireText)
                            Task { await onJumpToNewest() }
                        },
                        stickers: canUseComposer && !isBlockedDirectPeer && workspace.editingMessageContext == nil
                            ? model.stickers : nil,
                        sendSticker: { sticker in
                            let reply = workspace.replyDraftContext?.targetMessageId
                            try await model.stickers?.send(sticker, groupIdHex: model.groupIdHex, replyingTo: reply)
                            if let reply, workspace.replyDraftContext?.targetMessageId == reply {
                                workspace.cancelReply()
                            }
                            Task { await onJumpToNewest() }
                        },
                        // Opens the field's emoji picker at the custom emoji (an edit, saved
                        // as plain text, has no + at all).
                        onCustomEmoji: canUseComposer
                            ? { panels.openComposerEmojiPicker(atCustomEmoji: true, canShow: canShowEmojiPicker) }
                            : nil,
                        onCreatePoll: ComposerAttachmentOption.pollsAvailable(
                            in: chat,
                            isPeerBlocked: isBlockedDirectPeer,
                            isEditing: workspace.editingMessageContext != nil
                        ) ? onCreatePoll : nil,
                        // Rare enough to live in the menu rather than the field. Choosing it again
                        // while the card is open translates the draft as it is now.
                        onTranslate: offersTranslation
                            ? { model.composerTranslation.translate(translationDraft) }
                            : nil,
                        menuRequest: $panels.attachmentMenuOptions,
                        chosenOption: $panels.attachmentMenuChoice, closeMenu: panels.closeAttachmentMenu,
                        anchor: panels.attachmentButtonAnchor
                    )
                    .id(workspace.selectedComposerDraftKey)
                }

                // One container, so the strip keeps its identity and scroll position while a
                // dictation or recording bar comes and goes; only its layout and surface change.
                VStack(alignment: .leading, spacing: showsTextField ? 0 : 8) {
                    draftContext
                    if showsAttachmentStrip {
                        attachmentStrip
                            // 4 pt from the field's top and sides, like the Send disc and the
                            // reply card (M-188): the strip's own 2-pt side and 4-pt top inset
                            // count toward it, and below a card its 4-pt top is the gap between them.
                            .padding(.horizontal, showsTextField ? ComposerFieldLayout.innerInset - 2 : 0)
                    }
                    if showsTextField {
                        HStack(alignment: .bottom, spacing: ComposerFieldLayout.columnSpacing) {
                            ComposerMessageInputView(
                                text: $workspace.draftText,
                                // One placeholder: the edit line above already says "Editing message"
                                // (M-28). While dictation starts or listens in an empty field, it
                                // says so where the words will appear.
                                placeholder: model.dictation.state == .starting
                                    ? L10n.string("Getting dictation ready")
                                    : model.dictation.isActive ? L10n.string("Listening…") : L10n.string("Message"),
                                emojiInsertion: panels.composerEmojiInsertion,
                                validateInsertion: { insertion, editorText in
                                    panels.validateInsertion(
                                        insertion, editorText: editorText, in: workspace, model: model)
                                },
                                onEmojiInsertionConsumed: { insertionID in
                                    guard panels.composerEmojiInsertion?.id == insertionID else { return }
                                    panels.composerEmojiInsertion = nil
                                    panels.dictationInsertionApplied(insertionID, in: workspace, model: model)
                                },
                                mentionInsertion: panels.composerMentionInsertion,
                                onMentionInsertionConsumed: { insertionID in
                                    guard panels.composerMentionInsertion?.id == insertionID else { return }
                                    panels.composerMentionInsertion = nil
                                },
                                mentionSelections: $workspace.composerMentionSelections,
                                mentionContextScope: workspace.selectedComposerDraftKey,
                                onMentionContextChange: { context in
                                    if context != panels.composerMentionContext {
                                        panels.mentionHighlightIndex = 0
                                    }
                                    panels.composerMentionContext = context
                                    if context != nil {
                                        workspace.ensureMentionRosterLoaded()
                                    }
                                },
                                onMentionCommand: { command in
                                    guard let context = panels.composerMentionContext else { return false }
                                    let candidates = panels.mentionCandidates(
                                        for: context, in: workspace, model: model, avatarAssets: avatarAssets)
                                    guard !candidates.isEmpty else { return false }
                                    let index = panels.highlightedMentionIndex(in: candidates)
                                    switch command {
                                    case .accept:
                                        return panels.insertMention(candidates[index], for: context, in: workspace)
                                    case .dismiss:
                                        // Closed until the "@query" changes: the text view only reports
                                        // a different one, so the same token doesn't reopen it.
                                        panels.composerMentionContext = nil
                                        return true
                                    case .moveUp, .moveDown:
                                        break
                                    }
                                    // The arrows stay consumed at either end, so the caret never jumps
                                    // while the picker is showing.
                                    panels.mentionHighlightIndex = command.movingHighlight(
                                        index, among: candidates.count)
                                    return true
                                },
                                onSlashContextChange: { context in
                                    if context != panels.composerSlashContext {
                                        panels.slashHighlightIndex = 0
                                    }
                                    panels.composerSlashContext = context
                                },
                                onSlashCommand: { command in
                                    guard !agentSlashCommands.isEmpty,
                                        let context = panels.composerSlashContext
                                    else { return false }
                                    let candidates = AgentSlashCommandQuery.filter(
                                        agentSlashCommands, matching: context.query)
                                    guard !candidates.isEmpty else { return false }
                                    let index = panels.highlightedSlashIndex(in: candidates)
                                    switch command {
                                    case .accept:
                                        return panels.insertSlashCommand(
                                            candidates[index], for: context, isDirectChat: chat.isDirect, in: workspace)
                                    case .dismiss:
                                        panels.composerSlashContext = nil
                                        return true
                                    case .moveUp, .moveDown:
                                        break
                                    }
                                    panels.slashHighlightIndex = command.movingHighlight(
                                        index, among: candidates.count)
                                    return true
                                },
                                onEditCommand: { command in
                                    guard !workspace.isSending else { return false }
                                    switch command {
                                    case .editLastMessage:
                                        guard workspace.editingMessageContext == nil,
                                            let target = ComposerLastMessageEdit.target(
                                                in: workspace.transcript.messages,
                                                paging: workspace.transcript.paging
                                            )
                                        else { return false }
                                        workspace.startEditingMessage(target)
                                        // Puts the caret at the end of the loaded text, as the Edit action does.
                                        composerFocusRequester.request()
                                        return true
                                    case .cancelEdit:
                                        // Escape first takes back what dictation wrote and stops it.
                                        if model.dictation.isActive {
                                            panels.cancelDictation(in: workspace, model: model, restoringDraft: true)
                                            return true
                                        }
                                        // Escape ends the edit, or else the reply; the typed text stays.
                                        // (An edit holds any reply aside, so only one is ever showing.)
                                        if workspace.editingMessageContext != nil {
                                            workspace.cancelEditingMessage()
                                            return true
                                        }
                                        guard workspace.replyDraftContext != nil else { return false }
                                        workspace.cancelReply()
                                        return true
                                    }
                                },
                                onPasteMedia: { attachments in
                                    guard workspace.editingMessageContext == nil else { return }
                                    Task {
                                        await onStageMediaAttachments {
                                            await workspace.addPastedMediaAttachments(attachments)
                                        }
                                    }
                                },
                                onSend: {
                                    if model.dictation.isActive {
                                        model.dictation.stop()
                                    } else {
                                        sendComposer()
                                    }
                                },
                                focusRequestID: composerFocusRequester.requestID,
                                onFocusRequestConsumed: composerFocusRequester.consume,
                                caret: panels.composerCaret,
                                scroll: panels.composerTextScroll,
                                isExpanded: panels.isComposerExpanded
                            )
                            // AppKit's tracking, not `onHover`, which loses the pointer over the
                            // text view. Behind the text alone: over the trailing controls it
                            // would take their own hover washes away.
                            .background {
                                ComposerHoverTracker { hovering in
                                    // Set without `withAnimation`: the flag only restarts the
                                    // expand pill's `.task(id:)`, which animates on its own.
                                    panels.isHoveringComposerText = hovering
                                }
                            }
                            // Centred on the controls while it is one line; grows upward past them
                            // with the same clearance from the field's edge.
                            .padding(.vertical, ComposerFieldLayout.textVerticalInset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: MessagesLayout.composerInlineControlSize)

                            ComposerTrailingControls(
                                isSending: workspace.isSending,
                                isEmojiPickerOpen: panels.isComposerEmojiPickerPresented,
                                showsVoiceMessage: workspace.canRecordVoiceMessage && !workspace.isSending
                                    && !model.dictation.isActive,
                                isVoiceMessageEnabled: !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording,
                                showsDictation: DictationSupport.isSupportedOS
                                    && workspace.preferences.dictation.isEnabled,
                                isDictationEnabled: !workspace.isSending && !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording && !isFinishingDictation,
                                isDictating: model.dictation.isActive,
                                // `canRecordVoiceMessage` is exactly "nothing to send and not editing",
                                // the complement of the content `canSend` needs, so Send and Voice
                                // trade places (M-180). An edit shows Save only once it changed.
                                showsSend: !workspace.canRecordVoiceMessage || workspace.isSending,
                                isEditing: workspace.editingMessageContext != nil,
                                canSend: workspace.canSend && !isFinishingDictation && editHasChanges(),
                                emojiAnchor: panels.emojiButtonAnchor,
                                onEmoji: {
                                    if panels.isComposerEmojiPickerPresented {
                                        panels.closeComposerEmojiPicker()
                                    } else {
                                        panels.openComposerEmojiPicker(
                                            atCustomEmoji: false, canShow: canShowEmojiPicker)
                                    }
                                },
                                onVoiceMessage: {
                                    Task {
                                        // The microphone would take the spoken passage into the take.
                                        // Paused as the recording starts, so nothing resumes it in between.
                                        model.readAloud.pause()
                                        model.showVoiceRecordingNotice(await workspace.startVoiceRecording())
                                    }
                                },
                                onDictate: {
                                    if model.dictation.isActive {
                                        model.dictation.stop()
                                    } else {
                                        // Dictation would transcribe the spoken passage.
                                        model.readAloud.pause()
                                        panels.startDictation(in: workspace, model: model)
                                    }
                                },
                                onSend: sendComposer,
                                onCancelDictation: model.dictation.isActive
                                    ? { panels.cancelDictation(in: workspace, model: model, restoringDraft: true) }
                                    : nil,
                                onCancelEdit: { workspace.cancelEditingMessage() }
                            )
                        }
                        .padding(.leading, ComposerFieldLayout.textColumn)
                        .padding(.trailing, ComposerFieldLayout.edgeInset)
                        .padding(.vertical, ComposerFieldLayout.textLineInset)
                        .frame(minHeight: MessagesLayout.composerControlSize)
                        // A draft taller than the field: a thin knob on the field's far edge, 4 pt
                        // in from it, from where the field's top corner meets its straight edge
                        // (or 4 pt below what stands above the text) to 4 pt above Send.
                        .overlay(alignment: .topTrailing) {
                            if panels.composerTextScroll.overflows {
                                ComposerScrollKnob(
                                    position: panels.composerTextScroll.position,
                                    proportion: panels.composerTextScroll.proportion,
                                    onScroll: panels.composerTextScroll.scroll(to:)
                                )
                                .padding(
                                    .top,
                                    showsDraftContext || showsAttachmentStrip
                                        ? ComposerFieldLayout.innerInset : MessagesLayout.composerFieldCornerRadius
                                )
                                .padding(.trailing, ComposerFieldLayout.innerInset - 2)
                                .padding(
                                    .bottom,
                                    4 + MessagesLayout.composerInlineControlSize + ComposerFieldLayout.innerInset)
                            }
                        }
                        .accessibilityIdentifier("composer.message")
                    }
                }
                .background {
                    if showsTextField {
                        MessagesComposerFieldBackground()
                    }
                }
                // The field's margins and controls; the text view inside reports its own hover.
                // Set without `withAnimation`: the flag only restarts the expand pill's `.task(id:)`,
                // which animates on its own, and animating here triggers reentrant footer layout.
                .onHover { hovering in
                    panels.isHoveringComposerField = hovering
                }
                // Dictated words reach the field as they are heard.
                .onChange(of: model.dictation.transcript) { _, transcript in
                    panels.writeDictation(transcript.text, in: workspace, model: model)
                }
                .onChange(of: panels.dictationInsertion.map { _ in ComposerEditorText(workspace.draftText) }) {
                    _, draft in
                    // The editor acknowledges each dictation write before this update. A different
                    // draft came from another edit, even if the recognizer has gone quiet.
                    if let insertion = panels.dictationInsertion, draft != insertion.expectedDraft {
                        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                    }
                }
                // Words spoken for one draft never land in another: starting or ending an edit
                // swaps the draft, and a notice replacing the composer (a block, a removal,
                // selection mode) takes the field away with the dictation still running.
                .onChange(of: showsTextField) { _, visible in
                    if !visible { panels.cancelDictation(in: workspace, model: model, restoringDraft: false) }
                }
                .onChange(of: workspace.editingMessageContext?.targetMessageId) { _, _ in
                    panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                }
                .onChange(of: workspace.selectedComposerDraftKey) { _, _ in
                    panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                }
                // A translation belongs to the exact draft it was made from: an edit to the text or
                // its mentions, dictated words, another chat or another edited message retire it.
                .onChange(of: translationDraft, initial: true) { _, draft in
                    model.composerTranslation.draftDidChange(draft)
                }
                .onDisappear {
                    panels.composerEmojiInsertion = nil
                    panels.leaveDictation(in: workspace, model: model)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { newHeight in
                guard newHeight > 0, abs(newHeight - panels.composerFieldHeight) > 1 else { return }
                panels.composerFieldHeight = newHeight
            }
        }

        if model.isSendingRecordedTake {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Sending…"))
            }
            .accessibilityElement(children: .combine)
            .modifier(VoiceComposerFieldSurface())
        } else if workspace.isRecordingVoiceMessage {
            VoiceRecordingComposerView(
                samples: workspace.voiceRecordingSamples,
                durationSeconds: workspace.voiceRecordingDurationSeconds,
                // As dictation does: Escape stops the take unless the search strip's field binds it,
                // or a reply above still takes it first.
                claimsEscape: composerOwnsEscape && workspace.replyDraftContext == nil,
                onStop: {
                    Task { await model.attempt { await workspace.finishVoiceRecording() } }
                },
                onCancel: workspace.cancelVoiceRecording,
                onSend: sendVoiceRecording
            )
        } else if let stagedVoiceMessage = workspace.stagedVoiceMessage {
            VoiceMessageDraftComposerView(
                attachment: stagedVoiceMessage,
                isSending: workspace.isSending,
                canSend: workspace.canSend,
                sendHelp: L10n.string("Send"),
                onDiscard: workspace.discardStagedVoiceMessage,
                onSend: {
                    Task { await model.attempt { await workspace.sendDraft() } }
                }
            )
        }
    }

    /// Compare the outgoing edit with the exact text the composer loaded at edit start, even if
    /// that message has left the window or the user has visited a different chat.
    private func editHasChanges() -> Bool {
        guard let edit = workspace.editingMessageContext else { return true }
        let originalText = edit.originalWireBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = workspace.draftText
        let selections = workspace.composerMentionSelections
        if selections.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines) == originalText { return false }
        return workspace.canonicalizeMentions(in: text, selections: selections)
            .trimmingCharacters(in: .whitespacesAndNewlines) != originalText
    }

    private var isFinishingDictation: Bool {
        panels.isFinishingDictation(in: model)
    }

    /// The draft as the composer holds it now, which a translation is tied to.
    private var translationDraft: ComposerTranslationDraft? {
        guard let key = workspace.selectedComposerDraftKey, key.chatId == chat.id else { return nil }
        return ComposerTranslationDraft(
            accountId: key.accountId,
            chatId: key.chatId,
            editedMessageID: workspace.editingMessageContext?.targetMessageId,
            text: workspace.draftText,
            mentions: workspace.composerMentionSelections
        )
    }

    /// The `+` menu offers Translate while the field holds words, Apple Translation exists here,
    /// and no dictation is still writing into the draft.
    private var offersTranslation: Bool {
        guard model.composerTranslation.isAvailable, !model.dictation.isActive, !isFinishingDictation else {
            return false
        }
        return !workspace.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Puts the reviewed translation in the field in place of the draft it was made from, as one
    /// edit the field can undo. The field checks the draft is still that one before writing, so a
    /// translation never lands in another chat's draft or over newer words.
    private func useTranslation(_ application: ComposerTranslationApplication, panels: ComposerPanelState) {
        guard !model.dictation.isActive, !isFinishingDictation,
            let draft = translationDraft, draft == application.draft
        else { return }
        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
        var insertion = panels.makeInsertion(
            emoji: application.text,
            range: NSRange(location: 0, length: (workspace.draftText as NSString).length),
            in: workspace
        )
        insertion.restoredMentions = application.mentions
        insertion.requestsFocus = true
        panels.composerEmojiInsertion = insertion
    }

    /// Sends the composer: a draft using custom emoji goes out with their images, anything else
    /// through the ordinary send.
    private func sendComposer() {
        guard !isFinishingDictation, editHasChanges() else { return }
        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
        // Sending the draft as it is chooses it over any translation still showing.
        model.composerTranslation.dismiss()
        withAnimation(.snappy(duration: 0.22)) { panels.isComposerExpanded = false }
        Task {
            switch await CustomEmojiComposerSend.send(workspace: workspace, conversation: model) {
            case .notCustom: await model.attempt { await workspace.sendDraft() }
            case .sent: await onJumpToNewest()
            case .kept: break
            }
        }
    }

    /// Send on the recording bar (M-185): stops the take and sends exactly that take, once. The
    /// stop stages it the way Stop always has, and only refuses to when something else reached the
    /// composer meanwhile (a recording goes out on its own); then nothing is sent and whatever
    /// arrived stays, as before. Otherwise the staged take is the whole draft, and it is sent only
    /// while it is still the one this stop staged, in the same chat.
    private func sendVoiceRecording() {
        guard !model.isSendingRecordedTake, let draftKey = workspace.selectedComposerDraftKey,
            let recordingURL = workspace.voiceRecordingURL
        else { return }
        let replyID = workspace.replyDraftContext?.targetMessageId
        model.isSendingRecordedTake = true
        Task {
            defer { model.isSendingRecordedTake = false }
            guard workspace.selectedComposerDraftKey == draftKey, workspace.voiceRecordingURL == recordingURL else {
                return
            }
            await model.attempt { await workspace.finishVoiceRecording() }
            guard let liveChat = workspace.selectedChat,
                ConversationFooterLayout.showsComposer(
                    for: liveChat,
                    isBlockedDirectPeer: liveChat.directPeerAccountIdHex.map {
                        blockedUsersModel?.isBlocked(accountID: $0) ?? false
                    } ?? false),
                workspace.selectedComposerDraftKey == draftKey,
                workspace.stagedVoiceMessage?.fileName == recordingURL.lastPathComponent,
                workspace.replyDraftContext?.targetMessageId == replyID,
                workspace.pendingMediaAttachments.count == 1,
                workspace.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                workspace.editingMessageContext == nil
            else { return }
            await workspace.sendDraft()
        }
    }
}

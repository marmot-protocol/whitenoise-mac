import SwiftUI

/// Hosts the floating composer overlays (mention picker, expand pill, `+` menu, emoji panel) in
/// their own modifier scope so composer panel state changes never invalidate `ConversationView.body`.
struct ConversationComposerOverlays: ViewModifier {
    let workspace: WorkspaceState
    let session: SessionState
    let chat: ChatItem
    let model: ConversationViewModel
    let avatarAssets: AvatarAssetStore
    let panels: ComposerPanelState
    let isBlockedDirectPeer: Bool
    let floatingComposerHeight: CGFloat
    let canShowEmojiPicker: Bool
    let canShowAttachmentMenu: Bool
    let agentSlashCommands: [AgentSlashCommandCandidate]
    let openPreferences: () -> Void

    func body(content: Content) -> some View {
        @Bindable var panels = panels

        let canShowCompletion =
            !workspace.isTimelineSelectionMode
            && !workspace.isRecordingVoiceMessage
            && workspace.stagedVoiceMessage == nil
            && ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
        let mentionCandidates: [ComposerMentionCandidate] =
            canShowCompletion
            ? (panels.composerMentionContext.map {
                panels.mentionCandidates(for: $0, in: workspace, model: model, avatarAssets: avatarAssets)
            } ?? [])
            : []
        let slashCandidates: [AgentSlashCommandCandidate] =
            canShowCompletion && mentionCandidates.isEmpty && !agentSlashCommands.isEmpty
            ? (panels.composerSlashContext.map {
                AgentSlashCommandQuery.filter(agentSlashCommands, matching: $0.query)
            } ?? [])
            : []
        let pickerLeadingInset =
            ConversationFooterLayout.horizontalInset + ComposerFieldLayout.textColumn
            + (workspace.editingMessageContext == nil
                ? ComposerFieldLayout.fieldLeadingWithAttachmentButton : 0)
        let inputPickerBottomInset =
            ConversationFooterLayout.bottomInset + panels.composerFieldHeight + 6

        content
            .overlay(alignment: .bottomLeading) {
                // Floats directly above the composer input rather than inside the footer, so
                // opening it never changes the footer's measured height and the transcript stays
                // put. It sits on the field's text column, where the "@" or "/" was typed; the
                // caret stays in the field, which keeps the arrows, Tab, Return and Escape.
                if let context = panels.composerMentionContext, !mentionCandidates.isEmpty {
                    ComposerMentionPicker(
                        candidates: mentionCandidates,
                        highlightedIndex: panels.highlightedMentionIndex(in: mentionCandidates),
                        onHighlight: { panels.mentionHighlightIndex = $0 }
                    ) { candidate in
                        panels.insertMention(candidate, for: context, in: workspace)
                    }
                    .padding(.leading, pickerLeadingInset)
                    .padding(.trailing, ConversationFooterLayout.horizontalInset)
                    .padding(.bottom, inputPickerBottomInset)
                } else if let context = panels.composerSlashContext, !slashCandidates.isEmpty {
                    ComposerSlashCommandPicker(
                        candidates: slashCandidates,
                        highlightedIndex: panels.highlightedSlashIndex(in: slashCandidates),
                        onHighlight: { panels.slashHighlightIndex = $0 }
                    ) { candidate in
                        panels.insertSlashCommand(
                            candidate, for: context, isDirectChat: chat.isDirect, in: workspace)
                    }
                    .padding(.leading, pickerLeadingInset)
                    .padding(.trailing, ConversationFooterLayout.horizontalInset)
                    .padding(.bottom, inputPickerBottomInset)
                }
            }
            .overlay(alignment: .bottom) {
                // An overflowing draft shows an expand pill on hover (T08, M-184, M-190).
                // The same hover control folds it back while there are still extra lines.
                // Drawn here, over the conversation, because the footer clips what reaches past
                // its top edge; centred on the field, which starts after the `+`. Its click area
                // reaches down to the field, so the pointer never crosses a gap to reach it.
                if panels.isExpandPillShown, panels.composerTextScroll.exceedsCollapsedHeight,
                    mentionCandidates.isEmpty,
                    slashCandidates.isEmpty,
                    panels.attachmentMenuOptions == nil,
                    canShowCompletion
                {
                    ComposerExpandPill(
                        isExpanded: panels.isComposerExpanded,
                        onHoverChange: { panels.isHoveringExpandPill = $0 }
                    ) {
                        withAnimation(.snappy(duration: 0.22)) { panels.isComposerExpanded.toggle() }
                    }
                    .offset(
                        x: workspace.editingMessageContext == nil
                            ? ComposerFieldLayout.fieldLeadingWithAttachmentButton / 2 : 0
                    )
                    // Clear of the field: its drawn edge sits `fieldGap` above the field's top.
                    .padding(
                        .bottom,
                        floatingComposerHeight + ComposerExpandPill.fieldGap - ComposerExpandPill.hitPadding
                    )
                    .transition(.opacity)
                }
            }
            .onChange(of: panels.composerTextScroll.exceedsCollapsedHeight) { _, exceedsHeight in
                if !exceedsHeight { panels.isComposerExpanded = false }
            }
            // Shown at once on hover; hidden only once the pointer has stayed away a moment.
            // `task(id:)` cancels the pending hide when the pointer comes back.
            .task(id: panels.isHoveringComposerField || panels.isHoveringComposerText || panels.isHoveringExpandPill) {
                if panels.isHoveringComposerField || panels.isHoveringComposerText || panels.isHoveringExpandPill {
                    withAnimation(.easeOut(duration: 0.15)) { panels.isExpandPillShown = true }
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { panels.isExpandPillShown = false }
            }
            .overlay(alignment: .bottomLeading) {
                // The `+` menu (M-179, M-191): a panel of its own above the `+` circle, its
                // leading edge on the circle's, clear of the circle by a small gap.
                if let options = panels.attachmentMenuOptions, canShowAttachmentMenu {
                    ComposerAttachmentPanel(
                        options: options,
                        highlighted: $panels.attachmentMenuHighlight,
                        onSelect: { option in
                            panels.closeAttachmentMenu()
                            panels.attachmentMenuChoice = option
                        },
                        onClose: panels.closeAttachmentMenu, opener: panels.attachmentButtonAnchor
                    )
                    .padding(.leading, ConversationFooterLayout.horizontalInset)
                    .padding(
                        .bottom,
                        ConversationFooterLayout.bottomInset + MessagesLayout.composerControlSize
                            + ComposerAttachmentPanelMetrics.circleGap
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // The emoji panel stands over the transcript above the field's trailing end,
                // with no tail (M-178), in a glass window of its own; like the mention
                // picker it never changes the footer's height. An edit is saved as plain text,
                // so it offers only the standard emoji: custom emoji go out with their images,
                // which only a new message carries.
                ComposerGlassWindow(
                    isPresented: panels.isComposerEmojiPickerPresented && canShowEmojiPicker,
                    pageOpacity: 0.9, opener: panels.emojiButtonAnchor,
                    onOutsideClick: { panels.isComposerEmojiPickerPresented = false }
                ) {
                    ChatEmojiPicker(
                        custom: workspace.editingMessageContext == nil
                            ? CustomEmojiPickerContent.conversation(model) : nil,
                        quickReactions: workspace.quickReactions,
                        onEditQuickReactions: {
                            panels.isComposerEmojiPickerPresented = false
                            openPreferences()
                        },
                        startsAtCustomEmoji: panels.composerEmojiPickerStartsAtCustom,
                        defaults: workspace.preferences.defaults,
                        onDismiss: panels.closeComposerEmojiPicker
                    ) { emoji in
                        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                        panels.composerEmojiInsertion = panels.makeInsertion(emoji: emoji, in: workspace)
                        panels.isComposerEmojiPickerPresented = false
                    }
                }
                .frame(width: 0, height: 0)
                .padding(.trailing, ConversationFooterLayout.horizontalInset)
                .padding(.bottom, floatingComposerHeight + 6)
            }
            .animation(.snappy(duration: 0.2), value: panels.isComposerEmojiPickerPresented)
            .onChange(of: canShowEmojiPicker) { _, canShow in
                if !canShow { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: model.search.isActive) { _, opened in
                if opened { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: session.accountScope?.globalMessageSearch.isActive) { _, opened in
                if opened == true { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: canShowAttachmentMenu) { _, canShow in
                if !canShow { panels.dismissAttachmentMenu() }
            }
    }
}

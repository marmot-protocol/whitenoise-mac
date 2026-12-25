//
//  WorkspaceState+Timeline.swift
//  whitenoise-mac
//
//  Timeline behavior extracted from WorkspaceState.swift (no behavior change).
//

import AVFoundation
import AppKit
import Combine
import Foundation
import MarmotKit
import Observation
import SwiftUI
import UserNotifications

@MainActor
extension WorkspaceState {
    /// Render an authoritative timeline window from the conversation projection. The window is
    /// already ordered/deduped/capped by the runtime, so we map and replace the transcript
    /// wholesale.
    ///
    /// `marksLatestRowRead` is false for the conversation projection: its transcript marks read
    /// from the messages actually on screen, and a window opened at the first unread row must not
    /// mark the rows below the divider just because they were loaded.
    func applyTimelineWindow(
        _ page: TimelinePageFfi,
        groupIdHex: String,
        account: AccountItem,
        client: any MarmotRuntime,
        preparedSenderProfiles: [String: ChatPeerProfile] = [:],
        preparedMentionNames: MarkdownMentionNames? = nil,
        preparedReactions: [String: PreparedMessageReactions]? = nil,
        marksLatestRowRead: Bool = true,
        shouldCommit: @MainActor () -> Bool = { true }
    ) async {
        guard activeAccountId == account.id, selectedChat?.id == groupIdHex, shouldCommit() else { return }
        let mentionNames = preparedMentionNames ?? cachedMentionNames(groupIdHex: groupIdHex)
        // `reactionReactorDisplay` reads only the profile cache. Queue the previewed reactors here
        // so the viewer can name someone who never sent a message; ids already resolved are
        // dropped inside the request.
        if let preparedReactions {
            requestPeerProfileRefresh(preparedReactions.values.lazy.flatMap(\.reactions).flatMap(\.senders))
        }

        // Maps every record in the window and builds each bubble's Markdown display model
        // (attributed strings + block ids) eagerly — historically the dominant scroll-back
        // cost. Run off the main actor so this pure transformation does not block the UI
        // thread during the window replace, then re-check the selection guard after the
        // await before mutating timeline state (whitenoise-mac#285). Capture the plain
        // `accountIdHex` value before hopping off-main to avoid capturing actor state.
        let activeAccountIdHex = account.accountIdHex
        let mappedMessages = await TimelineSignpost.mapping.asyncInterval(
            "mapWindow", count: page.messages.count
        ) {
            await Self.mapTimelineOffMain(
                page: page,
                activeAccountIdHex: activeAccountIdHex,
                senderProfiles: preparedSenderProfiles,
                mentionNames: mentionNames,
                preparedReactions: preparedReactions
            )
        }
        guard activeAccountId == account.id, selectedChat?.id == groupIdHex, shouldCommit() else { return }

        let editMutations = MessageEditOverlay.mutations(from: page.messages)
        let currentPaging = timelinePagingByChat[groupIdHex]
        // Keep "Delete From This Device" hides out of every full window replace, not just the incremental path.
        let visibleMessages = filterHiddenMessages(mappedMessages, groupIdHex: groupIdHex)
        let didChangeMediaAttachments = TimelineSignpost.store.interval(
            "replaceMessages", count: visibleMessages.count
        ) {
            replaceMessages(
                visibleMessages,
                groupIdHex: groupIdHex,
                paging: TimelinePagingState(
                    hasMoreBefore: page.hasMoreBefore,
                    hasMoreAfter: page.hasMoreAfter,
                    isLoadingBefore: currentPaging?.isLoadingBefore ?? false,
                    isLoadingAfter: currentPaging?.isLoadingAfter ?? false
                ),
                editMutations: editMutations
            )
        }
        if didChangeMediaAttachments {
            clearMediaReferenceResolutionCache(forAccountId: account.id, groupIdHex: groupIdHex)
        }
        hydrateRestoredReplyContext(accountId: account.id, groupIdHex: groupIdHex)
        reconcilePendingOutgoingMessages(
            from: page.messages,
            visibleMessagesById: ensureMessageTimelineStore(for: groupIdHex).lookup,
            accountId: account.id,
            groupIdHex: groupIdHex
        )
        guard marksLatestRowRead else { return }
        await markLatestVisibleMessageRead(groupIdHex: groupIdHex, account: account, client: client)
    }

    private func reconcilePendingOutgoingMessages(
        from records: [TimelineMessageRecordFfi],
        visibleMessagesById: [String: MessageItem],
        accountId: String,
        groupIdHex: String
    ) {
        let resolvedTokens = Set(records.compactMap(\.clientToken))
        guard
            !resolvedTokens.isEmpty,
            let draftKey = selectedComposerDraftKey,
            draftKey.accountId == accountId,
            draftKey.chatId == groupIdHex
        else { return }

        let pending = pendingOutgoingTextMessagesByConversation[draftKey] ?? []
        let reconciledIds = Set(
            pending.compactMap { message in
                resolvedTokens.contains(message.clientToken) ? message.id : nil
            })
        if !reconciledIds.isEmpty {
            for id in reconciledIds {
                pendingOutgoingTextSendTasks.removeValue(forKey: id)?.cancel()
            }
            let remaining = pending.filter { !reconciledIds.contains($0.id) }
            pendingOutgoingTextMessagesByConversation[draftKey] = remaining.isEmpty ? nil : remaining
        }

        let pendingMedia = pendingOutgoingMediaMessagesByConversation[draftKey] ?? []
        let reconciledMediaIds = Set(
            pendingMedia.compactMap { message in
                resolvedTokens.contains(message.clientToken) ? message.id : nil
            })
        if !reconciledMediaIds.isEmpty {
            // Prime the projected row from the plaintext still owned by its optimistic
            // message before removing that message. The encrypted disk cache is durable but
            // asynchronous; without this handoff, the first frame would regress to a spinner.
            for pendingMessage in pendingMedia where reconciledMediaIds.contains(pendingMessage.id) {
                guard
                    let record = records.first(where: {
                        $0.clientToken == pendingMessage.clientToken
                    }),
                    let projectedMessage = visibleMessagesById[record.messageIdHex]
                else { continue }
                for attachment in projectedMessage.mediaAttachments where attachment.rejectionKind == nil {
                    _ = mediaDownloadStateStore(
                        for: projectedMessage,
                        attachment: attachment
                    )
                }
            }
            for id in reconciledMediaIds {
                pendingOutgoingMediaSendTasks.removeValue(forKey: id)?.cancel()
            }
            let remaining = pendingMedia.filter { !reconciledMediaIds.contains($0.id) }
            pendingOutgoingMediaMessagesByConversation[draftKey] = remaining.isEmpty ? nil : remaining
        }
    }

    func startReply(to message: MessageItem) {
        guard message.supportsChatActions else { return }
        // Staged attachments stay: since MarmotKit 0.16.0 a media send carries its reply target.
        replyDraftContext = MessageReplyContext(
            targetMessageId: message.id,
            senderName: message.senderName,
            body: message.replyPreviewText
        )
    }

    func cancelReply() {
        replyDraftContext = nil
    }

    func startEditingMessage(_ message: MessageItem) {
        guard message.canEdit, let draftKey = selectedComposerDraftKey else { return }
        guard editingMessageContextByConversation[draftKey] == nil else { return }
        cancelVoiceRecording()
        let preservedDraft = draftTextByConversation[draftKey] ?? ""
        editingMessageContextByConversation[draftKey] = MessageEditContext(
            targetMessageId: message.id,
            senderName: message.senderName,
            originalWireBody: message.wireBody,
            preservedDraft: preservedDraft,
            preservedMentionSelections: composerMentionSelectionsByConversation[draftKey] ?? [],
            preservedReplyContext: replyDraftContextByConversation[draftKey],
            preservedMediaAttachments: pendingMediaAttachmentsByConversation[draftKey] ?? []
        )
        replyDraftContextByConversation[draftKey] = nil
        pendingMediaAttachmentsByConversation[draftKey] = nil
        draftTextByConversation[draftKey] = message.wireBody
        composerMentionSelectionsByConversation[draftKey] = nil
    }

    func cancelEditingMessage() {
        guard let draftKey = selectedComposerDraftKey,
            let edit = editingMessageContextByConversation.removeValue(forKey: draftKey)
        else { return }
        draftTextByConversation[draftKey] = edit.preservedDraft.isEmpty ? nil : edit.preservedDraft
        composerMentionSelectionsByConversation[draftKey] =
            edit.preservedMentionSelections.isEmpty ? nil : edit.preservedMentionSelections
        replyDraftContextByConversation[draftKey] = edit.preservedReplyContext
        pendingMediaAttachmentsByConversation[draftKey] =
            edit.preservedMediaAttachments.isEmpty ? nil : edit.preservedMediaAttachments
    }

    func copyText(of message: MessageItem) {
        guard message.canCopyText else { return }
        copyText(message.body)
    }

    /// Whether the conversation this row belongs to is re-driving its pending sends right now.
    ///
    /// Group-scoped like the retry itself: `retryGroupConvergence` re-drives every operation the
    /// core has committed for the chat, so a retry started from one failed bubble really is
    /// carrying its neighbours too, and they say so.
    func isRetryingDelivery(of message: MessageItem) -> Bool {
        guard let activeAccountId, let selectedChat, selectedChat.id == message.groupIdHex else { return false }
        return inFlightMessageRetryScopes.contains(
            Self.messageRetryScope(accountId: activeAccountId, groupIdHex: selectedChat.id)
        )
    }

    /// The delivery marker a row should wear at `now`, with an in-flight retry folded in.
    ///
    /// A retry puts the send back in the state a first attempt is in, so the row goes back to
    /// reading "Sending" — the clock in the bubble's own footer — rather than keeping the failure
    /// marker and announcing the retry in a line underneath it. That also takes the recovery row
    /// down for the length of the retry, since it is gated on the same marker: there is nothing to
    /// retry or delete while the retry is the thing running.
    ///
    /// Group-scoped through `isRetryingDelivery`, like the core call: every failed row in the chat
    /// is being carried by this retry, so they all go back to "Sending" together. Rows that are not
    /// failed are left exactly as they were.
    func deliveryIndicator(for message: MessageItem, at now: Date) -> MessageDeliveryIndicator {
        let indicator = message.deliveryIndicator(at: now)
        guard indicator == .failed, isRetryingDelivery(of: message) else { return indicator }
        return .sending
    }

    /// Returns the message to show when the retry failed, or `nil`.
    @discardableResult
    func retryDelivery(of message: MessageItem) async -> String? {
        guard message.canRetryDelivery(at: .now),
            let client,
            let activeAccount,
            let activeAccountId,
            let selectedChat,
            selectedChat.id == message.groupIdHex
        else { return nil }

        let retryScope = Self.messageRetryScope(accountId: activeAccountId, groupIdHex: selectedChat.id)
        guard !inFlightMessageRetryScopes.contains(retryScope) else { return nil }
        inFlightMessageRetryScopes.insert(retryScope)
        defer { inFlightMessageRetryScopes.remove(retryScope) }

        do {
            // Retry the core's already-committed pending operation. Re-sending `wireBody`
            // would create a second MLS commit and a duplicate chat bubble.
            _ = try await client.retryGroupConvergence(
                accountRef: activeAccount.accountRef,
                groupIdHex: selectedChat.id
            )
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    /// Unit separator, so an account id and a group id cannot run together into the same scope.
    private static func messageRetryScope(accountId: String, groupIdHex: String) -> String {
        "\(accountId)\u{1F}\(groupIdHex)"
    }

    var isTimelineSelectionMode: Bool {
        !selectedTimelineMessageIds.isEmpty
    }

    var selectedTimelineMessagesForAction: [MessageItem] {
        selectedMessages.filter { selectedTimelineMessageIds.contains($0.id) }
    }

    func beginMessageSelection(_ message: MessageItem) {
        guard message.presentation.isChatBubble else { return }
        selectedTimelineMessageIds = [message.id]
    }

    func toggleMessageSelection(_ message: MessageItem) {
        guard message.presentation.isChatBubble else { return }
        if selectedTimelineMessageIds.contains(message.id) {
            selectedTimelineMessageIds.remove(message.id)
        } else {
            selectedTimelineMessageIds.insert(message.id)
        }
    }

    func cancelMessageSelection() {
        selectedTimelineMessageIds.removeAll()
    }

    func showMessageInfo(_ message: MessageItem) {
        messageInfoTarget = message
    }

    func startForwarding(_ messages: [MessageItem]) {
        guard messages.contains(where: \.canForward) else { return }
        // Keep the requested IDs so the picker can identify any message that can no longer be forwarded.
        forwardingMessageIds = messages.map(\.id)
        isForwardPickerPresented = true
    }

    func cancelForwarding() {
        forwardingMessageIds = []
        isForwardPickerPresented = false
    }

    func messageDeletionTarget(for message: MessageItem) -> MessageDeletionTarget? {
        guard message.supportsChatActions, let selectedChat, let activeAccount, let activeAccountId else {
            return nil
        }
        return MessageDeletionTarget(
            message: message,
            accountId: activeAccountId,
            accountRef: activeAccount.accountRef,
            groupIdHex: selectedChat.id,
            isDirectConversation: selectedChat.isDirect,
            isSelfGroupAdmin: conversationMetadataByChat[selectedChat.id]?.isSelfAdmin == true
        )
    }

    /// The authoritative deletion-scope model captured when the action was opened. Both the action
    /// UI and mutation path use this immutable target; the engine remains the final authority.
    func messageDeletionCapability(_ target: MessageDeletionTarget) -> MessageDeletionCapability {
        let message = target.message
        guard message.supportsChatActions else { return .none }
        return MessageDeletionCapability.resolve(
            isActionable: true,
            isDirectConversation: target.isDirectConversation,
            isOwnMessage: message.isOutgoing,
            // MDK lets an admin remove another member's chat message only (kind 9), not a thread message.
            isSelfGroupAdmin: target.isSelfGroupAdmin && message.timelineKind == 9
        )
    }

    func messageDeletionCapability(_ message: MessageItem) -> MessageDeletionCapability {
        guard let target = messageDeletionTarget(for: message) else { return .none }
        return messageDeletionCapability(target)
    }

    func canDeleteMessage(_ message: MessageItem) -> Bool {
        messageDeletionCapability(message).canDelete
    }

    /// Adaptive supporting copy for the delete-confirmation surface. Explains the offered scopes
    /// without admin-branding the action, per the unified model.
    func messageDeletionScopeExplanation(_ target: MessageDeletionTarget) -> String {
        let message = target.message
        let capability = messageDeletionCapability(target)
        guard capability.canDeleteForEveryone else {
            return L10n.string("This message will be hidden on this Mac only.")
        }
        if message.isOutgoing {
            return L10n.string("Remove this message for everyone, or hide it just for you.")
        }
        return L10n.string("Remove this message for everyone in the group, or hide it just for you.")
    }

    /// Deletes the whole selection in one `scope`, as the single-message confirmation does for one
    /// row: Delete From This Device hides each message on this device, Delete for Everyone retracts each one.
    /// Delete for Everyone acts only when every selected message allows it, so it never quietly
    /// turns into a local hide for some of them. `discardFailedSend` takes the selected sends that
    /// never got out, in either scope: nobody received them, so they are discarded locally
    /// (MarmotKit 0.17 `discardFailedSend`), exactly as the row menu's Remove does. Returns the
    /// message to show when a deletion failed, or `nil`.
    @discardableResult
    func deleteSelectedMessages(
        scope: MessageDeletionScope,
        discardFailedSend: (MessageItem) async -> Void
    ) async -> String? {
        let targets = selectedTimelineMessagesForAction.compactMap { message -> MessageDeletionTarget? in
            guard let target = messageDeletionTarget(for: message), messageDeletionCapability(target).canDelete
            else { return nil }
            return target
        }
        guard !targets.isEmpty else { return nil }
        if scope == .forEveryone {
            guard targets.allSatisfy({ messageDeletionCapability($0).canDeleteForEveryone }) else { return nil }
        }
        var failure: String?
        var hiddenTargets: [MessageDeletionTarget] = []
        for target in targets {
            if target.message.isLocalPublishFailure {
                await discardFailedSend(target.message)
            } else if scope == .forEveryone {
                failure = await deleteForEveryone(target) ?? failure
            } else {
                hiddenTargets.append(target)
            }
        }
        deleteForMe(hiddenTargets)
        cancelMessageSelection()
        return failure
    }

    /// Copies `text` to the system pasteboard.
    ///
    /// Every value copied from this app is private-messenger content — decrypted message
    /// bodies, full conversation transcripts, and Nostr identity keys — so copies default to
    /// `concealed`. A concealed copy additionally carries the `org.nspasteboard.ConcealedType`
    /// marker (see `copyToGeneralPasteboard`), which clipboard-history managers honor to avoid
    /// persisting the value and which discourages Universal Clipboard (Handoff) from syncing it
    /// to the user's other devices.
    func copyText(_ text: String, concealed: Bool = true) {
        copyTextHandler(text, concealed)
    }

    /// Returns the message to show when the reaction failed, or `nil`.
    @discardableResult
    func react(to message: MessageItem, emoji: String) async -> String? {
        guard message.supportsChatActions else { return nil }
        guard let client, let activeAccount, let selectedChat else { return nil }
        // Reentrancy guard: drop a duplicate of the *same* in-flight reaction
        // (same target + emoji) while allowing a different emoji on the same message.
        let reactionKey = "\(selectedChat.id)\u{1F}\(message.id)\u{1F}\(emoji)"
        guard !inFlightReactionKeys.contains(reactionKey) else { return nil }
        inFlightReactionKeys.insert(reactionKey)
        defer { inFlightReactionKeys.remove(reactionKey) }
        do {
            _ = try await client.reactToMessage(
                accountRef: activeAccount.accountRef,
                groupIdHex: selectedChat.id,
                targetMessageId: message.id,
                emoji: emoji
            )
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    /// Returns the message to show when the removal failed, or `nil`.
    @discardableResult
    func removeReaction(_ reaction: MessageReaction, from message: MessageItem) async -> String? {
        guard message.supportsChatActions else { return nil }
        guard reaction.canRemoveOwnReaction else { return nil }
        guard let client, let activeAccount, let selectedChat else { return nil }
        // Reentrancy guard: MarmotKit's unreact retracts every reaction this account holds on the
        // target, so one in-flight removal per message covers every emoji on it. The prepared
        // conversation window carries no reaction event ids to delete individually.
        let reactionKey = "\(selectedChat.id)\u{1F}\(message.id)\u{1F}unreact"
        guard !inFlightReactionKeys.contains(reactionKey) else { return nil }
        inFlightReactionKeys.insert(reactionKey)
        defer { inFlightReactionKeys.remove(reactionKey) }
        do {
            _ = try await client.unreactFromMessage(
                accountRef: activeAccount.accountRef,
                groupIdHex: selectedChat.id,
                targetMessageId: message.id
            )
            return nil
        } catch MarmotKitError.ReactionNotFound {
            // Already gone (another device, or a second click); the window catches up on its own.
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    /// Delete for everyone: publish a group-wide tombstone (self-retraction, or an admin moderating
    /// another member's group message). Re-checks the capability so a mis-rendered option can't
    /// drive an unauthorized retraction — the engine is the final authority, this is the local guard.
    /// Returns the message to show when the deletion failed, or `nil`.
    @discardableResult
    func deleteForEveryone(_ message: MessageItem) async -> String? {
        guard let target = messageDeletionTarget(for: message) else { return nil }
        return await deleteForEveryone(target)
    }

    @discardableResult
    func deleteForEveryone(_ target: MessageDeletionTarget) async -> String? {
        let message = target.message
        guard let client, messageDeletionCapability(target).canDeleteForEveryone else { return nil }
        // Reentrancy guard: drop a repeated delete of the same in-flight message.
        let inFlightKey = deleteInFlightKey(
            accountId: target.accountId,
            groupIdHex: target.groupIdHex,
            messageId: message.id
        )
        guard !inFlightDeleteMessageIds.contains(inFlightKey) else { return nil }
        inFlightDeleteMessageIds.insert(inFlightKey)
        defer { inFlightDeleteMessageIds.remove(inFlightKey) }
        do {
            _ = try await client.deleteMessage(
                accountRef: target.accountRef,
                groupIdHex: target.groupIdHex,
                targetMessageId: message.id
            )
            clearComposerContextTargeting([message.id], accountId: target.accountId, groupIdHex: target.groupIdHex)
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    /// Delete From This Device: hide the message locally and persist the hidden id. Publishes nothing.
    func deleteForMe(_ message: MessageItem) {
        guard let target = messageDeletionTarget(for: message) else { return }
        deleteForMe([target])
    }

    /// One write of the hidden set and one transcript projection per chat, however many targets.
    func deleteForMe(_ targets: some Collection<MessageDeletionTarget>) {
        let allowed = targets.filter { messageDeletionCapability($0).canDeleteForMe }
        let byChat = Dictionary(grouping: allowed) {
            HiddenMessageScope(accountId: $0.accountId, groupIdHex: $0.groupIdHex)
        }
        for (chat, chatTargets) in byChat {
            let messageIds = Set(chatTargets.map(\.message.id))
            hideMessageLocally(accountId: chat.accountId, groupIdHex: chat.groupIdHex, messageIds: messageIds)
            clearComposerContextTargeting(messageIds, accountId: chat.accountId, groupIdHex: chat.groupIdHex)
        }
    }

    private func deleteInFlightKey(accountId: String, groupIdHex: String, messageId: String) -> String {
        "\(accountId)\u{1F}\(groupIdHex)\u{1F}\(messageId)"
    }

    /// Drop any reply or in-progress edit in the conversation that targets one of `messageIds`, so a
    /// deleted message can't remain a live reply/edit target. The edit is undone first: the reply it
    /// preserved comes back only if that reply's target is not among the deleted messages too.
    private func clearComposerContextTargeting(_ messageIds: Set<String>, accountId: String, groupIdHex: String) {
        let draftKey = ComposerDraftKey(accountId: accountId, chatId: groupIdHex)
        var didChangeDraft = false
        if let edit = editingMessageContextByConversation[draftKey],
            messageIds.contains(edit.targetMessageId)
        {
            editingMessageContextByConversation[draftKey] = nil
            draftTextByConversation[draftKey] = edit.preservedDraft.isEmpty ? nil : edit.preservedDraft
            composerMentionSelectionsByConversation[draftKey] =
                edit.preservedMentionSelections.isEmpty ? nil : edit.preservedMentionSelections
            replyDraftContextByConversation[draftKey] = edit.preservedReplyContext
            pendingMediaAttachmentsByConversation[draftKey] =
                edit.preservedMediaAttachments.isEmpty ? nil : edit.preservedMediaAttachments
        }
        if let reply = replyDraftContextByConversation[draftKey], messageIds.contains(reply.targetMessageId) {
            replyDraftContextByConversation[draftKey] = nil
            didChangeDraft = true
        }
        if didChangeDraft {
            composerDraftDidChange(for: draftKey)
        }
    }

    /// Sends the composer: a new message, or the edit it holds. Returns the message to show when an
    /// edit failed, or `nil`; a new message that fails says so on its own bubble.
    @discardableResult
    func sendDraft() async -> String? {
        let text = canonicalizeMentions(in: draftText, selections: composerMentionSelections)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mediaAttachments = pendingMediaAttachments
        // `!isSending` is the reentrancy guard: `isSending` flips synchronously here, but an
        // edit only restores its preserved draft at the `await` below. Without this guard a
        // second invocation delivered before SwiftUI re-renders the disabled send button
        // (Return auto-repeat, double events) would still observe the old `draftText` and
        // re-send the same message. A new draft empties its composer synchronously
        // (`sendNewDraftIfPossible`), so there the guard is the second line of defence.
        guard let client,
            let activeAccount,
            let selectedChat,
            // Mirrors `canSend`: the core rejects sends while an invite is pending,
            // or once the local account left/was removed (`invalid_transition`).
            selectedChat.canUseComposer,
            let draftKey = selectedComposerDraftKey,
            let editContext = editingMessageContextByConversation[draftKey],
            !text.isEmpty || !mediaAttachments.isEmpty,
            !isSending
        else {
            await sendNewDraftIfPossible(text: text, mediaAttachments: mediaAttachments)
            return nil
        }
        isSending = true
        defer { isSending = false }

        do {
            _ = try await client.editMessage(
                accountRef: activeAccount.accountRef,
                groupIdHex: selectedChat.id,
                targetMessageId: editContext.targetMessageId,
                content: text
            )
            editingMessageContextByConversation[draftKey] = nil
            draftTextByConversation[draftKey] = editContext.preservedDraft.isEmpty ? nil : editContext.preservedDraft
            composerMentionSelectionsByConversation[draftKey] =
                editContext.preservedMentionSelections.isEmpty ? nil : editContext.preservedMentionSelections
            replyDraftContextByConversation[draftKey] = editContext.preservedReplyContext
            pendingMediaAttachmentsByConversation[draftKey] =
                editContext.preservedMediaAttachments.isEmpty ? nil : editContext.preservedMediaAttachments
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    private func sendNewDraftIfPossible(text: String, mediaAttachments: [PendingMediaAttachment]) async {
        guard let client,
            let activeAccount,
            let selectedChat,
            selectedChat.canUseComposer,
            let draftKey = selectedComposerDraftKey,
            editingMessageContextByConversation[draftKey] == nil,
            !text.isEmpty || !mediaAttachments.isEmpty,
            !isSending
        else { return }
        isSending = true
        defer { isSending = false }
        // Past the guards, so a send the core would refuse never moves the transcript. Both
        // branches below empty the composer synchronously from here, so the bubble the user is
        // scrolled to — pending or real — is part of the same view update.
        outgoingSendScrollGeneration &+= 1

        if !mediaAttachments.isEmpty {
            // Hand the send off and return: the composer empties immediately and the upload wait
            // belongs to the pending outgoing bubble, not to the Send button.
            handOffMediaSend(
                mediaAttachments,
                caption: text,
                draftKey: draftKey,
                account: activeAccount,
                client: client
            )
            await deletePersistedComposerDraft(
                for: draftKey,
                accountRef: activeAccount.accountRef,
                client: client
            )
            return
        }

        // Text empties the composer on hand-off too, before the publish rather than after it.
        // Clearing only once `sendText`/`replyToMessage` returned meant the draft sat in the
        // input for the whole relay round-trip — and since the message's own bubble appears
        // from the local projection as soon as it is stored, the user saw the same text twice.
        // What the composer gives up, the pending message below takes over: the transcript carries
        // the message from here until the core has a row of its own for it.
        let pending = PendingOutgoingTextMessage(
            text: text,
            replyContext: replyDraftContextByConversation[draftKey]
        )
        clearComposerAfterSend(for: draftKey, mediaAttachments: mediaAttachments)
        // Parked in the same view update that empties the composer, and before the `await` below:
        // deleting the persisted draft yields the main actor, so registering the row after it would
        // leave a frame with the message in neither place — the disappearance this whole path
        // exists to prevent. The media branch above hands off ahead of its own delete for the
        // same reason.
        beginPendingOutgoingTextSend(
            pending,
            for: draftKey,
            account: activeAccount,
            client: client
        )
        await deletePersistedComposerDraft(
            for: draftKey,
            accountRef: activeAccount.accountRef,
            client: client
        )
    }

    /// Drops both halves of every outgoing text send: the publish chain and the pending rows that
    /// chain is carrying. They are torn down together because a parked message whose publish task is
    /// gone is a bubble that can never resolve — it would sit in the transcript claiming to be on its
    /// way out with nothing left to send it.
    func cancelAllOutgoingTextSends() {
        for task in outgoingTextSendTasks.values {
            task.cancel()
        }
        outgoingTextSendTasks.removeAll()
        cancelAllPendingOutgoingTextSends()
    }

    func cancelOutgoingTextSends(for draftKey: ComposerDraftKey) {
        outgoingTextSendTasks.removeValue(forKey: draftKey)?.cancel()
        cancelPendingOutgoingTextSends(for: draftKey)
    }

    func cancelOutgoingTextSends(forAccountId accountId: String) {
        for draftKey in outgoingTextSendTasks.keys.filter({ $0.accountId == accountId }) {
            outgoingTextSendTasks.removeValue(forKey: draftKey)?.cancel()
        }
        cancelPendingOutgoingTextSends(forAccountId: accountId)
    }

    /// Moves a media draft out of the composer and into a pending outgoing message, then returns.
    ///
    /// Clearing the composer cancels any in-flight large-file draft copies so Send hands the whole
    /// batch to MarmotKit's atomic upload-and-admit operation.
    private func handOffMediaSend(
        _ mediaAttachments: [PendingMediaAttachment],
        caption: String,
        draftKey: ComposerDraftKey,
        account: AccountItem,
        client: any MarmotRuntime
    ) {
        // A recording goes out as audio and nothing else. Staging one already empties the composer
        // and blocks every other staging path, so this is the last line of that invariant rather
        // than a case the UI can reach. Dropping the caption here rather than at publish time also
        // keeps the pending bubble honest: it never shows a caption the message will not carry.
        let carriesVoiceMessage = mediaAttachments.contains(where: \.isVoiceMessage)
        // Read before the composer is cleared, which drops the banner along with the draft.
        let replyContext = replyDraftContextByConversation[draftKey]
        clearComposerAfterSend(for: draftKey, mediaAttachments: mediaAttachments)
        beginPendingOutgoingMediaSend(
            PendingOutgoingMediaMessage(
                attachments: mediaAttachments,
                caption: carriesVoiceMessage ? "" : caption,
                replyContext: replyContext
            ),
            for: draftKey,
            account: account,
            client: client
        )
    }

    /// Empties one conversation's composer.
    ///
    /// Always clears via the captured `draftKey`, never the `draftText`/`replyDraftContext`
    /// setters — those resolve their key from the *live* selection, so if the user switched chats
    /// during a send they would wipe the newly selected conversation's composer instead of the one
    /// we sent from. Attachments staged *since* the snapshot survive: paste, drop and the importer
    /// all still work while a send is in flight.
    private func clearComposerAfterSend(
        for draftKey: ComposerDraftKey,
        mediaAttachments: [PendingMediaAttachment]
    ) {
        draftTextByConversation[draftKey] = nil
        composerMentionSelectionsByConversation[draftKey] = nil
        replyDraftContextByConversation[draftKey] = nil
        mediaAttachments.forEach { cancelPendingMediaUpload($0.id) }
        let sentIds = Set(mediaAttachments.map(\.id))
        let remainingAttachments = (pendingMediaAttachmentsByConversation[draftKey] ?? [])
            .filter { !sentIds.contains($0.id) }
        pendingMediaAttachmentsByConversation[draftKey] = remainingAttachments.isEmpty ? nil : remainingAttachments
    }

    /// Files the plaintext we just published under the same cache key the bubble will look it up
    /// by, so an outgoing attachment renders from disk instead of round-tripping through Blossom.
    ///
    /// This is the durable copy, and it is what every render after the first one reads. The *first*
    /// frame of the published row cannot come from here — opening the container, decrypting and
    /// verifying is asynchronous, so a row that waited on it came up on a spinner over bytes this
    /// process was still holding; it is primed from the outgoing message's own attachments instead
    /// (`primeOwnSendMediaDownload`).
    func cacheOutgoingMediaPlaintext(
        _ attachments: [PendingMediaAttachment],
        references: [MediaAttachmentReferenceFfi],
        accountId: String,
        groupIdHex: String
    ) async {
        // An attachment over the inline cap would evict most of the cache on its own, and MDK
        // already retains the bytes it sent, so the bubble reads it back from there instead.
        for (attachment, reference) in zip(attachments, references)
        where OutgoingMediaDraftProcessor.isInline(attachment) {
            let cacheKey = MessageMediaDiskCacheKey(
                accountId: accountId,
                groupIdHex: groupIdHex,
                reference: reference
            )
            await mediaDiskCache.store(
                MessageMediaDownload(
                    data: attachment.data,
                    fileName: attachment.fileName,
                    mediaType: attachment.mediaType,
                    sizeBytes: UInt64(attachment.data.count),
                    // The id the cache would hand a read of this entry, so a row primed from the
                    // send's own plaintext and one that later re-reads it from disk share a payload
                    // identity — and with it one decoded image.
                    payloadId: cacheKey.payloadID
                ),
                for: cacheKey
            )
        }
    }

    @discardableResult
    func replaceMessages(
        _ messages: [MessageItem],
        groupIdHex: String,
        paging: TimelinePagingState? = nil,
        editMutations: [MessageEditMutation] = []
    ) -> Bool {
        // The window is already ordered, deduped, and capped by the runtime subscription,
        // so render it as-is. The per-chat id/lookup caches live on the store
        // (`MessageTimelineStore.replace` rebuilds them); we only mark this chat as the one
        // cached window.
        let nextPaging = paging ?? timelinePagingByChat[groupIdHex] ?? .empty
        let timelineStore = ensureMessageTimelineStore(for: groupIdHex)

        for (storeGroupId, store) in messageTimelineStores where storeGroupId != groupIdHex {
            store.clear()
        }

        cachedMessageChatIds = [groupIdHex]
        messageTimelineStores = [groupIdHex: timelineStore]
        let didChangeMediaAttachments = timelineStore.replace(
            with: messages,
            editMutations: editMutations,
            windowLimit: Self.timelineWindowLimit
        )
        if timelinePagingByChat.count == 1, timelinePagingByChat[groupIdHex] != nil {
            timelinePagingByChat[groupIdHex] = nextPaging
        } else {
            timelinePagingByChat = [groupIdHex: nextPaging]
        }
        finishTimelineInitialLoad(groupIdHex: groupIdHex)
        pruneMediaDownloadCache(keeping: groupIdHex)
        return didChangeMediaAttachments
    }

    func pruneMessageCache(keeping groupIdHex: String?) {
        defer {
            pruneMediaDownloadCache(keeping: groupIdHex)
        }

        guard let groupIdHex else {
            for store in messageTimelineStores.values {
                store.clear()
            }
            cachedMessageChatIds = []
            messageTimelineStores = [:]
            timelinePagingByChat = [:]
            timelineInitialLoadGroupId = nil
            return
        }

        // Keep only the surviving chat's store and drop the rest. Whether the survivor stays
        // "cached" mirrors the old behaviour: it was cached iff its window had been recorded
        // (now tracked by `cachedMessageChatIds`) rather than merely having an empty store.
        let survivorWasCached = cachedMessageChatIds.contains(groupIdHex)
        if let timelineStore = messageTimelineStores[groupIdHex] {
            for (storeGroupId, store) in messageTimelineStores where storeGroupId != groupIdHex {
                store.clear()
            }
            messageTimelineStores = [groupIdHex: timelineStore]
            cachedMessageChatIds = survivorWasCached ? [groupIdHex] : []
        } else {
            for store in messageTimelineStores.values {
                store.clear()
            }
            messageTimelineStores = [:]
            cachedMessageChatIds = []
        }
        if let paging = timelinePagingByChat[groupIdHex] {
            timelinePagingByChat = [groupIdHex: paging]
        } else {
            timelinePagingByChat = [:]
        }
        if timelineInitialLoadGroupId != groupIdHex {
            timelineInitialLoadGroupId = nil
        } else if messageTimelineStores[groupIdHex]?.isLoaded == true {
            timelineInitialLoadGroupId = nil
        }
    }

    func beginTimelineInitialLoadIfNeeded(groupIdHex: String) {
        if !ensureMessageTimelineStore(for: groupIdHex).isLoaded {
            timelineInitialLoadGroupId = groupIdHex
        } else if timelineInitialLoadGroupId == groupIdHex {
            timelineInitialLoadGroupId = nil
        }
    }

    func finishTimelineInitialLoad(groupIdHex: String) {
        if timelineInitialLoadGroupId == groupIdHex {
            timelineInitialLoadGroupId = nil
        }
    }

    /// Advances the read marker to the newest row MarmotKit counts as unread activity. With
    /// `visibleMessageIds`, only rows the transcript reports on screen are candidates, so rows
    /// loaded below the viewport (under an unread divider, or past a reader scrolled up) stay
    /// unread until the user reaches them.
    func markLatestVisibleMessageRead(
        groupIdHex: String,
        account: AccountItem,
        client: any MarmotRuntime,
        within visibleMessageIds: Set<String>? = nil
    ) async {
        guard activeAccountId == account.id, selectedChat?.id == groupIdHex else { return }
        // A selected chat is necessary but not sufficient: only advance the read marker
        // when the app is active and the conversation window is actually visible. If the
        // user has switched away or the window is hidden/minimized, incoming live deltas
        // must not silently clear unread state for messages they have not seen — this
        // mirrors the focus gate the notification path already applies in
        // handleNotificationUpdate(_:). Marking is deferred until the conversation becomes
        // visible again (see handleConversationVisibilityChange()).
        guard selectedConversationIsVisible() else { return }
        // The newest row MarmotKit counts as unread activity, not just the newest chat message:
        // parking the marker on a chat message left trailing member changes unread for good.
        let isAuthoritativeGroup = selectedChat?.isAuthoritativeGroup ?? false
        guard
            let latest = latestReadableActivityMessage(
                groupIdHex: groupIdHex,
                isAuthoritativeGroup: isAuthoritativeGroup,
                within: visibleMessageIds
            )
        else {
            return
        }
        let marker = ReadMarker(sentAt: latest.sentAt, messageId: latest.id)
        let currentMarker = lastMarkedReadMarkers[groupIdHex]
        guard currentMarker != marker else { return }
        guard currentMarker.map({ $0 < marker }) ?? true else { return }
        lastMarkedReadMarkers[groupIdHex] = marker

        do {
            let row = try await commitReadMarker(
                marker,
                groupIdHex: groupIdHex,
                account: account,
                client: client
            )
            if let row {
                await applyChatRow(row, account: account, shouldEnrich: false)
            }
        } catch {
            // Account switches clear these dictionaries, so never repopulate them for a stale
            // account. A same-account chat switch is different: roll back the per-group slot so
            // returning to the conversation can retry the failed marker.
            guard activeAccountId == account.id else { return }
            lastMarkedReadMarkers[groupIdHex] = ReadMarker.afterFailedOptimisticAdvance(
                current: lastMarkedReadMarkers[groupIdHex],
                attempted: marker,
                confirmed: lastConfirmedReadMarkers[groupIdHex]
            )
            if selectedChat?.id == groupIdHex {
                setBackgroundStatus(UserFacingError.message(for: error))
            }
        }
    }

    func latestReadableActivityMessage(
        groupIdHex: String,
        isAuthoritativeGroup: Bool,
        within visibleMessageIds: Set<String>? = nil
    ) -> MessageItem? {
        ensureMessageTimelineStore(for: groupIdHex).messages.last { message in
            message.countsAsReadActivity(inAuthoritativeGroup: isAuthoritativeGroup) && !message.isDeleted
                && visibleMessageIds.map { $0.contains(message.id) } ?? true
        }
    }

    /// Sends `markTimelineMessageRead` for `marker` and reconciles the account's confirmed marker
    /// state if `account` is still active when the FFI returns.
    func commitReadMarker(
        _ marker: ReadMarker,
        groupIdHex: String,
        account: AccountItem,
        client: any MarmotRuntime
    ) async throws -> ChatListRowFfi? {
        let accountRef = account.accountRef
        let messageId = marker.messageId
        let row = try await FFIExecutor.run {
            try client.markTimelineMessageRead(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                messageIdHex: messageId
            )
        }
        // Read-marker bookkeeping belongs to the account/group, not to the currently
        // selected conversation. Navigating to another chat while the FFI is in flight
        // must not discard a successful commit or leave the confirmed marker stale.
        guard activeAccountId == account.id else { return nil }
        let committedState = ReadMarker.afterSuccessfulCommit(
            current: lastMarkedReadMarkers[groupIdHex],
            confirmed: lastConfirmedReadMarkers[groupIdHex],
            attempted: marker
        )
        lastMarkedReadMarkers[groupIdHex] = committedState.current
        lastConfirmedReadMarkers[groupIdHex] = committedState.confirmed
        return row
    }

    /// Flush any read-marking that was deferred while the conversation was not visible.
    ///
    /// `markLatestVisibleMessageRead(_:)` refuses to advance the read marker while the app
    /// is inactive or its conversation window has no visible key window, so messages that
    /// arrive while the user is away stay unread. When the conversation becomes visible
    /// again it is safe to advance the marker to the latest visible message. Call this from
    /// app/window activation hooks (see ContentView). A projected conversation passes the
    /// messages its transcript reports on screen, so focus marks only what the user can see.
    func handleConversationVisibilityChange(visibleMessageIds: Set<String>? = nil) async {
        guard selectedConversationIsVisible() else { return }
        guard let client, let activeAccount, let selectedChat else { return }
        await markLatestVisibleMessageRead(
            groupIdHex: selectedChat.id,
            account: activeAccount,
            client: client,
            within: visibleMessageIds
        )
    }
}

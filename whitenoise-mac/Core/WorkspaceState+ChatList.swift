//
//  WorkspaceState+ChatList.swift
//  whitenoise-mac
//
//  ChatList behavior extracted from WorkspaceState.swift (no behavior change).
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
    func isMutatingChatPreferences(_ chat: ChatItem) -> Bool {
        mutatingChatPreferenceIds.contains(chat.id)
    }

    func setChatManuallyUnread(_ chat: ChatItem, manuallyUnread: Bool) async {
        guard let client, let activeAccount, !mutatingChatPreferenceIds.contains(chat.id) else { return }
        let accountId = activeAccount.id
        mutatingChatPreferenceIds.insert(chat.id)
        defer { mutatingChatPreferenceIds.remove(chat.id) }
        do {
            _ = try await FFIExecutor.run {
                try client.setChatManuallyUnread(
                    accountRef: activeAccount.accountRef,
                    groupIdHex: chat.id,
                    manuallyUnread: manuallyUnread
                )
            }
        } catch {
            guard activeAccountId == accountId else { return }
            let message = UserFacingError.message(for: error)
            lastError = message
            setBackgroundStatus(message)
        }
    }

    @discardableResult
    func setChatMuted(_ chat: ChatItem, duration: TimeInterval?) async -> ChatNotificationSettings? {
        guard let client, let activeAccount, !mutatingChatPreferenceIds.contains(chat.id) else { return nil }
        let accountId = activeAccount.id
        let mutedUntilMs = duration.map {
            Int64((Date().timeIntervalSince1970 + $0) * 1_000)
        }
        mutatingChatPreferenceIds.insert(chat.id)
        defer { mutatingChatPreferenceIds.remove(chat.id) }
        do {
            let updatedFfi = try await FFIExecutor.run {
                try client.setChatMuted(
                    accountRef: activeAccount.accountRef,
                    groupIdHex: chat.id,
                    mutedUntilMs: mutedUntilMs
                )
            }
            guard activeAccountId == accountId else { return nil }
            let updated = ChatNotificationSettings(ffi: updatedFfi)
            await reloadChats(forceFreshSnapshot: true)
            return updated
        } catch {
            guard activeAccountId == accountId else { return nil }
            let message = UserFacingError.message(for: error)
            lastError = message
            setBackgroundStatus(message)
            return nil
        }
    }

    @discardableResult
    func clearChatMuted(_ chat: ChatItem) async -> ChatNotificationSettings? {
        guard let client, let activeAccount, !mutatingChatPreferenceIds.contains(chat.id) else { return nil }
        let accountId = activeAccount.id
        mutatingChatPreferenceIds.insert(chat.id)
        defer { mutatingChatPreferenceIds.remove(chat.id) }
        do {
            let updatedFfi = try await FFIExecutor.run {
                try client.clearChatMuted(accountRef: activeAccount.accountRef, groupIdHex: chat.id)
            }
            guard activeAccountId == accountId else { return nil }
            let updated = ChatNotificationSettings(ffi: updatedFfi)
            await reloadChats(forceFreshSnapshot: true)
            return updated
        } catch {
            guard activeAccountId == accountId else { return nil }
            let message = UserFacingError.message(for: error)
            lastError = message
            setBackgroundStatus(message)
            return nil
        }
    }

    func reloadChats(forceFreshSnapshot: Bool = false) async {
        guard client != nil, let activeAccount else {
            cancelChatListReload()
            return
        }

        let accountId = activeAccount.id

        // Coalesce concurrent reloads for the same account onto the same subscription/snapshot
        // pass by default. Post-mutation callers can force a fresh pass so they never await a
        // snapshot that was already in flight before the mutation completed.
        if !forceFreshSnapshot, let existing = reloadChatsTask, reloadChatsTaskAccountId == accountId {
            await existing.value
            return
        }

        // A reload for a different account, or a forced post-mutation reload for the same account,
        // supersedes the stale in-flight owner. The stale task may still resume after an FFI await,
        // so `performChatListReload` checks for its cancellation before every state write.
        reloadChatsTask?.cancel()

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performChatListReload(accountId: accountId)
        }
        reloadChatsTask = task
        reloadChatsTaskAccountId = accountId

        await task.value

        // Only clear ownership if no newer reload has since taken over this slot.
        if reloadChatsTask == task {
            reloadChatsTask = nil
            reloadChatsTaskAccountId = nil
        }
    }

    func performChatListReload(accountId: String) async {
        guard let client, let activeAccount, activeAccount.id == accountId else { return }
        let askedAt = ContinuousClock.now

        do {
            let snapshot = try await client.presentedChatList(
                accountRef: activeAccount.accountRef,
                includeArchived: true
            )
            await applyPresentedChatListSnapshot(snapshot, account: activeAccount, askedAt: askedAt)

            guard activeAccountId == accountId, !Task.isCancelled else { return }
            await selectInitialChatIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            guard activeAccountId == accountId, !Task.isCancelled else { return }
            lastError = UserFacingError.message(for: error)
        }
    }

    func cancelChatListReload() {
        reloadChatsTask?.cancel()
        reloadChatsTask = nil
        reloadChatsTaskAccountId = nil
    }

    /// Puts a complete chat list in place of the one before, unless that one is newer. The subscription and the
    /// presentation remain owned by `ChatListViewModel`; what this app holds for the chats that are gone, or that
    /// MDK replaced, goes or moves in the same step.
    func applyPresentedChatListSnapshot(
        _ snapshot: PresentedChatListSnapshotFfi,
        account: AccountItem,
        askedAt: ContinuousClock.Instant = .now,
        avatarBytesByReference: [String: AvatarBytesFfi] = [:]
    ) async {
        guard activeAccountId == account.id else { return }

        let rows = snapshot.rows
        // The chats this account has something in memory for. One that could not be looked up with an
        // earlier list has no row any more, but still has the rest.
        let composerKeys =
            dirtyComposerDraftKeys
            .union(draftTextByConversation.keys)
            .union(composerMentionSelectionsByConversation.keys)
            .union(replyDraftContextByConversation.keys)
            .union(editingMessageContextByConversation.keys)
            .union(pendingMediaAttachmentsByConversation.keys)
            .union(outgoingMessages.byChat.keys)
        var inMemoryChatIds = Set(composerKeys.filter { $0.accountId == account.id }.map(\.chatId))
            .union((chatsByAccount[account.id] ?? []).map(\.id))
            .union((archivedChatsByAccount[account.id] ?? []).map(\.id))
        if case .chat(let selectedGroupId) = selection { inMemoryChatIds.insert(selectedGroupId) }
        // MDK may have replaced those the list does not have, and those with a record on disk. They are
        // looked up with every list, so that one it could not place at first is found later.
        var missingChatIds =
            inMemoryChatIds
            .union(hiddenMessageIdsByChat.keys.filter { $0.accountId == account.id }.map(\.groupIdHex))
        if let lastChatId = chatRestorationStore.targetGroupId(forOwnerAccountIdHex: account.accountIdHex) {
            missingChatIds.insert(lastChatId)
        }
        if let client {
            missingChatIds.formUnion(
                ReadAloudAutoReadFileStore.chats(accountId: account.id, storageRootPath: client.storageRootPath))
            missingChatIds.formUnion(
                MessageTranslationSettingsFileStore.chatsWithChoice(
                    accountId: account.id, storageRootPath: client.storageRootPath))
        }
        missingChatIds.subtract(rows.map(\.row.groupIdHex))
        var successors: [String: String] = [:]
        var unresolvedChatIds: Set<String> = []
        if let client, !missingChatIds.isEmpty {
            (successors, unresolvedChatIds) = await client.reinitSuccessors(
                ofChats: missingChatIds, accountRef: account.accountRef)
        }
        guard activeAccountId == account.id, !Task.isCancelled else { return }
        let reading = ChatListReading(snapshot: snapshot, account: account, askedAt: askedAt)
        if let newestChatList = newestChatLists[account.id], !reading.isNewer(than: newestChatList) { return }
        newestChatLists[account.id] = reading
        rememberDirectPeers(presentedBy: rows, accountId: account.id)
        let nicknames = contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        let item: (PresentedChatRowFfi) -> ChatItem = { presented in
            // New pictures follow the list (`redrawChats`). Until then a chat keeps the one it has, as long
            // as MDK has any for it.
            let picture = AvatarAssetReads.readableReferences([presented.avatarAsset]).first.flatMap {
                AvatarAssetReads.drawablePayload(avatarBytesByReference[$0])
                    ?? self.chatItem(accountId: account.id, chatId: presented.row.groupIdHex)?.groupImagePayload
            }
            return self.chatItem(from: presented, account: account, nicknames: nicknames, picture: picture)
        }
        let activeItems = rows.filter { !$0.row.archived }.map(item)
        let archivedItems = rows.filter(\.row.archived).map(item)

        let previousActiveChatIds = Set((chatsByAccount[account.id] ?? []).map(\.id))
        let nextArchivedChatIds = Set(archivedItems.map(\.id))

        // Only chats that are gone, or were replaced, lose what is in memory for them. One that merely
        // moves active↔archived is not missing, and nothing is known yet about the unresolved ones.
        let removedChatIds = inMemoryChatIds.intersection(missingChatIds)
            .subtracting(unresolvedChatIds)
            .union(successors.keys)
        let selectedChatWasRemoved: Bool
        let selectedChatSuccessor: String?
        let selectedActiveChatMovedToArchive: Bool
        if case .chat(let selectedGroupId) = selection {
            selectedChatWasRemoved = removedChatIds.contains(selectedGroupId)
            selectedChatSuccessor = successors[selectedGroupId]
            selectedActiveChatMovedToArchive =
                previousActiveChatIds.contains(selectedGroupId)
                && nextArchivedChatIds.contains(selectedGroupId)
        } else {
            selectedChatWasRemoved = false
            selectedChatSuccessor = nil
            selectedActiveChatMovedToArchive = false
        }

        for (groupId, successorId) in successors {
            migrateHostLocalStateForReinitSuccessor(from: groupId, to: successorId, account: account)
        }
        for groupId in removedChatIds {
            teardownRemovedChatPerChatState(groupIdHex: groupId, accountId: account.id)
        }
        mirrorPinnedChatIds(from: rows.map(\.row), forAccountId: account.id)
        let sortedActiveItems = sortedActiveChatItems(activeItems, forAccountId: account.id)
        setChats(sortedActiveItems, forAccountId: account.id)
        setArchivedChats(sortedChatItems(archivedItems), forAccountId: account.id)
        if let selectedChatSuccessor {
            followReinitSuccessor(successorGroupIdHex: selectedChatSuccessor)
        } else if selectedChatWasRemoved || selectedActiveChatMovedToArchive {
            transitionAfterSelectedActiveChatBecameUnavailable(
                remainingActiveChats: chatsByAccount[account.id] ?? [])
        }
        dismissGroupImagePickerIfSelectedChatUnavailable()
        cancelVoiceRecordingIfSelectedMembershipEnded()
        if let client {
            // On a newly linked device, chats arrive before MDK's directory has seen their people, so request
            // their profiles here rather than waiting for the user to open each chat. MDK brings the names of
            // those still in a chat by itself; the ones who left are named after what this app recorded.
            // TODO(marmotkit-next-rc): Switch to MDK's batched profile refresh API (#4231) once it
            // lands in the next MarmotKit RC.
            requestPeerProfileRefresh(
                PresentedChatRowFfi.unresolvedPeerProfileIds(in: rows, activeAccountIdHex: account.accountIdHex)
                    + departedPeers(of: rows, accountId: account.id).values.map(\.accountIdHex)
            )

            // A preview mentioning someone in a group this launch has not opened would keep its "@npub1…"
            // for good. Fetch just those rosters: landing one evicts the group's mention names, the rows
            // re-render named, and `storeGroupMembers` queues the profile refresh that names a member the
            // roster has no name for.
            for presented in rows
            where presented.previewMentionsAnyone && groupMemberDetailsCache[presented.row.groupIdHex] == nil {
                let groupIdHex = presented.row.groupIdHex
                Task { _ = await self.cachedGroupMembers(groupIdHex: groupIdHex, account: account, client: client) }
            }
            findDepartedPeers(of: rows, account: account, client: client)
        }
        // AccountScope's live account-attention projection owns rail badges. Chat rows no longer
        // trigger a second one-shot unread query.
    }

    private func chatItem(
        from presented: PresentedChatRowFfi,
        account: AccountItem,
        nicknames: ContactNicknames,
        picture: DownloadedMediaPayload?
    ) -> ChatItem {
        ChatItem(
            presented: presented,
            activeAccountIdHex: account.accountIdHex,
            nicknames: nicknames,
            avatarPayload: picture,
            mentionNames: presented.previewMentionsAnyone
                ? cachedMentionNames(groupIdHex: presented.row.groupIdHex) : [:],
            rememberedPeer: { rememberedDirectPeer(groupIdHex: $0, accountId: account.id) }
        )
    }

    /// Draws the chats of the newest list again, because a name or their pictures have arrived since. No chat comes
    /// or goes by it, and one this app has just created itself stays as it is.
    func redrawChats(account: AccountItem, pictures: [String: AvatarBytesFfi]? = nil) {
        guard activeAccountId == account.id, let newestChatList = newestChatLists[account.id] else { return }
        let presentedRows = Dictionary(
            newestChatList.snapshot.rows.map { ($0.row.groupIdHex, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let nicknames = contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        let redrawn = { (chats: [ChatItem]) in
            chats.map { chat in
                guard let presented = presentedRows[chat.id] else { return chat }
                let picture = if let pictures { presented.picture(from: pictures) } else { chat.groupImagePayload }
                return self.chatItem(from: presented, account: account, nicknames: nicknames, picture: picture)
            }
        }
        setChats(sortedActiveChatItems(redrawn(activeChats), forAccountId: account.id), forAccountId: account.id)
        setArchivedChats(sortedChatItems(redrawn(archivedChats)), forAccountId: account.id)
    }

    /// Two chat-list flips swap the selected chat's composer (its recording Stop/Cancel controls
    /// included) for a notice: this account's membership ending (left/removed), and the group
    /// itself ending or having ended — an admin elsewhere can disband it while this account is
    /// still a member, and the core then refuses the send anyway. Any chat-list update that can
    /// carry either flip must also tear down an in-progress recorder — the microphone must never
    /// stay hot with no visible way to stop it (#311). An open chat without a row shows no composer
    /// either.
    func cancelVoiceRecordingIfSelectedMembershipEnded() {
        guard isRecordingVoiceMessage else { return }
        if let chat = selectedChat, !chat.isNoLongerMember, chat.lifecycle.allowsMessaging { return }
        cancelVoiceRecording()
    }

    /// Clears per-chat cached state when a conversation disappears from the account.
    /// Does not mutate chat lists or selection — callers own those updates. Nothing stored goes here:
    /// a chat in quarantine is missing from the list too, and comes back.
    func teardownRemovedChatPerChatState(groupIdHex: String, accountId: String) {
        invalidateGroupMembers(for: groupIdHex)
        resetDepartedPeerSearch(groupIdHex: groupIdHex)
        clearComposerDrafts(for: [groupIdHex], accountId: accountId)
        lastMarkedReadMarkers[groupIdHex] = nil
        lastConfirmedReadMarkers[groupIdHex] = nil
        conversationMetadataByChat[groupIdHex] = nil
        conversationMetadataGenerationByChat[groupIdHex] = nil
    }

    /// Moves what this app keeps under a chat's id from a stitched ReInit predecessor to its
    /// successor BEFORE ordinary removal teardown clears the predecessor key. MDK moves its own:
    /// saved drafts, pins, mutes and the read position.
    func migrateHostLocalStateForReinitSuccessor(
        from predecessorGroupIdHex: String,
        to successorGroupIdHex: String,
        account: AccountItem
    ) {
        let accountId = account.id
        moveHiddenMessages(accountId: accountId, from: predecessorGroupIdHex, to: successorGroupIdHex)
        if chatRestorationStore.targetGroupId(forOwnerAccountIdHex: account.accountIdHex) == predecessorGroupIdHex {
            chatRestorationStore.setTarget(
                groupIdHex: successorGroupIdHex, forOwnerAccountIdHex: account.accountIdHex)
        }
        if let client {
            ReadAloudAutoReadFileStore.moveChat(
                from: predecessorGroupIdHex, to: successorGroupIdHex, accountId: accountId,
                storageRootPath: client.storageRootPath)
            MessageTranslationSettingsFileStore.moveChat(
                from: predecessorGroupIdHex, to: successorGroupIdHex, accountId: accountId,
                storageRootPath: client.storageRootPath)
            ChatReplacement(
                accountId: accountId, oldGroupIdHex: predecessorGroupIdHex, newGroupIdHex: successorGroupIdHex
            ).announce(from: client)
        }
        let oldKey = ComposerDraftKey(accountId: accountId, chatId: predecessorGroupIdHex)
        let newKey = ComposerDraftKey(accountId: accountId, chatId: successorGroupIdHex)
        // The composer moves as a whole, and only while the new chat has none of its own: once that one
        // has read the draft MDK moved, the old composer is out of date. A chat that only its stored
        // settings still name has no composer to move, and leaves the new chat's as it is.
        let oldChatHasComposer =
            editingMessageContextByConversation[oldKey] != nil || !composerDraftContents(for: oldKey).isEmpty
        if oldChatHasComposer, composerDraftRestores[newKey] != .settled {
            draftTextByConversation[newKey] = draftTextByConversation.removeValue(forKey: oldKey)
            composerMentionSelectionsByConversation[newKey] =
                composerMentionSelectionsByConversation.removeValue(forKey: oldKey)
            replyDraftContextByConversation[newKey] = replyDraftContextByConversation.removeValue(forKey: oldKey)
            pendingMediaAttachmentsByConversation[newKey] =
                pendingMediaAttachmentsByConversation.removeValue(forKey: oldKey)
            editingMessageContextByConversation[newKey] =
                editingMessageContextByConversation.removeValue(forKey: oldKey)
        }
        outgoingMessages.move(from: oldKey, to: newKey)
        // A change typed too late to be in the draft MDK moved still has to be saved. To MDK both ids
        // name one draft, so a save already on its way for the old one goes first, and what the new
        // chat's composer holds is saved over it.
        if dirtyComposerDraftKeys.contains(oldKey) {
            composerDraftDidChange(for: newKey, after: composerDraftPersistenceTasks[oldKey])
        }
    }

    /// Follows a ReInit successor group seamlessly after MDK stitches `G_old -> G_new`.
    func followReinitSuccessor(successorGroupIdHex: String) {
        leaveActiveConversation()
        closeGroupImagePicker()
        selection = .chat(successorGroupIdHex)
    }

    /// When the selected active chat is removed or archived, leave its live resources and select
    /// the most recent remaining active chat.
    func transitionAfterSelectedActiveChatBecameUnavailable(remainingActiveChats: [ChatItem]) {
        leaveActiveConversation()
        closeGroupImagePicker()
        let nextChat = mostRecentChat(in: remainingActiveChats)
        selection = nextChat.map { .chat($0.id) }
    }

    /// Picks the conversation for an account that has none selected — at launch, and again once a
    /// switch's fresh snapshot lands. The active account's remembered chat outranks its most recent
    /// one, which is what makes the memory account-scoped in effect and not just in storage.
    func selectInitialChatIfNeeded() async {
        guard selection == nil else { return }

        let outcome = resolveRememberedChatForActiveAccount()
        guard let chat = outcome.chat ?? mostRecentChat(in: activeChats.filter { !$0.belongsToLeft }) else { return }

        withRememberedChatPreserved(outcome.preservesMemory) { selection = .chat(chat.id) }
        closeNewChatComposer()
        if let accountId = activeAccountId {
            await restoreComposerDraftIfNeeded(accountId: accountId, groupIdHex: chat.id)
        }
    }

    func mostRecentChat(in chatItems: [ChatItem]) -> ChatItem? {
        ChatListOrdering.mostRecent(in: chatItems)
    }

    func sortedChatItems(_ chatItems: [ChatItem]) -> [ChatItem] {
        ChatListOrdering.sorted(chatItems)
    }

    func resolvedPeerFFI(
        accountIdHex: String,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ResolvedPeerFFI? {
        let cached = peerProfileFFICache[accountIdHex]
        if let cached, cached.isFresh(now: nowProvider(), ttl: Self.peerProfileCacheTTL) {
            return cached.resolved
        }

        let resolved = try? await FFIExecutor.run {
            ResolvedPeerFFI(accountIdHex: accountIdHex, client: client)
        }
        if activeAccountId == activeAccount.id, let resolved {
            // Stamp with a timestamp sampled *after* the off-main lookup returns, not the
            // pre-lookup `now`, so a slow batch doesn't shorten the entry's effective TTL
            // (whitenoise-mac#181).
            peerProfileFFICache[accountIdHex] = CachedPeerProfile(resolved: resolved, resolvedAt: nowProvider())
            // Whoever asked, it is news to everything else that shows this person.
            if resolved.isComplete, resolved != cached?.resolved {
                schedulePeerProfileReprojection(ids: CollectionOfOne(accountIdHex))
            }
        }
        return resolved
    }
}

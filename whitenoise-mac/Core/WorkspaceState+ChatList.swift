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

    func setChatMuted(_ chat: ChatItem, duration: TimeInterval?) async {
        guard let client, let activeAccount, !mutatingChatPreferenceIds.contains(chat.id) else { return }
        let accountId = activeAccount.id
        let mutedUntilMs = duration.map {
            Int64((Date().timeIntervalSince1970 + $0) * 1_000)
        }
        mutatingChatPreferenceIds.insert(chat.id)
        defer { mutatingChatPreferenceIds.remove(chat.id) }
        do {
            _ = try await FFIExecutor.run {
                try client.setChatMuted(
                    accountRef: activeAccount.accountRef,
                    groupIdHex: chat.id,
                    mutedUntilMs: mutedUntilMs
                )
            }
            guard activeAccountId == accountId else { return }
            await reloadChats(forceFreshSnapshot: true)
        } catch {
            guard activeAccountId == accountId else { return }
            let message = UserFacingError.message(for: error)
            lastError = message
            setBackgroundStatus(message)
        }
    }

    func clearChatMuted(_ chat: ChatItem) async {
        guard let client, let activeAccount, !mutatingChatPreferenceIds.contains(chat.id) else { return }
        let accountId = activeAccount.id
        mutatingChatPreferenceIds.insert(chat.id)
        defer { mutatingChatPreferenceIds.remove(chat.id) }
        do {
            _ = try await FFIExecutor.run {
                try client.clearChatMuted(accountRef: activeAccount.accountRef, groupIdHex: chat.id)
            }
            guard activeAccountId == accountId else { return }
            await reloadChats(forceFreshSnapshot: true)
        } catch {
            guard activeAccountId == accountId else { return }
            let message = UserFacingError.message(for: error)
            lastError = message
            setBackgroundStatus(message)
        }
    }

    func reloadChats(forceFreshSnapshot: Bool = false) async {
        guard client != nil, let activeAccount else {
            cancelChatListReload()
            cancelChatListEnrichment()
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
        cancelChatListEnrichment()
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

    /// Cancels in-flight chat-list enrichment work (departed-DM backfill and unnamed-group
    /// roster reads). Live prepared chat-list observation belongs to `AccountScope.ChatListViewModel`.
    func cancelChatListEnrichment() {
        chatListEnrichmentTask?.cancel()
        chatListEnrichmentTask = nil
        chatListRowEnrichment.cancelAll()
    }

    func applyChatRows(
        _ rows: [ChatListRowFfi],
        account: AccountItem,
        preparedRows: [String: PresentedChatRowFfi] = [:],
        preparedAvatarBytes: [String: AvatarBytesFfi]? = nil,
        reading: ChatListReading? = nil
    ) async {
        guard activeAccountId == account.id else { return }

        let activeRows = rows.filter { !$0.archived }
        let archivedRows = rows.filter(\.archived)
        let nicknames = contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        let avatarBytesByReference: [String: AvatarBytesFfi]
        if let preparedAvatarBytes {
            avatarBytesByReference = preparedAvatarBytes
        } else {
            avatarBytesByReference = [:]
        }
        // The chats this account has something in memory for. One that could not be looked up with an
        // earlier list has no row any more, but still has the rest.
        let composerKeys =
            dirtyComposerDraftKeys
            .union(draftTextByConversation.keys)
            .union(composerMentionSelectionsByConversation.keys)
            .union(replyDraftContextByConversation.keys)
            .union(editingMessageContextByConversation.keys)
            .union(pendingMediaAttachmentsByConversation.keys)
            .union(pendingOutgoingMediaMessagesByConversation.keys)
            .union(pendingOutgoingTextMessagesByConversation.keys)
            .union(outgoingTextSendTasks.keys)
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
        missingChatIds.subtract(rows.map(\.groupIdHex))
        var successors: [String: String] = [:]
        var unresolvedChatIds: Set<String> = []
        if let client, !missingChatIds.isEmpty {
            (successors, unresolvedChatIds) = await client.reinitSuccessors(
                ofChats: missingChatIds, accountRef: account.accountRef)
        }
        guard activeAccountId == account.id, !Task.isCancelled else { return }
        if let reading {
            if let newestChatList, newestChatList.account.id == account.id, reading.isOlder(than: newestChatList) {
                return
            }
            newestChatList = reading
        }
        // MDK stops presenting a direct chat's peer once this account leaves it, and the prepared
        // list never runs the enrichment that records one — so record it while it is presented.
        // Recorded in one batch, before the rows below read it: one write for the whole snapshot.
        var presentedPeers: [String: RememberedDirectPeer] = [:]
        var groupIdsToForgetPeer: [String] = []
        for prepared in preparedRows.values {
            let groupIdHex = prepared.row.groupIdHex
            let recorded = rememberedDirectPeer(groupIdHex: groupIdHex, accountId: account.id)
            if let peer = RememberedDirectPeer(presented: prepared, recorded: recorded) {
                presentedPeers[groupIdHex] = peer
            } else if recorded != nil, PeerDisplayText.sanitize(prepared.row.groupName) != nil {
                // Naming a formerly nameless two-person chat turns it into a named group; drop
                // any remembered peer immediately so clearing the name later cannot resurrect it.
                groupIdsToForgetPeer.append(groupIdHex)
            }
        }
        rememberDirectPeers(presentedPeers, accountId: account.id)
        for groupIdHex in groupIdsToForgetPeer {
            forgetDirectPeer(groupIdHex: groupIdHex, accountId: account.id)
        }
        let item: (ChatListRowFfi) -> ChatItem = { row in
            guard let prepared = preparedRows[row.groupIdHex] else {
                return self.baseChatItem(from: row, account: account)
            }
            let departedPeer = ChatItem.departedDirectPeer(
                of: prepared,
                remembered: { self.rememberedDirectPeer(groupIdHex: $0, accountId: account.id) },
                cachedRoster: { self.groupMemberDetailsCache[$0] }
            )
            let peerNickname = (prepared.presentation.peerId?.nilIfBlank ?? departedPeer?.accountIdHex).flatMap {
                nicknames.nickname(forContactAccountIdHex: $0)
            }
            // New pictures follow the list (`showChatPictures`). Until then a chat keeps the one it has, as long
            // as MDK has any for it.
            let avatarPayload = AvatarAssetReads.readableReferences([prepared.avatarAsset]).first.flatMap {
                AvatarAssetReads.drawablePayload(avatarBytesByReference[$0])
                    ?? self.chatItem(accountId: account.id, chatId: row.groupIdHex)?.groupImagePayload
            }
            return ChatItem(
                presented: prepared,
                activeAccountIdHex: account.accountIdHex,
                nickname: peerNickname,
                nicknames: nicknames,
                avatarPayload: avatarPayload,
                mentionNames: prepared.previewMentionsAnyone
                    ? self.cachedMentionNames(groupIdHex: row.groupIdHex) : [:],
                departedPeer: departedPeer
            )
        }
        let activeItems = activeRows.map(item)
        let archivedItems = archivedRows.map(item)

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
        mirrorPinnedChatIds(from: rows, forAccountId: account.id)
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
        if preparedRows.isEmpty {
            startChatListEnrichment(rows: rows, account: account)
        } else if let client {
            // Prepared rows skip `startChatListEnrichment`, which used to trigger kind:0 fetches
            // for unresolved DM peers and group last-message senders. On a newly linked device,
            // chats arrive before MDK's directory has seen those peers, so request their profiles
            // here rather than waiting for the user to open each chat.
            // TODO(marmotkit-next-rc): Switch to MDK's batched profile refresh API (#4231) once it
            // lands in the next MarmotKit RC.
            requestPeerProfileRefresh(
                PresentedChatRowFfi.unresolvedPeerProfileIds(
                    in: preparedRows.values,
                    activeAccountIdHex: account.accountIdHex
                )
            )

            // Prepared rows skip enrichment, which was the only thing that fetched a roster for
            // the chat list — so a preview mentioning someone in a group this launch has not
            // opened would keep its "@npub1…" for good. Fetch just those rosters: landing one
            // evicts the group's mention names, the rows re-render named, and `storeGroupMembers`
            // queues the profile refresh that names a member the roster has no name for.
            for prepared in preparedRows.values
            where prepared.previewMentionsAnyone && groupMemberDetailsCache[prepared.row.groupIdHex] == nil {
                let groupIdHex = prepared.row.groupIdHex
                Task { _ = await self.cachedGroupMembers(groupIdHex: groupIdHex, account: account, client: client) }
            }
            // A direct chat this account left before its peer was ever recorded (one left on an
            // earlier version, or never seen live on this device) has nothing to name it. One
            // enrichment pass reads the roster MDK kept — or the transcript — and records the
            // peer, which re-renders the row named. Once recorded, or found unrecoverable, the
            // row stops qualifying. A pass whose reads failed records neither, so each attempt
            // also holds the next one off for a bounded delay rather than re-running per snapshot.
            let now = nowProvider()
            let unnamedDirectRows = preparedRows.values.compactMap { prepared -> ChatListRowFfi? in
                let groupIdHex = prepared.row.groupIdHex
                guard ChatItem.presentsNoPeerForDirectChat(prepared),
                    rememberedDirectPeer(groupIdHex: groupIdHex, accountId: account.id) == nil,
                    !unrecoverableDirectPeerGroupIds.contains(groupIdHex),
                    chatListRowEnrichment.mayStartBackfill(forGroup: groupIdHex, now: now)
                else { return nil }
                return prepared.row
            }
            startChatListEnrichment(rows: unnamedDirectRows, account: account, replacingCurrent: false)
            for row in unnamedDirectRows {
                chatListRowEnrichment.noteBackfillAttempt(forGroup: row.groupIdHex, now: now)
            }
            // A direct chat the *other* person left is an unnamed `.group` row to MDK — its roster
            // is down to this account — which a real unnamed group also is. Only the roster tells
            // them apart, so read it (once per invalidation; it is cached and observed, which
            // re-renders the sidebar row named). With nobody else left, the enrichment pass names
            // the chat from the remembered peer, or recovers one from the transcript and records
            // it. More than one other member is a real group: drop any peer remembered from when
            // it was a two-person chat. Rate-limited like the backfill above.
            for prepared in preparedRows.values where ChatItem.presentsNoPeerForUnnamedGroup(prepared) {
                let row = prepared.row
                let groupIdHex = row.groupIdHex
                let roster = groupMemberDetailsCache[groupIdHex]
                let needsRoster = roster == nil
                let needsPeer =
                    ChatItem.rosterHasNoOtherMembers(roster)
                    && rememberedDirectPeer(groupIdHex: groupIdHex, accountId: account.id) == nil
                    && !unrecoverableDirectPeerGroupIds.contains(groupIdHex)
                guard needsRoster || needsPeer,
                    chatListRowEnrichment.mayStartBackfill(forGroup: groupIdHex, now: now)
                else { continue }
                chatListRowEnrichment.noteBackfillAttempt(forGroup: groupIdHex, now: now)
                let token = chatListRowEnrichment.beginTask(forGroup: groupIdHex)
                let task = Task { [weak self] in
                    guard let self else { return }
                    defer { self.chatListRowEnrichment.finishTask(forGroup: groupIdHex, token: token) }
                    guard
                        let members = await self.cachedGroupMembers(
                            groupIdHex: groupIdHex,
                            account: account,
                            client: client
                        ),
                        !Task.isCancelled, self.activeAccountId == account.id
                    else { return }
                    let others = Self.otherMembers(in: members, activeAccount: account)
                    if others.count > 1 {
                        self.forgetDirectPeer(groupIdHex: groupIdHex, accountId: account.id)
                    } else if others.isEmpty {
                        await self.enrichChatRows([row], account: account)
                    }
                }
                chatListRowEnrichment.register(task: task, forGroup: groupIdHex, token: token)
            }
        }
        // AccountScope's live account-attention projection owns rail badges. Chat rows no longer
        // trigger a second one-shot unread query.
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

    /// Temporary view-layer bridge from the complete prepared-list contract into the legacy chat
    /// selection store. The subscription and presentation remain owned by `ChatListViewModel`;
    /// this method applies one complete replacement atomically so removed selections, sheets, and
    /// per-chat resources are reconciled in the same pass.
    func applyPresentedChatListSnapshot(
        _ snapshot: PresentedChatListSnapshotFfi,
        account: AccountItem,
        askedAt: ContinuousClock.Instant = .now,
        avatarBytesByReference: [String: AvatarBytesFfi] = [:]
    ) async {
        let prepared = Dictionary(
            snapshot.rows.map { ($0.row.groupIdHex, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        await applyChatRows(
            snapshot.rows.map(\.row),
            account: account,
            preparedRows: prepared,
            preparedAvatarBytes: avatarBytesByReference,
            reading: ChatListReading(snapshot: snapshot, account: account, askedAt: askedAt)
        )
    }

    /// Gives the chats of the newest list their pictures, which `ChatListViewModel` reads after a list has gone
    /// in. No chat comes or goes by them.
    func showChatPictures(_ avatarBytesByReference: [String: AvatarBytesFfi], account: AccountItem) {
        guard activeAccountId == account.id, let newestChatList, newestChatList.account.id == account.id else { return }
        let pictures = Dictionary(
            newestChatList.snapshot.rows.map { ($0.row.groupIdHex, $0.picture(from: avatarBytesByReference)) },
            uniquingKeysWith: { _, latest in latest }
        )
        let pictured = { (chats: [ChatItem]) in
            chats.map { chat in pictures[chat.id].map(chat.replacingGroupImagePayload) ?? chat }
        }
        setChats(pictured(activeChats), forAccountId: account.id)
        setArchivedChats(pictured(archivedChats), forAccountId: account.id)
    }

    /// Clears per-chat cached state when a conversation disappears from the account.
    /// Does not mutate chat lists or selection — callers own those updates. Nothing stored goes here:
    /// a chat in quarantine is missing from the list too, and comes back.
    func teardownRemovedChatPerChatState(groupIdHex: String, accountId: String) {
        invalidateGroupMembers(for: groupIdHex)
        clearComposerDrafts(for: [groupIdHex], accountId: accountId)
        lastMarkedReadMarkers[groupIdHex] = nil
        lastConfirmedReadMarkers[groupIdHex] = nil
        conversationMetadataByChat[groupIdHex] = nil
        conversationMetadataGenerationByChat[groupIdHex] = nil
        groupImagePayloadCache = groupImagePayloadCache.filter {
            !$0.key.hasPrefix("\(accountId)|\(groupIdHex)|")
        }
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
        let oldKey = ComposerDraftKey(accountId: accountId, chatId: predecessorGroupIdHex)
        let newKey = ComposerDraftKey(accountId: accountId, chatId: successorGroupIdHex)
        // The composer moves as a whole, and only while the new chat has none of its own: once that one
        // has read the draft MDK moved, the old composer is out of date.
        if composerDraftRestores[newKey] != .settled {
            draftTextByConversation[newKey] = draftTextByConversation.removeValue(forKey: oldKey)
            composerMentionSelectionsByConversation[newKey] =
                composerMentionSelectionsByConversation.removeValue(forKey: oldKey)
            replyDraftContextByConversation[newKey] = replyDraftContextByConversation.removeValue(forKey: oldKey)
            pendingMediaAttachmentsByConversation[newKey] =
                pendingMediaAttachmentsByConversation.removeValue(forKey: oldKey)
            editingMessageContextByConversation[newKey] =
                editingMessageContextByConversation.removeValue(forKey: oldKey)
        }
        if let pendingText = pendingOutgoingTextMessagesByConversation.removeValue(forKey: oldKey) {
            pendingOutgoingTextMessagesByConversation[newKey, default: []].append(contentsOf: pendingText)
        }
        // What sends those texts, one after the other: the predecessor's teardown would cancel it.
        if let sending = outgoingTextSendTasks.removeValue(forKey: oldKey), outgoingTextSendTasks[newKey] == nil {
            outgoingTextSendTasks[newKey] = sending
        }
        if let pendingMedia = pendingOutgoingMediaMessagesByConversation.removeValue(forKey: oldKey) {
            pendingOutgoingMediaMessagesByConversation[newKey, default: []].append(contentsOf: pendingMedia)
        }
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

    func baseChatItem(from row: ChatListRowFfi, account: AccountItem) -> ChatItem {
        ChatItem(
            row: row,
            activeAccountIdHex: account.accountIdHex,
            groupAvatarURL: firstNonBlank([row.avatarUrl]),
            // The no-enrich fast path (e.g. a live `newLastMessage`) can't fetch the roster, but a
            // recently viewed group usually has it cached — resolve preview mentions when so, which
            // covers the just-sent-message case; otherwise the reference keeps its bech32 form.
            mentionNames: cachedMentionNames(groupIdHex: row.groupIdHex),
            // Scoped to the row's own account, not the active one: a delta can still land for a
            // background account, and private labels are per-account. It is a memo stamped with
            // the nickname revision, so this is one read per row.
            nicknames: contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        )
    }

    func startChatListEnrichment(
        rows: [ChatListRowFfi],
        account: AccountItem,
        replacingCurrent: Bool = true
    ) {
        guard !rows.isEmpty, client != nil else { return }

        if replacingCurrent {
            // Full-snapshot enrichment (bootstrap / reload): a fresh pass re-enriches every
            // row, so it supersedes any in-flight incremental per-row work.
            chatListEnrichmentTask?.cancel()
            chatListRowEnrichment.cancelAll()

            chatListEnrichmentTask = Task { [weak self] in
                guard let self else { return }
                await self.enrichChatRows(rows, account: account)
            }
            return
        }

        // Incremental, per-row path (chat-list subscription deltas). Track every spawned task
        // and coalesce per group so only one enrichment runs per group at a time, and so they
        // can be cancelled on listener teardown / account switch (issue #40).
        for row in rows {
            let groupId = row.groupIdHex
            // Allocate a globally unique ownership token and cancel any prior task for this
            // group. The token is never reused (even across `cancelAll()` on reload / account
            // switch), so a stale canceled task can never match a future task's token and drop
            // its tracking slot.
            let token = chatListRowEnrichment.beginTask(forGroup: groupId)

            let task = Task { [weak self] in
                guard let self else { return }
                await self.enrichChatRows([row], account: account)
                // Release this group's slot only if a newer update hasn't superseded us;
                // otherwise the newer task owns the slot and must not be dropped.
                self.chatListRowEnrichment.finishTask(forGroup: groupId, token: token)
            }
            chatListRowEnrichment.register(task: task, forGroup: groupId, token: token)
        }
    }

    func enrichChatRows(_ rows: [ChatListRowFfi], account: AccountItem) async {
        guard let client else { return }

        var enrichedItems: [ChatItem] = []
        for row in rows {
            guard !Task.isCancelled else { return }
            enrichedItems.append(await enrichedChatItem(from: row, account: account, client: client))
        }

        guard !Task.isCancelled, activeAccountId == account.id else { return }
        applyChatMetadataEnrichment(enrichedItems, account: account)
    }

    func applyChatMetadataEnrichment(_ enrichedItems: [ChatItem], account: AccountItem) {
        guard activeAccountId == account.id, !enrichedItems.isEmpty else { return }

        let incremental = enrichedItems.count == 1
        let nicknames = contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        var activeChats = chatsByAccount[account.id] ?? []
        var archivedChats = archivedChatsByAccount[account.id] ?? []
        var didUpdateActive = false
        var didUpdateArchived = false

        for enrichedItem in enrichedItems {
            if let index = chatIndex(accountId: account.id, chatId: enrichedItem.id) {
                let current = activeChats[index]
                let next = enrichedChatItemPreservingCurrentRowState(
                    enrichedItem, current: current, nicknames: nicknames)
                guard next != current else { continue }
                if incremental {
                    upsertChat(next, forAccountId: account.id)
                } else {
                    activeChats[index] = next
                }
                didUpdateActive = true
                continue
            }

            guard let index = archivedChatIndex(accountId: account.id, chatId: enrichedItem.id) else { continue }
            let current = archivedChats[index]
            let next = enrichedChatItemPreservingCurrentRowState(
                enrichedItem, current: current, nicknames: nicknames)
            guard next != current else { continue }
            if incremental {
                upsertArchivedChat(next, forAccountId: account.id)
            } else {
                archivedChats[index] = next
            }
            didUpdateArchived = true
        }

        if didUpdateActive, !incremental {
            setChats(sortedActiveChatItems(activeChats, forAccountId: account.id), forAccountId: account.id)
        }
        if didUpdateArchived, !incremental {
            setArchivedChats(sortedChatItems(archivedChats), forAccountId: account.id)
        }
    }

    private func enrichedChatItemPreservingCurrentRowState(
        _ enrichedItem: ChatItem,
        current: ChatItem,
        nicknames: ContactNicknames
    ) -> ChatItem {
        // A pass that found no published name has only a shortened id to offer, which is no better
        // than the placeholder the chat already has.
        let titled = enrichedItem.hasPlaceholderTitle && current.hasPlaceholderTitle ? current : enrichedItem
        let merged = ChatItem(
            id: current.id,
            title: titled.publishedTitle ?? titled.title,
            hasPlaceholderTitle: enrichedItem.hasPlaceholderTitle,
            subtitle: enrichedItem.subtitle,
            preview: current.preview,
            previewAttachmentKind: current.previewAttachmentKind,
            previewAttribution: current.previewAttribution,
            previewSystemEvent: current.previewSystemEvent,
            updatedAt: current.updatedAt,
            lastMessageAt: current.lastMessageAt,
            avatarSeed: enrichedItem.avatarSeed,
            directPeerAccountIdHex: enrichedItem.directPeerAccountIdHex,
            pictureURL: enrichedItem.pictureURL ?? current.pictureURL,
            groupImagePayload:
                enrichedItem.groupImagePayload
                ?? (enrichedItem.groupImageHashHex == current.groupImageHashHex ? current.groupImagePayload : nil),
            groupImageHashHex: enrichedItem.groupImageHashHex,
            unreadCount: current.unreadCount,
            hasUnread: current.hasUnread,
            manuallyMarkedUnread: current.manuallyMarkedUnread,
            unreadMentionCount: current.unreadMentionCount,
            // MDK's kind is authoritative, except that it calls a direct chat the other person
            // left `.group` (one member, no name). Enrichment only finds a peer for an unnamed
            // conversation with nobody else left in it, so a peer it found keeps the chat direct.
            isDirect:
                current.hasAuthoritativeConversationKind
                ? current.isDirect || enrichedItem.directPeerAccountIdHex != nil
                : enrichedItem.isDirect,
            hasAuthoritativeConversationKind: current.hasAuthoritativeConversationKind,
            isAuthoritativeGroup: current.isAuthoritativeGroup,
            muted: current.muted,
            mutedUntilMs: current.mutedUntilMs,
            leaveRequestPending: current.leaveRequestPending,
            leaveBlocked: current.leaveBlocked,
            latestMessageDelivery: current.latestMessageDelivery,
            pendingConfirmation: current.pendingConfirmation,
            selfMembership: current.selfMembership,
            lifecycle: current.lifecycle
        )
        // The nickname of this moment: it may have been set or taken away since the pass began.
        return merged.applyingNickname(
            merged.directPeerAccountIdHex.flatMap { nicknames.nickname(forContactAccountIdHex: $0) }
        )
    }

    func enrichedChatItem(
        from row: ChatListRowFfi,
        account: AccountItem,
        client: any MarmotRuntime
    ) async -> ChatItem {
        var directPeer: ChatPeerProfile?
        var mentionNames: MarkdownMentionNames = [:]
        let groupAvatarURL = firstNonBlank([row.avatarUrl])
        if let members = await cachedGroupMembers(
            groupIdHex: row.groupIdHex,
            account: account,
            client: client
        ) {
            // Bail before the second FFI hop (userProfile lookup) if this enrichment has been
            // cancelled — e.g. the listener was torn down or a newer row update for this group
            // superseded us. Avoids running the rest of the wasted FFI work to completion (#40).
            guard !Task.isCancelled else {
                return ChatItem(row: row, activeAccountIdHex: account.accountIdHex)
            }
            // The roster is already in hand here, so resolving the preview's "@npub…" mentions to
            // names costs only a dictionary build — no extra FFI on the chat-list path. Resolved
            // against the enriching account's own nicknames, not the active one's: enrichment can
            // still be in flight across a switch, and private labels are per-account.
            mentionNames = Self.mentionNames(
                from: members,
                nicknames: contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
            )
            // A named conversation is a group however few members it has, so it takes no peer
            // projection — `ChatItem.init(row:)` drops one anyway. Skipping the resolve here also
            // saves the profile FFI hop and keeps `directPeerProfile` from recording a remembered
            // peer for a named group, which a later rename to a blank name could resurface as the
            // title.
            let isNamedConversation = PeerDisplayText.sanitize(row.groupName) != nil
            if isNamedConversation {
                // Naming the conversation is what makes it a group, so a peer remembered from when
                // it held two people no longer describes it. Dropped here for the same reason
                // `directPeerProfile` drops one when the roster grows: clearing the name later must
                // not resurface that peer as the title. A no-op when nothing was recorded.
                forgetDirectPeer(groupIdHex: row.groupIdHex, accountId: account.id)
            } else {
                directPeer = await directPeerProfile(
                    from: members,
                    groupIdHex: row.groupIdHex,
                    activeAccount: account,
                    client: client
                )
            }
            if directPeer == nil,
                !isNamedConversation,
                Self.otherMembers(in: members, activeAccount: account).isEmpty
            {
                // Nobody is left to name this conversation and it never had a group name, so MDK
                // projects the shortened group id as its title. Fall back to whoever this chat was
                // last a one-to-one with, which is what the user recognises it by.
                directPeer = await rememberedDirectPeerProfile(
                    groupIdHex: row.groupIdHex,
                    activeAccount: account,
                    client: client
                )
                if directPeer == nil {
                    // Nothing was recorded — the peer left before this device ever enriched the
                    // chat (including every such conversation that predates this feature). Their
                    // messages outlive their membership, so recover the identity from the
                    // transcript and record it so this costs one lookup, not one per enrichment.
                    directPeer = await recoveredDirectPeerProfile(
                        from: row,
                        activeAccount: account,
                        client: client
                    )
                }
            }
        }
        // A group row's preview is prefixed with the last sender's name, which MDK resolves
        // from the directory on every row read — so fetching that sender's kind:0 now makes
        // the prefix correct on the next delta without any further client work.
        if let sender = row.lastMessage?.sender {
            // TODO(marmotkit-next-rc): Switch to MDK's batched profile refresh API (#4231) once it
            // lands in the next MarmotKit RC.
            requestPeerProfileRefresh(sender)
        }
        let groupImagePayload =
            row.conversationKind != .direct && directPeer == nil && groupAvatarURL == nil
            ? await decryptedGroupImagePayload(from: row, account: account, client: client)
            : nil

        return ChatItem(
            row: row,
            activeAccountIdHex: account.accountIdHex,
            directPeer: directPeer,
            groupAvatarURL: groupAvatarURL,
            groupImagePayload: groupImagePayload,
            mentionNames: mentionNames,
            // The row's own account's nicknames, for the reason given in `baseChatItem(from:account:)`.
            nicknames: contactNicknames(forOwnerAccountIdHex: account.accountIdHex)
        )
    }

    func decryptedGroupImagePayload(
        from row: ChatListRowFfi,
        account: AccountItem,
        client: any MarmotRuntime
    ) async -> DownloadedMediaPayload? {
        guard let imageHashHex = row.avatar?.imageHashHex.nilIfBlank else { return nil }
        let cacheKey = "\(account.id)|\(row.groupIdHex)|\(imageHashHex)"
        if let cached = groupImagePayloadCache[cacheKey] {
            return cached
        }

        guard
            let data = try? await client.downloadGroupBlossomImage(
                accountRef: account.accountRef,
                groupIdHex: row.groupIdHex
            ),
            !data.isEmpty,
            !Task.isCancelled,
            activeAccountId == account.id
        else { return nil }

        let payload = DownloadedMediaPayload(id: imageHashHex, data: data)
        groupImagePayloadCache = groupImagePayloadCache.filter {
            !$0.key.hasPrefix("\(account.id)|\(row.groupIdHex)|")
        }
        groupImagePayloadCache[cacheKey] = payload
        return payload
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

    static func otherMembers(
        in members: [GroupMemberDetailsFfi],
        activeAccount: AccountItem
    ) -> [GroupMemberDetailsFfi] {
        members.filter { member in
            !member.isSelf && member.memberIdHex != activeAccount.accountIdHex
        }
    }

    func directPeerProfile(
        from members: [GroupMemberDetailsFfi],
        groupIdHex: String,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ChatPeerProfile? {
        let otherMembers = Self.otherMembers(in: members, activeAccount: activeAccount)
        guard otherMembers.count == 1,
            let otherMember = otherMembers.first
        else {
            // Several other members means this is a real group, which no single peer describes.
            // Drop any peer remembered from when it was a two-person chat so it cannot resurface
            // as the title once the group empties out.
            if otherMembers.count > 1 {
                forgetDirectPeer(groupIdHex: groupIdHex, accountId: activeAccount.id)
            }
            return nil
        }

        return await directPeerProfile(
            forMemberId: otherMember.memberIdHex,
            fallbackDisplayName: otherMember.displayName,
            groupIdHex: groupIdHex,
            activeAccount: activeAccount,
            client: client
        )
    }

    func directPeerProfile(
        forMemberId memberId: String,
        fallbackDisplayName: String?,
        groupIdHex: String,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ChatPeerProfile {
        let resolved = await resolvedPeerFFI(
            accountIdHex: memberId,
            activeAccount: activeAccount,
            client: client
        )
        // A direct chat's whole title is this one peer. When an invite arrives before the
        // inviter's kind:0 has propagated locally, this is the request that fetches it.
        requestPeerProfileRefresh(memberId)
        let published = PublishedName.resolve(resolved, rosterName: fallbackDisplayName)
        // A private nickname outranks every published source. Folding it in here is what makes
        // the override reach the DM's chat-row title, and through that the forward picker,
        // compose contacts, and the sidebar filter.
        let nickname = activeContactNicknames.nickname(forContactAccountIdHex: memberId)
        let pictureURL = resolved?.profilePicture?.nilIfBlank

        // The roster is the only place this identity is available; once the peer leaves, MDK stops
        // reporting them. Capture it while it is in hand so the chat can still name them later.
        if activeAccountId == activeAccount.id {
            // A profile that did not resolve (`userProfile` failed, or nothing is cached yet) says
            // nothing new about the peer, so it must not replace what the chat-list snapshot
            // recorded from their profile with a roster-only name and no picture — the two
            // writers would otherwise flap on every pass.
            let profileResolved =
                firstNonBlank([resolved?.profileDisplayName, resolved?.profileName, resolved?.profilePicture]) != nil
            let recorded = rememberedDirectPeer(groupIdHex: groupIdHex, accountId: activeAccount.id)
                .flatMap { !profileResolved && $0.accountIdHex == memberId ? $0 : nil }
            rememberDirectPeer(
                RememberedDirectPeer(
                    accountIdHex: memberId,
                    displayName: recorded?.displayName ?? published,
                    pictureURL: recorded?.pictureURL ?? pictureURL
                ),
                groupIdHex: groupIdHex,
                accountId: activeAccount.id
            )
        }

        return ChatPeerProfile(
            accountIdHex: memberId,
            publishedName: published,
            nickname: nickname,
            pictureURL: pictureURL
        )
    }

    /// The departed other party of a conversation that no longer has one.
    ///
    /// Their profile outlives their membership, so prefer a fresh lookup and treat the recorded
    /// name and picture as the offline fallback.
    func rememberedDirectPeerProfile(
        groupIdHex: String,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ChatPeerProfile? {
        guard
            let remembered = rememberedDirectPeer(
                groupIdHex: groupIdHex,
                accountId: activeAccount.id
            )
        else { return nil }

        let memberId = remembered.accountIdHex
        let resolved = await resolvedPeerFFI(
            accountIdHex: memberId,
            activeAccount: activeAccount,
            client: client
        )
        let published = PublishedName.resolve(resolved) ?? PeerDisplayText.sanitize(remembered.displayName)
        let nickname = activeContactNicknames.nickname(forContactAccountIdHex: memberId)

        return ChatPeerProfile(
            accountIdHex: memberId,
            publishedName: published,
            nickname: nickname,
            pictureURL: resolved?.profilePicture?.nilIfBlank ?? remembered.pictureURL?.nilIfBlank
        )
    }

    /// Recover the other party of a conversation that has no roster peer and no recorded one, by
    /// reading the transcript: whoever else spoke here is who this chat was with.
    ///
    /// A note-to-self chat has no other sender and correctly recovers nothing. That answer is
    /// cached for the session so an empty scan is not repeated on every chat-list delta.
    func recoveredDirectPeerProfile(
        from row: ChatListRowFfi,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ChatPeerProfile? {
        let groupIdHex = row.groupIdHex
        guard !unrecoverableDirectPeerGroupIds.contains(groupIdHex) else { return nil }

        let selfIdHex = activeAccount.accountIdHex
        var memberId = row.lastMessage?.sender.nilIfBlank.flatMap { $0 == selfIdHex ? nil : $0 }
        if memberId == nil {
            // The newest message is this account's own (or there is none), so page back through
            // the transcript for the newest message that is not. A failed read says nothing about
            // who spoke here, so it must not mark the chat unrecoverable — only a scan that
            // completed and found no other sender does; a failure stays eligible for a retry.
            // `try?` would fold "the read failed" into "nobody else spoke", so keep the two apart.
            let found: String?
            do {
                found = try await newestOtherSender(
                    groupIdHex: groupIdHex,
                    selfIdHex: selfIdHex,
                    accountRef: activeAccount.accountRef,
                    client: client
                )
            } catch {
                return nil
            }
            guard activeAccountId == activeAccount.id else { return nil }
            guard let found else {
                unrecoverableDirectPeerGroupIds.insert(groupIdHex)
                return nil
            }
            memberId = found
        }

        guard activeAccountId == activeAccount.id, let memberId else { return nil }

        let resolved = await resolvedPeerFFI(
            accountIdHex: memberId,
            activeAccount: activeAccount,
            client: client
        )
        // The row's sender name belongs to its sender, so it names this peer only when the
        // newest message is theirs — not when the peer came from paging back past our own.
        let rowName = row.lastMessage?.sender == memberId ? row.lastMessage?.senderDisplayName : nil
        let published = PublishedName.resolve(resolved) ?? PeerDisplayText.sanitize(rowName)
        let pictureURL = resolved?.profilePicture?.nilIfBlank
        let nickname = activeContactNicknames.nickname(forContactAccountIdHex: memberId)

        if activeAccountId == activeAccount.id {
            rememberDirectPeer(
                RememberedDirectPeer(
                    accountIdHex: memberId,
                    displayName: published,
                    pictureURL: pictureURL
                ),
                groupIdHex: groupIdHex,
                accountId: activeAccount.id
            )
        }

        return ChatPeerProfile(
            accountIdHex: memberId,
            publishedName: published,
            nickname: nickname,
            pictureURL: pictureURL
        )
    }

    /// The newest sender in `groupIdHex`'s transcript other than `selfIdHex`, or nil when the
    /// scanned page holds nobody else. Throws when the transcript could not be read at all.
    private func newestOtherSender(
        groupIdHex: String,
        selfIdHex: String,
        accountRef: String,
        client: any MarmotRuntime
    ) async throws -> String? {
        let limit = Self.directPeerRecoveryScanLimit
        return try await FFIExecutor.run { () -> String? in
            let page = try client.timelineMessages(
                accountRef: accountRef,
                query: TimelineMessageQueryFfi(
                    groupIdHex: groupIdHex,
                    search: nil,
                    sender: nil,
                    since: nil,
                    until: nil,
                    cursorGroupId: nil,
                    before: nil,
                    beforeMessageId: nil,
                    after: nil,
                    afterMessageId: nil,
                    limit: limit
                )
            )
            return page.messages.reversed().first { $0.sender != selfIdHex }?.sender.nilIfBlank
        }
    }

    func resolvedPeerFFI(
        accountIdHex: String,
        activeAccount: AccountItem,
        client: any MarmotRuntime
    ) async -> ResolvedPeerFFI? {
        let now = nowProvider()
        if let cached = peerProfileFFICache[accountIdHex],
            cached.isFresh(now: now, ttl: Self.peerProfileCacheTTL)
        {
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
        }
        return resolved
    }
}

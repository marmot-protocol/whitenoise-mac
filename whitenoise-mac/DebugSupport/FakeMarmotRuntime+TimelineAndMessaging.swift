// coverage:ignore-file
//
//  FakeMarmotRuntime+TimelineAndMessaging.swift
//
//  Timeline queries, conversation windows, drafts, message sends, reactions and polls on `FakeMarmotRuntime`.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension FakeMarmotRuntime {
        func clearTimelineMessageQueries() {
            timelineMessageQueries = []
        }
        func installMessages(_ messages: [AppMessageRecordFfi], groupIdHex: String) {
            messagesByGroupId[groupIdHex] = messages
            timelinePagesByGroupId[groupIdHex] = projectedTimeline(from: messages)
        }
        func installTimelinePage(_ page: TimelinePageFfi, groupIdHex: String) {
            timelinePagesByGroupId[groupIdHex] = page
        }
        func installMessageDraft(_ draft: MessageDraftFfi, accountRef: String) {
            recordedStateLock.withLock {
                storedMessageDraftsByAccountRef[accountRef, default: [:]][draft.groupIdHex] = draft
            }
            selectedDrafts[draft.groupIdHex] = nil
        }
        func storedMessageDraft(accountRef: String, groupIdHex: String) -> MessageDraftFfi? {
            recordedStateLock.withLock {
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]
            }
        }
        func discardFailedSend(accountRef: String, groupIdHex: String, messageIdHex: String) async throws
            -> DiscardFailedSendResultFfi
        {
            discardedFailedSends.append((groupIdHex, messageIdHex))
            if let discardFailedSendError { throw discardFailedSendError }
            return discardFailedSendResult
        }
        func timelineMessages(accountRef: String, query: TimelineMessageQueryFfi) throws -> TimelinePageFfi {
            recordSyncCall("timelineMessages")
            timelineMessageQueries.append(query)
            if let timelineMessagesHandler {
                return try timelineMessagesHandler(query)
            }
            if let groupIdHex = query.groupIdHex {
                return pagedTimeline(from: timelinePagesByGroupId[groupIdHex]?.messages ?? [], query: query)
            }

            let messages = timelinePagesByGroupId.values.flatMap(\.messages).sorted { lhs, rhs in
                if lhs.timelineAt != rhs.timelineAt { return lhs.timelineAt < rhs.timelineAt }
                return lhs.messageIdHex < rhs.messageIdHex
            }
            return pagedTimeline(from: messages, query: query)
        }
        func messageEditHistory(
            accountRef: String,
            groupIdHex: String,
            targetMessageIdHex: String,
            beforeEditedAt: UInt64?,
            beforeMessageIdHex: String?,
            limit: UInt32
        ) throws -> TimelineEditHistoryPageFfi {
            messageEditHistoryRequests.append(
                (
                    messageIdHex: targetMessageIdHex,
                    beforeEditedAt: beforeEditedAt,
                    beforeMessageIdHex: beforeMessageIdHex,
                    limit: limit
                )
            )
            editHistoryReadGate?.passIfArmed()
            if let editHistoryReadError { throw editHistoryReadError }
            var pages = messageEditHistoryPages[targetMessageIdHex] ?? []
            guard !pages.isEmpty else {
                return TimelineEditHistoryPageFfi(versions: [], hasMoreBefore: false)
            }
            let page = pages.removeFirst()
            messageEditHistoryPages[targetMessageIdHex] = pages
            return page
        }
        func openConversationWindow(
            accountRef: String,
            groupIdHex: String,
            mode: ConversationOpenModeFfi,
            messageIdHex: String?,
            initialRows: UInt32?,
            timeoutMs: UInt32
        ) async throws -> ConversationWindowSubscription {
            let callIndex = recordedStateLock.withLock {
                _openConversationWindowCallCount += 1
                _openedConversationWindowRows.append(initialRows)
                return _openConversationWindowCallCount
            }
            openedConversationWindowModes[groupIdHex, default: []].append(mode)
            if let handler = openConversationWindowHandler {
                return try await handler(callIndex, groupIdHex, mode, messageIdHex)
            }
            guard
                let initial =
                    conversationWindowInitialSnapshotsByAccountRef[accountRef]?[groupIdHex]
                    ?? conversationWindowInitialSnapshots[groupIdHex]
            else {
                throw FakeMarmotRuntimeError.unused
            }
            let subscription = FakeConversationWindowSubscription(
                initial: initial,
                updates: conversationWindowUpdates[groupIdHex] ?? [],
                updateDelayNanoseconds: conversationWindowUpdateDelayNanoseconds
            )
            openedConversationWindows[groupIdHex] = subscription
            return subscription
        }
        func conversationWindowSnapshot(subscription: ConversationWindowSubscription) -> ConversationWindowSnapshotFfi?
        {
            subscription.snapshot()
        }
        func nextConversationWindowSnapshot(subscription: ConversationWindowSubscription) async throws
            -> ConversationWindowSnapshotFfi?
        {
            try await subscription.next()
        }
        func cancelConversationWindow(subscription: ConversationWindowSubscription) async {
            await subscription.cancel()
        }
        func markTimelineMessageRead(accountRef: String, groupIdHex: String, messageIdHex: String) throws
            -> ChatListRowFfi?
        {
            recordSyncCall("markTimelineMessageRead")
            markedReadMessageIds.append(messageIdHex)
            recordedStateLock.withLock {
                _recordedMarkReadCalls.append(
                    RecordedMarkReadCall(accountRef: accountRef, groupIdHex: groupIdHex, messageIdHex: messageIdHex)
                )
            }
            markTimelineMessageReadGate.passIfArmed()
            if let markTimelineMessageReadError {
                throw markTimelineMessageReadError
            }
            // MDK reads the chat that has replaced this one, and answers with its row.
            let currentId = reinitSuccessorIds[groupIdHex] ?? groupIdHex
            return groups.first(where: { $0.groupIdHex == currentId }).map(chatListRow(for:))
        }
        func releaseMarkTimelineMessageReadGate() {
            markTimelineMessageReadGate.release()
        }
        func messageDrafts(accountRef: String) throws -> [MessageDraftSummaryFfi] {
            recordSyncCall("messageDrafts")
            return recordedStateLock.withLock {
                (storedMessageDraftsByAccountRef[accountRef] ?? [:]).values
                    .sorted {
                        if $0.updatedAtMs != $1.updatedAtMs { return $0.updatedAtMs > $1.updatedAtMs }
                        return $0.groupIdHex < $1.groupIdHex
                    }
                    .map { draft in
                        MessageDraftSummaryFfi(
                            groupIdHex: draft.groupIdHex,
                            content: draft.content,
                            replyToMessageIdHex: draft.replyToMessageIdHex,
                            mediaAttachments: draft.mediaAttachments.map { attachment in
                                MessageDraftAttachmentSummaryFfi(
                                    id: attachment.id,
                                    fileName: attachment.fileName,
                                    mediaType: attachment.mediaType,
                                    plaintextSize: UInt64(attachment.plaintext.count)
                                )
                            },
                            createdAtMs: draft.createdAtMs,
                            updatedAtMs: draft.updatedAtMs
                        )
                    }
            }
        }
        func messageDraft(accountRef: String, groupIdHex: String) throws -> MessageDraftFfi? {
            recordSyncCall("messageDraft")
            let draft = recordedStateLock.withLock {
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]
            }
            messageDraftReadGate.passIfArmed()
            return draft
        }
        func selectedMessageDraft(accountRef: String, groupIdHex: String) throws -> SelectedMessageDraftFfi {
            recordSyncCall("selectedMessageDraft")
            if let error = selectedMessageDraftError { throw error }
            let groupIdHex = reinitSuccessorIds[groupIdHex] ?? groupIdHex
            let selected = recordedStateLock.withLock { () -> SelectedMessageDraftFfi in
                if let selected = _selectedDrafts[groupIdHex] { return selected }
                let selected = SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: storedMessageDraftsByAccountRef[accountRef]?[groupIdHex].map {
                        selectedDraftContentLocked(from: $0, accountRef: accountRef)
                    }
                )
                _selectedDrafts[groupIdHex] = selected
                return selected
            }
            messageDraftReadGate.passIfArmed()
            return selected
        }
        func messageDraftAttachmentIfRevision(
            accountRef: String,
            revision: MessageDraftRevisionFfi,
            attachmentId: String
        ) throws -> Data? {
            recordSyncCall("messageDraftAttachmentIfRevision")
            guard
                let groupIdHex = selectedDrafts.first(where: { $0.value.revision === revision })?.key
            else { throw FakeMarmotRuntimeError.unused }
            return recordedStateLock.withLock {
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]?.mediaAttachments
                    .first(where: { $0.id == attachmentId })?.plaintext
            }
        }
        func saveMessageDraftInputsIfRevision(
            accountRef: String,
            revision: MessageDraftRevisionFfi,
            content: String,
            replyToMessageIdHex: String?,
            mediaAttachments: [MessageDraftAttachmentInputFfi]
        ) throws -> SelectedMessageDraftFfi {
            recordSyncCall("saveMessageDraftInputsIfRevision")
            if let saveMessageDraftError { throw saveMessageDraftError }
            return try recordedStateLock.withLock { () throws -> SelectedMessageDraftFfi in
                let groupIdHex = try currentDraftGroupLocked(for: revision)
                _savedDraftAttachmentInputs.append(mediaAttachments)
                let stored = storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]
                let held = stored?.mediaAttachments ?? []
                var fileIds = fileBackedDraftAttachmentIds[accountRef]?[groupIdHex] ?? []
                var named = Set<String>()
                var kept: [MessageDraftAttachmentFfi] = []
                for input in mediaAttachments {
                    switch input {
                    case .inline(let attachment):
                        named.insert(attachment.id)
                        fileIds.remove(attachment.id)
                        kept.append(attachment)
                    case .retained(let id):
                        named.insert(id)
                        guard let attachment = held.first(where: { $0.id == id }) else {
                            throw MarmotKitError.InvalidMessageDraft(
                                details: "a retained attachment is not in the draft")
                        }
                        kept.append(attachment)
                    case .removed(let id):
                        named.insert(id)
                        fileIds.remove(id)
                    }
                }
                // MDK keeps every held attachment the save does not name, after the named ones.
                kept += held.filter { !named.contains($0.id) }
                messageDraftTimestamp += 1
                let draft = MessageDraftFfi(
                    groupIdHex: groupIdHex,
                    content: content,
                    replyToMessageIdHex: replyToMessageIdHex,
                    mediaAttachments: kept,
                    createdAtMs: stored?.createdAtMs ?? messageDraftTimestamp,
                    updatedAtMs: messageDraftTimestamp
                )
                storedMessageDraftsByAccountRef[accountRef, default: [:]][groupIdHex] = draft
                fileBackedDraftAttachmentIds[accountRef, default: [:]][groupIdHex] = fileIds
                return replaceSelectedDraftLocked(draft, accountRef: accountRef, groupIdHex: groupIdHex)
            }
        }
        func stageMessageDraftAttachmentFile(
            accountRef: String,
            revision: MessageDraftRevisionFfi,
            request: MessageDraftAttachmentFileRequestFfi,
            control: MediaFileTransferControlFfi
        ) async throws -> SelectedMessageDraftFfi {
            let (groupIdHex, composition) = try recordedStateLock.withLock { () throws -> (String, Int) in
                _stageDraftAttachmentFileCallCount += 1
                if _stageDraftAttachmentFileConflicts > 0 {
                    _stageDraftAttachmentFileConflicts -= 1
                    throw MarmotKitError.MessageDraftRevisionConflict
                }
                let groupIdHex = try currentDraftGroupLocked(for: revision)
                let held = storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]?.mediaAttachments ?? []
                let heldBytes = held.reduce(0) { $0 + $1.plaintext.count }
                if let limit = _draftAttachmentBytesLimit, heldBytes + Int(request.expectedSize ?? 0) > limit {
                    throw MarmotKitError.InvalidMessageDraft(
                        details: "the draft cannot hold this attachment within the upload bounds")
                }
                return (groupIdHex, draftCompositions[accountRef]?[groupIdHex] ?? 0)
            }
            let plaintext = try Data(contentsOf: URL(fileURLWithPath: request.sourcePath))
            recordedStateLock.withLock {
                _stagedDraftAttachmentFiles.append(
                    StagedDraftAttachmentFile(groupIdHex: groupIdHex, request: request, plaintext: plaintext))
            }
            await stageDraftAttachmentFileGate.passIfArmed()
            if control.isCancelled() { throw CancellationError() }
            return try recordedStateLock.withLock { () throws -> SelectedMessageDraftFfi in
                let stored = storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]
                // A draft cleared (or sent) while the file copied discards the copy.
                if draftCompositions[accountRef]?[groupIdHex] ?? 0 != composition {
                    throw MarmotKitError.MessageDraftRevisionConflict
                }
                messageDraftTimestamp += 1
                let attachment = MessageDraftAttachmentFfi(
                    id: request.id,
                    fileName: request.fileName,
                    mediaType: request.mediaType,
                    plaintext: plaintext,
                    dim: request.dim,
                    thumbhash: request.thumbhash,
                    durationSeconds: request.durationSeconds,
                    waveformSamples: request.waveformSamples
                )
                let draft = MessageDraftFfi(
                    groupIdHex: groupIdHex,
                    content: stored?.content ?? "",
                    replyToMessageIdHex: stored?.replyToMessageIdHex,
                    mediaAttachments: (stored?.mediaAttachments ?? []) + [attachment],
                    createdAtMs: stored?.createdAtMs ?? messageDraftTimestamp,
                    updatedAtMs: messageDraftTimestamp
                )
                storedMessageDraftsByAccountRef[accountRef, default: [:]][groupIdHex] = draft
                fileBackedDraftAttachmentIds[accountRef, default: [:]][groupIdHex, default: []].insert(request.id)
                return replaceSelectedDraftLocked(draft, accountRef: accountRef, groupIdHex: groupIdHex)
            }
        }
        func openMessageDraftAttachmentHandoff(
            accountRef: String,
            revision: MessageDraftRevisionFfi,
            attachmentId: String,
            control: MediaFileTransferControlFfi
        ) async throws -> AttachmentHandoffFfi? {
            let attachment = try recordedStateLock.withLock { () throws -> MessageDraftAttachmentFfi? in
                if _openMessageDraftAttachmentHandoffConflicts > 0 {
                    _openMessageDraftAttachmentHandoffConflicts -= 1
                    throw MarmotKitError.MessageDraftRevisionConflict
                }
                let groupIdHex = try currentDraftGroupLocked(for: revision)
                return storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]?.mediaAttachments
                    .first(where: { $0.id == attachmentId })
            }
            guard let attachment else { return nil }
            let directory = URL(fileURLWithPath: storageRootPath, isDirectory: true)
                .appendingPathComponent("handoff", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let lease = UUID().uuidString
            let url = directory.appendingPathComponent(lease, isDirectory: false)
            try attachment.plaintext.write(to: url)
            return AttachmentHandoffFfi(
                lease: lease,
                path: url.path,
                byteCount: UInt64(attachment.plaintext.count),
                mediaType: attachment.mediaType,
                fileName: attachment.fileName,
                verification: AttachmentVerificationFfi.fixtureDefault(
                    mediaType: attachment.mediaType,
                    fileName: attachment.fileName
                )
            )
        }
        /// The group a current revision selects. A revision a later write replaced is stale, as in
        /// MDK, so the caller has to reload. Call under `recordedStateLock`.
        private func currentDraftGroupLocked(for revision: MessageDraftRevisionFfi) throws -> String {
            if let groupIdHex = _selectedDrafts.first(where: { $0.value.revision === revision })?.key,
                reinitSuccessorIds[groupIdHex] == nil
            {
                return groupIdHex
            }
            throw MarmotKitError.MessageDraftRevisionConflict
        }
        /// Call under `recordedStateLock`.
        private func replaceSelectedDraftLocked(
            _ draft: MessageDraftFfi, accountRef: String, groupIdHex: String
        ) -> SelectedMessageDraftFfi {
            let replacement = SelectedMessageDraftFfi(
                revision: MessageDraftRevisionFfi(noPointer: .init()),
                draft: selectedDraftContentLocked(from: draft, accountRef: accountRef)
            )
            _selectedDrafts[groupIdHex] = replacement
            return replacement
        }
        func clearMessageDraftIfRevision(accountRef: String, revision: MessageDraftRevisionFfi) throws
            -> SelectedMessageDraftFfi
        {
            recordSyncCall("clearMessageDraftIfRevision")
            return try recordedStateLock.withLock { () throws -> SelectedMessageDraftFfi in
                let groupIdHex = try currentDraftGroupLocked(for: revision)
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex] = nil
                fileBackedDraftAttachmentIds[accountRef]?[groupIdHex] = nil
                draftCompositions[accountRef, default: [:]][groupIdHex, default: 0] += 1
                let replacement = SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: nil
                )
                _selectedDrafts[groupIdHex] = replacement
                return replacement
            }
        }
        /// Call under `recordedStateLock`.
        private func selectedDraftContentLocked(from draft: MessageDraftFfi, accountRef: String)
            -> SelectedMessageDraftContentFfi
        {
            let fileIds = fileBackedDraftAttachmentIds[accountRef]?[draft.groupIdHex] ?? []
            return SelectedMessageDraftContentFfi(
                groupIdHex: draft.groupIdHex,
                content: draft.content,
                replyToMessageIdHex: draft.replyToMessageIdHex,
                mediaAttachments: draft.mediaAttachments.map { attachment in
                    SelectedMessageDraftAttachmentFfi(
                        id: attachment.id,
                        fileName: attachment.fileName,
                        mediaType: attachment.mediaType,
                        plaintextSize: UInt64(attachment.plaintext.count),
                        dim: attachment.dim,
                        thumbhash: attachment.thumbhash,
                        durationSeconds: attachment.durationSeconds,
                        waveformSamples: attachment.waveformSamples,
                        fileBacked: fileIds.contains(attachment.id)
                    )
                },
                createdAtMs: draft.createdAtMs,
                updatedAtMs: draft.updatedAtMs
            )
        }
        func releaseMessageDraftReadGate() {
            messageDraftReadGate.release()
        }
        func sendTextWithClientToken(accountRef: String, groupIdHex: String, text: String, clientToken: String)
            async throws
            -> LocalSendAcceptanceFfi
        {
            sendTextCallCount += 1
            sentTextClientTokens.append(clientToken)
            sentText = SentText(groupIdHex: groupIdHex, text: text)
            await messageActionGate.passIfArmed()
            publishedTexts.append(SentText(groupIdHex: groupIdHex, text: text))
            if let sendTextError {
                throw sendTextError
            }
            return localSendAcceptance ?? LocalSendAcceptanceFfi(clientToken: clientToken, messageIdHex: "text")
        }
        func replyToMessageWithClientToken(
            accountRef: String,
            groupIdHex: String,
            targetMessageId: String,
            text: String,
            clientToken: String
        ) async throws -> LocalSendAcceptanceFfi {
            replyToMessageCallCount += 1
            repliedMessage = SentReply(groupIdHex: groupIdHex, targetMessageId: targetMessageId, text: text)
            recordedStateLock.withLock {
                _recordedReplySubmissions.append(
                    RecordedReplySubmission(
                        accountRef: accountRef,
                        groupIdHex: groupIdHex,
                        targetMessageId: targetMessageId,
                        text: text,
                        clientToken: clientToken
                    )
                )
            }
            await messageActionGate.passIfArmed()
            if let replyToMessageError {
                throw replyToMessageError
            }
            return localSendAcceptance ?? LocalSendAcceptanceFfi(clientToken: clientToken, messageIdHex: "reply")
        }
        nonisolated struct SentCustomEvent: Equatable {
            let groupIdHex: String
            let kind: UInt64
            let tags: [[String]]
            let content: String
            let clientToken: String
            let allowedMembers: [String]?

            init(
                groupIdHex: String,
                kind: UInt64,
                tags: [[String]],
                content: String,
                clientToken: String,
                allowedMembers: [String]? = nil
            ) {
                self.groupIdHex = groupIdHex
                self.kind = kind
                self.tags = tags
                self.content = content
                self.clientToken = clientToken
                self.allowedMembers = allowedMembers
            }
        }
        func waitUntilCustomEventReached() async { await customEventGate.waitUntilReached() }
        func releaseCustomEventGate() { customEventGate.release() }
        func sendCustomEventWithClientToken(
            accountRef: String,
            groupIdHex: String,
            kind: UInt64,
            tags: [[String]],
            content: String,
            clientToken: String
        ) async throws -> LocalSendAcceptanceFfi {
            try await recordCustomEventSend(
                groupIdHex: groupIdHex,
                kind: kind,
                tags: tags,
                content: content,
                allowedMembers: nil,
                clientToken: clientToken
            )
        }
        func sendCustomEventToMembersWithClientToken(
            accountRef: String,
            groupIdHex: String,
            kind: UInt64,
            tags: [[String]],
            content: String,
            members: [String],
            clientToken: String
        ) async throws -> LocalSendAcceptanceFfi {
            guard !members.isEmpty else {
                throw MarmotKitError.InvalidHex(details: "empty members")
            }
            return try await recordCustomEventSend(
                groupIdHex: groupIdHex,
                kind: kind,
                tags: tags,
                content: content,
                allowedMembers: members,
                clientToken: clientToken
            )
        }
        private func recordCustomEventSend(
            groupIdHex: String,
            kind: UInt64,
            tags: [[String]],
            content: String,
            allowedMembers: [String]?,
            clientToken: String
        ) async throws -> LocalSendAcceptanceFfi {
            await customEventGate.passIfArmed()
            if let sendCustomEventError {
                throw sendCustomEventError
            }
            let messageIdHex = recordedStateLock.withLock { () -> String in
                let event = SentCustomEvent(
                    groupIdHex: groupIdHex,
                    kind: kind,
                    tags: tags,
                    content: content,
                    clientToken: clientToken,
                    allowedMembers: allowedMembers
                )
                _sentCustomEvents.append(event)
                switch _localSendStatuses[clientToken] {
                case .queued(let existingId), .engineOwned(let existingId):
                    return existingId
                case .completed(let summary):
                    return summary.messageIds.first ?? "custom-\(_sentCustomEvents.count)"
                case .rejected, .refusedNewMembers, nil:
                    return "custom-\(_sentCustomEvents.count)"
                }
            }
            return LocalSendAcceptanceFfi(clientToken: clientToken, messageIdHex: messageIdHex)
        }
        func sendMessageDraftWithClientToken(
            accountRef: String,
            revision: MessageDraftRevisionFfi,
            attachments: [MediaAttachmentReferenceFfi],
            clientToken: String
        ) async throws -> LocalSendAcceptanceFfi {
            guard let groupIdHex = selectedDrafts.first(where: { $0.value.revision === revision })?.key else {
                throw FakeMarmotRuntimeError.unused
            }
            let draft = recordedStateLock.withLock {
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex]
            }
            recordedStateLock.withLock {
                _sendMediaAttachmentsCallCount += 1
                _sentMediaAttachments.append(
                    SentMediaAttachments(
                        groupIdHex: groupIdHex,
                        attachments: attachments,
                        caption: draft?.content.isEmpty == false ? draft?.content : nil
                    )
                )
            }
            await messageActionGate.passIfArmed()
            if let sendMediaAttachmentsError {
                throw sendMediaAttachmentsError
            }
            let acceptance =
                localSendAcceptance
                ?? LocalSendAcceptanceFfi(
                    clientToken: clientToken,
                    messageIdHex: "draft"
                )
            let projected = timelineMessage(
                id: acceptance.messageIdHex,
                clientToken: acceptance.clientToken,
                direction: "outbound",
                groupIdHex: groupIdHex,
                sender: createdAccount?.accountIdHex ?? desktopAccount().accountIdHex,
                plaintext: draft?.content ?? "",
                recordedAt: UInt64(max(0, messageDraftTimestamp)),
                media: attachments
            )
            recordedStateLock.withLock {
                var page =
                    timelinePagesByGroupId[groupIdHex]
                    ?? TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
                page.messages.removeAll { $0.clientToken == acceptance.clientToken }
                page.messages.append(projected)
                timelinePagesByGroupId[groupIdHex] = page
                storedMessageDraftsByAccountRef[accountRef]?[groupIdHex] = nil
            }
            selectedDrafts[groupIdHex] = SelectedMessageDraftFfi(
                revision: MessageDraftRevisionFfi(noPointer: .init()),
                draft: nil
            )
            return acceptance
        }
        func localSendStatus(accountRef: String, groupIdHex: String, clientToken: String) throws -> LocalSendStatusFfi?
        {
            recordSyncCall("localSendStatus")
            if let localSendStatusError { throw localSendStatusError }
            return localSendStatuses[clientToken] ?? localSendStatusFallback
        }
        func reactToMessage(accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String) async throws
            -> SendSummaryFfi
        {
            reactToMessageCallCount += 1
            reactedMessage = SentReaction(groupIdHex: groupIdHex, targetMessageId: targetMessageId, emoji: emoji)
            await messageActionGate.passIfArmed()
            if let messageActionError { throw messageActionError }
            return SendSummaryFfi(published: 1, messageIds: ["reaction"])
        }
        func unreactFromMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws
            -> SendSummaryFfi
        {
            unreactFromMessageCallCount += 1
            unreactedMessage = UnreactedMessage(groupIdHex: groupIdHex, targetMessageId: targetMessageId)
            await messageActionGate.passIfArmed()
            if let unreactFromMessageError { throw unreactFromMessageError }
            return SendSummaryFfi(published: 1, messageIds: ["unreact"])
        }
        func createTaggedPoll(
            accountRef: String,
            groupIdHex: String,
            question: String,
            options: [String],
            pollType: PollTypeFfi,
            endsAt: UInt64?,
            messageTags: [[String]]
        ) async throws -> SendSummaryFfi {
            let error = recordedStateLock.withLock { () -> Error? in
                _createdPolls.append(
                    CreatedPoll(
                        groupIdHex: groupIdHex,
                        question: question,
                        options: options,
                        pollType: pollType,
                        endsAt: endsAt,
                        messageTags: messageTags
                    ))
                return _pollActionError
            }
            await pollCreationGate?.passIfArmed()
            if let error {
                throw error
            }
            return SendSummaryFfi(published: 1, messageIds: ["poll"])
        }
        func castPollVote(accountRef: String, groupIdHex: String, pollEventId: String, optionIds: [String]) async throws
            -> SendSummaryFfi
        {
            let gate = recordedStateLock.withLock { () -> AsyncFfiGate? in
                let index = _castPollVotes.count
                _castPollVotes.append(
                    CastPollVote(groupIdHex: groupIdHex, pollEventId: pollEventId, optionIds: optionIds))
                return _pollVoteGates.indices.contains(index) ? _pollVoteGates[index] : nil
            }
            await gate?.passIfArmed()
            if let error = recordedStateLock.withLock({ _pollActionError }) {
                throw error
            }
            return SendSummaryFfi(published: 1, messageIds: ["poll-vote"])
        }
        func pollVotes(
            accountRef: String,
            groupIdHex: String,
            pollEventId: String,
            afterVotedAt: UInt64?,
            afterVoterAccountIdHex: String?,
            limit: UInt32
        ) throws -> PollVotePageFfi {
            let gate = recordedStateLock.withLock { () -> BlockingFfiGate? in
                let index = _pollVotesRequests.count
                _pollVotesRequests.append(
                    PollVotesRequest(
                        groupIdHex: groupIdHex,
                        pollEventId: pollEventId,
                        afterVotedAt: afterVotedAt,
                        afterVoterAccountIdHex: afterVoterAccountIdHex,
                        limit: limit
                    ))
                return _pollVotesGates.indices.contains(index) ? _pollVotesGates[index] : nil
            }
            gate?.passIfArmed()
            return try recordedStateLock.withLock {
                if let error = _pollVotesError {
                    throw error
                }
                guard !_pollVotePages.isEmpty else { return PollVotePageFfi(votes: [], hasMoreAfter: false) }
                return _pollVotePages.removeFirst()
            }
        }
        func messageReactions(accountRef: String, groupIdHex: String, messageIdHex: String) throws
            -> [TimelineUserReactionFfi]
        {
            let gate = recordedStateLock.withLock { () -> BlockingFfiGate? in
                let index = _messageReactionsRequests.count
                _messageReactionsRequests.append(
                    MessageReactionsRequest(accountRef: accountRef, groupIdHex: groupIdHex, messageIdHex: messageIdHex))
                return _messageReactionsGates.indices.contains(index) ? _messageReactionsGates[index] : nil
            }
            gate?.passIfArmed()
            return try recordedStateLock.withLock {
                if let error = _messageReactionsError {
                    throw error
                }
                guard !_messageReactionsResults.isEmpty else { return _messageReactionsFallback }
                return _messageReactionsResults.removeFirst()
            }
        }
        func deleteMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws
            -> SendSummaryFfi
        {
            deleteMessageCallCount += 1
            deletedMessage = DeletedMessage(groupIdHex: groupIdHex, targetMessageId: targetMessageId)
            await messageActionGate.passIfArmed()
            if let messageActionError { throw messageActionError }
            return SendSummaryFfi(published: 1, messageIds: ["delete"])
        }
        func editMessage(accountRef: String, groupIdHex: String, targetMessageId: String, content: String) async throws
            -> SendSummaryFfi
        {
            editMessageCallCount += 1
            editedMessage = EditedMessage(groupIdHex: groupIdHex, targetMessageId: targetMessageId, content: content)
            await messageActionGate.passIfArmed()
            if let messageActionError { throw messageActionError }
            return SendSummaryFfi(published: 1, messageIds: ["edit"])
        }
        func releaseMessageActionGate() {
            messageActionGate.release()
        }
    }

    struct SentReply: Equatable {
        let groupIdHex: String
        let targetMessageId: String
        let text: String
    }
    nonisolated struct RecordedReplySubmission: Equatable, Sendable {
        let accountRef: String
        let groupIdHex: String
        let targetMessageId: String
        let text: String
        let clientToken: String
    }
    nonisolated struct RecordedMarkReadCall: Equatable, Sendable {
        let accountRef: String
        let groupIdHex: String
        let messageIdHex: String
    }
    struct SentText: Equatable {
        let groupIdHex: String
        let text: String
    }
    struct CreatedPoll: Equatable {
        let groupIdHex: String
        let question: String
        let options: [String]
        let pollType: PollTypeFfi
        let endsAt: UInt64?
        var messageTags: [[String]] = []
    }
    struct MessageReactionsRequest: Equatable {
        let accountRef: String
        let groupIdHex: String
        let messageIdHex: String
    }
    struct PollVotesRequest: Equatable {
        let groupIdHex: String
        let pollEventId: String
        let afterVotedAt: UInt64?
        let afterVoterAccountIdHex: String?
        let limit: UInt32
    }
    struct CastPollVote: Equatable {
        let groupIdHex: String
        let pollEventId: String
        let optionIds: [String]
    }
    struct SentReaction: Equatable {
        let groupIdHex: String
        let targetMessageId: String
        let emoji: String
    }
    struct UnreactedMessage: Equatable {
        let groupIdHex: String
        let targetMessageId: String
    }
    struct DeletedMessage: Equatable {
        let groupIdHex: String
        let targetMessageId: String
    }
    struct EditedMessage: Equatable {
        let groupIdHex: String
        let targetMessageId: String
        let content: String
    }
#endif

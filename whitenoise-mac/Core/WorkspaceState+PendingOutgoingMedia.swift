//
//  WorkspaceState+PendingOutgoingMedia.swift
//  whitenoise-mac
//
//  The half of a media send that outlives the Send press. MarmotKit owns the atomic retained-media
//  upload and durable local admission; the app parks one tokenized placeholder here until the
//  authoritative conversation projection returns the row carrying that exact token.
//

import Foundation
import MarmotKit

@MainActor
extension WorkspaceState {
    /// Parks a just-sent media message and starts the work that will publish it.
    func beginPendingOutgoingMediaSend(
        _ message: PendingOutgoingMediaMessage,
        for draftKey: ComposerDraftKey,
        account: AccountItem,
        client: any MarmotRuntime
    ) {
        // Captured before the append so it is the message ahead of this one, not this one.
        let predecessor = pendingOutgoingMediaMessagesByConversation[draftKey]?
            .last
            .flatMap { pendingOutgoingMediaSendTasks[$0.id] }
        pendingOutgoingMediaMessagesByConversation[draftKey, default: []].append(message)

        pendingOutgoingMediaSendTasks[message.id] = Task { [weak self] in
            // Publish in the order Send was pressed. A failed predecessor still releases this one:
            // its task finishes either way, it just leaves a failed bubble behind it.
            await predecessor?.value
            guard !Task.isCancelled else { return }
            await self?.completePendingOutgoingMediaSend(
                message.id,
                for: draftKey,
                account: account,
                client: client
            )
        }
    }

    /// Re-runs a failed outgoing message with the same durable client token unless MDK terminally
    /// refused that token with `.refusedNewMembers`, in which case a fresh token starts a new
    /// submission against the current group membership.
    func retryPendingOutgoingMediaMessage(_ id: PendingOutgoingMediaMessage.ID) {
        guard let draftKey = selectedComposerDraftKey,
            let index = pendingOutgoingMediaMessagesByConversation[draftKey]?.firstIndex(where: { $0.id == id }),
            let message = pendingOutgoingMediaMessagesByConversation[draftKey]?[index],
            message.state == .failed,
            let account = activeAccount,
            account.id == draftKey.accountId,
            let client
        else { return }
        if message.needsFreshClientTokenOnRetry {
            pendingOutgoingMediaMessagesByConversation[draftKey]?[index].clientToken = UUID().uuidString.lowercased()
            pendingOutgoingMediaMessagesByConversation[draftKey]?[index].needsFreshClientTokenOnRetry = false
        }
        // Off `.failed` synchronously, so the guard above makes retries single-flight: MDK uploads
        // to Blossom with fresh nonces before checking `client_token`, so a second click before the
        // UI hides Retry must not launch a concurrent upload for the same message.
        pendingOutgoingMediaMessagesByConversation[draftKey]?[index].state = .uploading
        pendingOutgoingMediaSendTasks[id]?.cancel()
        pendingOutgoingMediaSendTasks[id] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.completePendingOutgoingMediaSend(
                id,
                for: draftKey,
                account: account,
                client: client
            )
        }
    }

    /// Drops a failed outgoing message. Only offered once it has failed: a message still on its way
    /// out has no cancellation story in the core, so the affordance would be a lie.
    func discardPendingOutgoingMediaMessage(_ id: PendingOutgoingMediaMessage.ID) {
        guard let draftKey = selectedComposerDraftKey else { return }
        removePendingOutgoingMediaMessage(id, in: draftKey)
    }

    func cancelAllPendingOutgoingMediaSends() {
        for key in Array(pendingOutgoingMediaMessagesByConversation.keys) {
            cancelPendingOutgoingMediaSends(for: key)
        }
        pendingOutgoingMediaMessagesByConversation.removeAll()
    }

    func cancelPendingOutgoingMediaSends(for draftKey: ComposerDraftKey) {
        for message in pendingOutgoingMediaMessagesByConversation[draftKey] ?? [] {
            pendingOutgoingMediaSendTasks.removeValue(forKey: message.id)?.cancel()
        }
        pendingOutgoingMediaMessagesByConversation[draftKey] = nil
    }

    func cancelPendingOutgoingMediaSends(forAccountId accountId: String) {
        let keys = pendingOutgoingMediaMessagesByConversation.keys.filter { $0.accountId == accountId }
        for draftKey in keys {
            cancelPendingOutgoingMediaSends(for: draftKey)
        }
    }

    /// Retires media placeholders that MDK has already durably admitted (`.publishing`) when the
    /// user leaves the conversation before the final projection snapshot arrives. In-flight
    /// `.uploading` sends and `.failed` retries stay untouched.
    func retireAdmittedPendingOutgoingMediaMessages(for draftKey: ComposerDraftKey) {
        guard var messages = pendingOutgoingMediaMessagesByConversation[draftKey],
            messages.contains(where: { $0.state == .publishing })
        else { return }
        for message in messages where message.state == .publishing {
            pendingOutgoingMediaSendTasks.removeValue(forKey: message.id)?.cancel()
        }
        messages.removeAll { $0.state == .publishing }
        pendingOutgoingMediaMessagesByConversation[draftKey] = messages.isEmpty ? nil : messages
    }

    private func completePendingOutgoingMediaSend(
        _ id: PendingOutgoingMediaMessage.ID,
        for draftKey: ComposerDraftKey,
        account: AccountItem,
        client: any MarmotRuntime
    ) async {
        guard let message = pendingOutgoingMediaMessage(id, in: draftKey) else { return }

        setPendingOutgoingMediaMessageState(.uploading, for: id, in: draftKey)

        let caption = message.caption.isEmpty ? nil : message.caption
        // MDK keeps this reply target through upload and durable admission, and refuses a
        // malformed one before anything uploads.
        let messageTags = MessageReplyTags.tags(replyingTo: message.replyContext?.targetMessageId)
        do {
            let submission: MediaUploadSubmissionFfi
            switch MediaUploadRoute.route(byteCounts: message.attachments.map(\.data.count)) {
            case .bytes:
                submission = try await client.uploadMediaWithClientToken(
                    accountRef: account.accountRef,
                    groupIdHex: draftKey.chatId,
                    request: MediaUploadRequestFfi(
                        attachments: message.attachments.map(\.uploadRequest),
                        caption: caption,
                        send: true,
                        blossomServer: nil,
                        messageTags: messageTags
                    ),
                    clientToken: message.clientToken
                )
            case .files:
                // Hundreds of megabytes must not cross the FFI as one array: MDK copies each
                // source file into its store with bounded buffers instead.
                let control = MediaFileTransferControlFfi()
                let accountRef = account.accountRef
                let groupIdHex = draftKey.chatId
                let clientToken = message.clientToken
                submission = try await MediaFileUploadRunner.run(message.attachments, control: control) {
                    requests in
                    try await client.uploadMediaFilesWithClientToken(
                        accountRef: accountRef,
                        groupIdHex: groupIdHex,
                        request: MediaFileUploadRequestFfi(
                            attachments: requests,
                            caption: caption,
                            send: true,
                            blossomServer: nil,
                            messageTags: messageTags
                        ),
                        control: control,
                        clientToken: clientToken
                    )
                }
            }
            guard submission.acceptance != nil else {
                throw MarmotKitError.InvalidMediaReference(
                    details: "Media upload completed without durable message admission"
                )
            }
            let references = submission.upload.attachments.compactMap(\.reference)
            guard references.count == message.attachments.count else {
                throw MarmotKitError.InvalidMediaReference(
                    details: "One or more media attachments were not retained for sending"
                )
            }

            // The retained references are now authoritative. Keep the old plaintext cache warm
            // during the ownership migration, but never perform another host-side upload/send.
            await cacheOutgoingMediaPlaintext(
                message.attachments,
                references: references,
                accountId: account.id,
                groupIdHex: draftKey.chatId
            )
        } catch {
            var refusedNewMembers = false
            // An interrupted host await can race durable local admission. Resolve that ambiguity
            // with the same token rather than creating another semantic media send on retry.
            if let status = try? client.localSendStatus(
                accountRef: account.accountRef,
                groupIdHex: draftKey.chatId,
                clientToken: message.clientToken
            ) {
                switch status {
                case .queued, .engineOwned, .completed:
                    if selectedComposerDraftKey != draftKey {
                        removePendingOutgoingMediaMessage(id, in: draftKey)
                        return
                    }
                    setPendingOutgoingMediaMessageState(.publishing, for: id, in: draftKey)
                    await refreshSelectedTimelineAfterSend(
                        groupIdHex: draftKey.chatId,
                        account: account,
                        client: client
                    )
                    return
                case .rejected:
                    break
                case .refusedNewMembers:
                    // MDK permanently refuses this token because the group gained a member account
                    // before admission. Nothing was sent, so Retry must mint a fresh client token.
                    refusedNewMembers = true
                }
            }
            lastError = UserFacingError.message(for: error)
            markPendingOutgoingMediaMessageFailed(
                for: id,
                in: draftKey,
                needsFreshClientTokenOnRetry: refusedNewMembers
            )
            return
        }

        clearMediaReferenceResolutionCache(forAccountId: account.id, groupIdHex: draftKey.chatId)
        guard selectedComposerDraftKey == draftKey else {
            // Off-screen admission (forwarding to another chat, or switching away mid-upload) has
            // no visible transcript to flash; retire the placeholder now so it cannot linger as a
            // ghost bubble if this chat later reopens away from the tail.
            removePendingOutgoingMediaMessage(id, in: draftKey)
            return
        }
        setPendingOutgoingMediaMessageState(.publishing, for: id, in: draftKey)
        // Re-window first, then drop the placeholder. Either order is safe on the delta path — the
        // core commits an own send locally as part of publishing, so a subscription delta may
        // already have put the real row on screen, where the digest match hides this bubble anyway.
        // What the old order cost was the *other* path: dropping the placeholder before the window
        // came back left a frame with neither row in it, so the transcript flashed where the
        // message had been. Retiring it afterwards makes the swap seamless in both directions.
        await refreshSelectedTimelineAfterSend(
            groupIdHex: draftKey.chatId,
            account: account,
            client: client
        )
        // Durable local admission is success, but only a projected row carrying this exact token
        // can retire the pending bubble while this chat stays selected. If the user switches away
        // before the snapshot arrives, `retireAdmittedPendingOutgoingMediaMessages(for:)` retires it.
    }

    private func pendingOutgoingMediaMessage(
        _ id: PendingOutgoingMediaMessage.ID,
        in draftKey: ComposerDraftKey
    ) -> PendingOutgoingMediaMessage? {
        pendingOutgoingMediaMessagesByConversation[draftKey]?.first { $0.id == id }
    }

    private func setPendingOutgoingMediaMessageState(
        _ state: PendingOutgoingMediaMessageState,
        for id: PendingOutgoingMediaMessage.ID,
        in draftKey: ComposerDraftKey
    ) {
        guard let index = pendingOutgoingMediaMessagesByConversation[draftKey]?.firstIndex(where: { $0.id == id })
        else { return }
        pendingOutgoingMediaMessagesByConversation[draftKey]?[index].state = state
    }

    private func markPendingOutgoingMediaMessageFailed(
        for id: PendingOutgoingMediaMessage.ID,
        in draftKey: ComposerDraftKey,
        needsFreshClientTokenOnRetry: Bool
    ) {
        guard let index = pendingOutgoingMediaMessagesByConversation[draftKey]?.firstIndex(where: { $0.id == id })
        else { return }
        pendingOutgoingMediaMessagesByConversation[draftKey]?[index].state = .failed
        pendingOutgoingMediaMessagesByConversation[draftKey]?[index].needsFreshClientTokenOnRetry =
            needsFreshClientTokenOnRetry
    }

    private func removePendingOutgoingMediaMessage(
        _ id: PendingOutgoingMediaMessage.ID,
        in draftKey: ComposerDraftKey
    ) {
        pendingOutgoingMediaSendTasks.removeValue(forKey: id)
        var messages = pendingOutgoingMediaMessagesByConversation[draftKey] ?? []
        messages.removeAll { $0.id == id }
        pendingOutgoingMediaMessagesByConversation[draftKey] = messages.isEmpty ? nil : messages
    }
}

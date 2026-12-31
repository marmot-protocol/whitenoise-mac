//
//  OutgoingMessages.swift
//  whitenoise-mac
//
//  The one owner of messages on their way from the Send button to MarmotKit.
//

import Foundation
import MarmotKit
import Observation

/// Sends messages, and holds each one until its row from MarmotKit takes its place. One that fails waits
/// here until the user sends it again or removes it.
///
/// It covers every profile, because a message goes on being sent while another profile is open.
@MainActor
@Observable
final class OutgoingMessages {
    typealias Chat = WorkspaceState.ComposerDraftKey

    /// Oldest first.
    private(set) var byChat: [Chat: [PendingOutgoingMessage]] = [:]
    /// The last attempt to send each message in `byChat`.
    @ObservationIgnored private(set) var attempts: [PendingOutgoingMessage.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private let mediaCache: MessageMediaDiskCache
    /// Whether a chat is on screen, where a message stays until its row is there.
    @ObservationIgnored private let isOpen: @MainActor (Chat) -> Bool

    init(mediaCache: MessageMediaDiskCache, isOpen: @escaping @MainActor (Chat) -> Bool) {
        self.mediaCache = mediaCache
        self.isOpen = isOpen
    }

    /// Adds a message to its chat and sends it after those before it, whether or not they go out. A text does
    /// not wait for photos and files, which can take minutes to upload, nor they for a text.
    @discardableResult
    func send(
        _ message: PendingOutgoingMessage, to chatId: String, from account: AccountItem, client: any MarmotRuntime
    ) -> Task<Void, Never> {
        send(message, after: nil, to: chatId, from: account, client: client)
    }

    /// Adds messages that belong together, each sent after the one before it, whatever their kinds. Returns
    /// once none of them is on its way any more.
    func send(
        inOrder messages: [PendingOutgoingMessage], to chatId: String, from account: AccountItem,
        client: any MarmotRuntime
    ) async {
        var last: Task<Void, Never>?
        for message in messages {
            last = send(message, after: last, to: chatId, from: account, client: client)
        }
        await last?.value
    }

    private func send(
        _ message: PendingOutgoingMessage, after previous: Task<Void, Never>?, to chatId: String,
        from account: AccountItem, client: any MarmotRuntime
    ) -> Task<Void, Never> {
        let chat = Chat(accountId: account.id, chatId: chatId)
        let sameKind = (byChat[chat] ?? []).filter { $0.attachments.isEmpty == message.attachments.isEmpty }
        let earlier = sameKind.compactMap { attempts[$0.id] } + [previous].compactMap(\.self)
        byChat[chat, default: []].append(message)
        return attempt(message.id, after: earlier, from: account, client: client)
    }

    /// Sends a failed message again. It does not wait for the messages sent since, which stand below it.
    func retry(_ id: PendingOutgoingMessage.ID, from account: AccountItem, client: any MarmotRuntime) {
        guard let (chat, message) = find(id), chat.accountId == account.id, message.isFailed else { return }
        // Before the attempt starts, so that a second press finds nothing to send again.
        change(id) { $0.prepareRetry() }
        attempt(id, from: account, client: client)
    }

    /// Forgets messages, and stops what is still being done for them.
    func remove(where isRemoved: (Chat, PendingOutgoingMessage) -> Bool) {
        for (chat, messages) in byChat {
            let removed = messages.filter { isRemoved(chat, $0) }
            guard !removed.isEmpty else { continue }
            for message in removed {
                attempts.removeValue(forKey: message.id)?.cancel()
            }
            let kept = messages.filter { !isRemoved(chat, $0) }
            byChat[chat] = kept.isEmpty ? nil : kept
        }
    }

    /// Forgets what MarmotKit already has when a chat is left. Kept, it could stand at the foot of the chat
    /// when that opens again further up, where the message's own row is not loaded.
    func leave(_ chat: Chat) {
        remove { $0 == chat && $1.state == .admitted }
    }

    /// Hands the messages of a chat to the one MarmotKit replaced it with. What is still being sent goes on.
    func move(from oldChat: Chat, to newChat: Chat) {
        guard let moved = byChat.removeValue(forKey: oldChat) else { return }
        // The old chat was gone before anything could be sent to the new one.
        byChat[newChat, default: []].insert(contentsOf: moved, at: 0)
    }

    func message(_ id: PendingOutgoingMessage.ID) -> PendingOutgoingMessage? {
        find(id)?.message
    }

    private func find(_ id: PendingOutgoingMessage.ID) -> (chat: Chat, message: PendingOutgoingMessage)? {
        for (chat, messages) in byChat {
            if let message = messages.first(where: { $0.id == id }) { return (chat, message) }
        }
        return nil
    }

    private func change(_ id: PendingOutgoingMessage.ID, _ apply: (inout PendingOutgoingMessage) -> Void) {
        for (chat, var messages) in byChat {
            guard let index = messages.firstIndex(where: { $0.id == id }) else { continue }
            apply(&messages[index])
            byChat[chat] = messages
        }
    }

    @discardableResult
    private func attempt(
        _ id: PendingOutgoingMessage.ID,
        after earlier: [Task<Void, Never>] = [],
        from account: AccountItem,
        client: any MarmotRuntime
    ) -> Task<Void, Never> {
        let task = Task { [weak self] in
            for attempt in earlier { await attempt.value }
            await self?.deliver(id, accountRef: account.accountRef, client: client)
        }
        attempts[id] = task
        return task
    }

    private func deliver(_ id: PendingOutgoingMessage.ID, accountRef: String, client: any MarmotRuntime) async {
        // Looked up now: while the message waited, MarmotKit may have replaced its chat.
        guard let (chat, message) = find(id) else { return }
        change(id) { $0.state = .sending }
        do {
            try await handOver(message, in: chat, accountRef: accountRef, client: client)
        } catch {
            // Gone meanwhile: its row is there, or its chat or its profile is not.
            guard find(id) != nil else { return }
            // The answer can be lost after MarmotKit took the message. The token tells.
            let status = try? await FFIExecutor.run {
                try client.localSendStatus(
                    accountRef: accountRef, groupIdHex: chat.chatId, clientToken: message.clientToken)
            }
            switch status {
            case .queued, .engineOwned, .completed:
                break
            case .rejected, .refusedNewMembers, nil:
                change(id) {
                    $0.state = .failed(
                        reason: UserFacingError.message(for: error), needsNewToken: status == .refusedNewMembers)
                }
                return
            }
        }
        // Looked up again: the chat may have been replaced or left since.
        guard let chat = find(id)?.chat else { return }
        if isOpen(chat) {
            change(id) { $0.state = .admitted }
        } else {
            remove { $1.id == id }
        }
    }

    /// Gives the message to MarmotKit, which has it when this returns.
    private func handOver(
        _ message: PendingOutgoingMessage, in chat: Chat, accountRef: String, client: any MarmotRuntime
    ) async throws {
        if !message.attachments.isEmpty {
            let references = try await upload(message, in: chat, accountRef: accountRef, client: client)
            await cache(message.attachments, references: references, in: chat)
        } else if let replyContext = message.replyContext {
            _ = try await client.replyToMessageWithClientToken(
                accountRef: accountRef,
                groupIdHex: chat.chatId,
                targetMessageId: replyContext.targetMessageId,
                text: message.text,
                clientToken: message.clientToken
            )
        } else {
            _ = try await client.sendTextWithClientToken(
                accountRef: accountRef, groupIdHex: chat.chatId, text: message.text, clientToken: message.clientToken)
        }
    }

    /// Uploads the attachments and sends their message in one call to MarmotKit.
    private func upload(
        _ message: PendingOutgoingMessage, in chat: Chat, accountRef: String, client: any MarmotRuntime
    ) async throws -> [MediaAttachmentReferenceFfi] {
        let caption = message.text.isEmpty ? nil : message.text
        // MDK keeps this reply target through upload and durable admission, and refuses a
        // malformed one before anything uploads.
        let messageTags = MessageReplyTags.tags(replyingTo: message.replyContext?.targetMessageId)
        let submission: MediaUploadSubmissionFfi
        switch MediaUploadRoute.route(byteCounts: message.attachments.map(\.data.count)) {
        case .bytes:
            submission = try await client.uploadMediaWithClientToken(
                accountRef: accountRef,
                groupIdHex: chat.chatId,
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
            submission = try await MediaFileUploadRunner.run(message.attachments, control: control) { requests in
                try await client.uploadMediaFilesWithClientToken(
                    accountRef: accountRef,
                    groupIdHex: chat.chatId,
                    request: MediaFileUploadRequestFfi(
                        attachments: requests,
                        caption: caption,
                        send: true,
                        blossomServer: nil,
                        messageTags: messageTags
                    ),
                    control: control,
                    clientToken: message.clientToken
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
        return references
    }

    /// Files the plaintext we just published under the same cache key the bubble will look it up
    /// by, so an outgoing attachment renders from disk instead of round-tripping through Blossom.
    ///
    /// This is the durable copy, and it is what every render after the first one reads. The *first*
    /// frame of the published row cannot come from here — opening the container, decrypting and
    /// verifying is asynchronous, so a row that waited on it came up on a spinner over bytes this
    /// process was still holding; it is primed from the outgoing message's own attachments instead
    /// (`primeOwnSendMediaDownload`).
    private func cache(
        _ attachments: [PendingMediaAttachment], references: [MediaAttachmentReferenceFfi], in chat: Chat
    ) async {
        // An attachment over the inline cap would evict most of the cache on its own, and MDK
        // already retains the bytes it sent, so the bubble reads it back from there instead.
        for (attachment, reference) in zip(attachments, references)
        where OutgoingMediaDraftProcessor.isInline(attachment) {
            let cacheKey = MessageMediaDiskCacheKey(
                accountId: chat.accountId, groupIdHex: chat.chatId, reference: reference)
            await mediaCache.store(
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
}

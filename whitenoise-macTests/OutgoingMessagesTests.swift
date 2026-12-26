//
//  OutgoingMessagesTests.swift
//  whitenoise-macTests
//
//  The order in which messages leave and stand in their chat, and what stays of them. How a send ends, and
//  what the transcript shows meanwhile, is tested through the composer in `TimelineTests`.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct OutgoingMessagesTests {
    private let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
    private let account = AccountItem.samples[0]
    private let cache = MessageMediaDiskCache.makeIsolated()
    private let messages: OutgoingMessages

    init() {
        messages = OutgoingMessages(mediaCache: cache) { _ in true }
    }

    @Test func aTextWaitsForAnEarlierOneThatIsSentAgain() async throws {
        let first = await failedText("First")
        _ = await failedText("Second")
        runtime.messageActionGateEnabled = true
        messages.retry(first.id, from: account, client: runtime)
        await runtime.messageActionGate.waitUntilReached()

        let third = send("Third")
        await send("Elsewhere", to: "other").value
        runtime.releaseMessageActionGate()
        await third.value

        #expect(publishedTexts == ["First", "Second", "Elsewhere", "First", "Third"])
    }

    /// The app can learn that a chat was replaced only after something was sent in the new one.
    @Test func messagesOfAReplacedChatComeBeforeThoseSentSince() async {
        runtime.messageActionGateEnabled = true
        send("Before", to: "old")
        await runtime.messageActionGate.waitUntilReached()
        await send("Since", to: "new").value

        messages.move(from: chat("old"), to: chat("new"))
        let after = send("After", to: "new")
        await send("Elsewhere", to: "other").value
        runtime.releaseMessageActionGate()
        await after.value

        #expect(messages.byChat[chat("old")] == nil)
        #expect(messages.byChat[chat("new")]?.map(\.text) == ["Before", "Since", "After"])
        #expect(publishedTexts == ["Since", "Elsewhere", "Before", "After"])
    }

    /// Retry sends as the profile that is open, and two profiles can be in the same group.
    @Test func anotherProfileDoesNotSendAFailedMessageAgain() async throws {
        let failed = await failedText("Mine")

        messages.retry(failed.id, from: AccountItem.samples[1], client: runtime)
        await messages.attempts[failed.id]?.value

        #expect(messages.message(failed.id)?.isFailed == true)
        #expect(runtime.sendTextCallCount == 1)
    }

    /// Its row usually arrives before the call that sent it is over, and ends that call.
    @Test func aMessageWhoseRowIsThereIsNeitherLookedUpNorWaitedFor() async {
        runtime.messageActionGateEnabled = true
        let sending = send("Arrived")
        await runtime.messageActionGate.waitUntilReached()

        messages.remove { $1.text == "Arrived" }
        send("Next")
        #expect(await waitFor { publishedTexts == ["Next"] })
        runtime.sendTextError = CancellationError()
        runtime.releaseMessageActionGate()
        await sending.value

        #expect(runtime.syncCallThreadRecord("localSendStatus").isEmpty)
    }

    /// As when their chat is deleted.
    @Test func removedMessagesAreNotSentAlsoWhenTheyAreStillWaiting() async {
        runtime.messageActionGateEnabled = true
        let sends = [send("Being sent"), send("Waiting")]
        await runtime.messageActionGate.waitUntilReached()

        messages.remove { chat, _ in chat.chatId == "group" }
        #expect(sends.map(\.isCancelled) == [true, true])
        runtime.releaseMessageActionGate()
        for send in sends { await send.value }

        #expect(messages.byChat.isEmpty)
        #expect(!publishedTexts.contains("Waiting"))
    }

    /// What was just sent is drawn from this Mac, not fetched back. A large file would push everything else
    /// out of the cache, and MarmotKit keeps it anyway.
    @Test func aSentPhotoIsKeptInTheCacheAndALargeFileIsNot() async throws {
        let photo = PendingMediaAttachment(
            fileName: "photo.png", mediaType: "image/png", data: Data("photo".utf8), dim: nil)
        let film = PendingMediaAttachment(
            fileName: "film.mov", mediaType: "video/quicktime",
            data: Data(count: OutgoingMediaDraftProcessor.maxInlineAttachmentBytes + 1), dim: nil)

        await messages.send(
            PendingOutgoingMessage(text: "", attachments: [photo, film]), to: "group", from: account, client: runtime
        ).value

        var kept: [Data?] = []
        for reference in try #require(runtime.sentMediaAttachments.first).attachments {
            let key = MessageMediaDiskCacheKey(accountId: account.id, groupIdHex: "group", reference: reference)
            kept.append(await cache.cachedDownload(for: key)?.data)
        }
        #expect(kept == [photo.data, nil])
    }

    @Test func aProfilesMessagesEndWithItAndEverybodysWithAllData() async {
        let state = WorkspaceState(clientFactory: { [runtime] in runtime })
        let accounts = AccountItem.samples.prefix(2)
        runtime.sendTextError = MarmotKitError.NoUsableRelay
        for account in accounts {
            await state.outgoingMessages.send(
                PendingOutgoingMessage(text: "Unsent"), to: "group", from: account, client: runtime
            ).value
        }

        state.clearComposerDrafts(forAccountId: accounts[0].id)
        let afterSignOut = state.outgoingMessages.byChat.keys.map(\.accountId)
        #expect(afterSignOut == [accounts[1].id])

        state.clearAllComposerDrafts()
        let afterDeletingAllData = state.outgoingMessages.byChat
        #expect(afterDeletingAllData.isEmpty)
    }

    private var publishedTexts: [String] { runtime.publishedTexts.map(\.text) }

    private func chat(_ chatId: String) -> OutgoingMessages.Chat {
        OutgoingMessages.Chat(accountId: account.id, chatId: chatId)
    }

    @discardableResult
    private func send(_ text: String, to chatId: String = "group") -> Task<Void, Never> {
        messages.send(PendingOutgoingMessage(text: text), to: chatId, from: account, client: runtime)
    }

    private func failedText(_ text: String) async -> PendingOutgoingMessage {
        let message = PendingOutgoingMessage(text: text)
        runtime.sendTextError = MarmotKitError.NoUsableRelay
        await messages.send(message, to: "group", from: account, client: runtime).value
        runtime.sendTextError = nil
        return message
    }
}

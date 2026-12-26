import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// What the pickers behind the composer's `+` send goes out on the reply that is open.
struct ComposerPickerSendTests: WorkspaceTestSupport {
    private static let gif = RemoteGiphyMedia(
        url: URL(string: "https://media1.giphy.com/media/abc123/giphy.gif?cid=client&rid=giphy.gif")!,
        width: 480, height: 270, attribution: nil)

    /// Two chats, with the direct one open.
    @MainActor
    private static func openChat() async throws -> (WorkspaceState, FakeMarmotRuntime, ComposerPickerSend) {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        state.selectChat(try #require(state.activeChats.first { $0.id == "direct-group" }))
        let account = try #require(state.activeAccount)
        let conversation = ConversationViewModel(
            account: account, groupIdHex: "direct-group", runtime: runtime,
            stickers: StickerLibrary(accountRef: account.accountRef, runtime: runtime))
        return (state, runtime, ComposerPickerSend(workspace: state, conversation: conversation))
    }

    @MainActor
    private static func openReply(to messageId: String, in state: WorkspaceState) {
        state.startReply(
            to: MessageItem(
                id: messageId, senderName: "Alice", body: "Hi", sentAt: Date(timeIntervalSince1970: 1),
                isOutgoing: false))
    }

    @MainActor
    private static func savedDraft(of state: WorkspaceState, in runtime: FakeMarmotRuntime) async -> MessageDraftFfi? {
        await state.flushComposerDraftPersistence()
        return runtime.storedMessageDraft(accountRef: desktopAccount().label, groupIdHex: "direct-group")
    }

    @MainActor
    @Test func aPickedGifGoesOutAsTheOpenReplyAndUsesItUp() async throws {
        let (state, runtime, pickers) = try await Self.openChat()
        state.draftText = "typed"
        Self.openReply(to: "parent", in: state)
        let before = await Self.savedDraft(of: state, in: runtime)
        #expect(before?.replyToMessageIdHex == "parent")

        try await pickers.gif(Self.gif)

        let reply = SentReply(groupIdHex: "direct-group", targetMessageId: "parent", text: Self.gif.wireText)
        #expect(runtime.repliedMessage == reply)
        let openReply = state.replyDraftContext?.targetMessageId
        #expect(openReply == nil)
        // What is typed stays, and the reply does not come back with it after a relaunch.
        let after = await Self.savedDraft(of: state, in: runtime)
        #expect(after?.content == "typed")
        #expect(after?.replyToMessageIdHex == nil)

        try await pickers.gif(Self.gif)
        #expect(runtime.replyToMessageCallCount == 1)
        #expect(runtime.sendTextCallCount == 1)
    }

    @MainActor
    @Test func aPickedStickerAndAPollGoOutAsTheOpenReplyAndUseItUp() async throws {
        let (state, runtime, pickers) = try await Self.openChat()
        let replyTags = [["e", "parent"], ["q", "parent"]]

        Self.openReply(to: "parent", in: state)
        try await pickers.sticker(
            StickerFfi(
                packCoordinate: "30031:author:party", shortcode: "wave", url: "https://example.invalid/wave.png",
                plaintextSha256: "aa", mime: "image/png", width: 8, height: 8, alt: nil, emoji: nil))
        #expect(runtime.sentStickers.map(\.tags) == [replyTags])
        let afterTheSticker = state.replyDraftContext?.targetMessageId
        #expect(afterTheSticker == nil)

        Self.openReply(to: "parent", in: state)
        try await pickers.poll(
            PollDraft.Submission(
                question: "Lunch?", options: ["Tacos", "Ramen"], pollType: .singleChoice, endsAt: nil))
        #expect(runtime.createdPolls.map(\.messageTags) == [replyTags])
        let afterThePoll = state.replyDraftContext?.targetMessageId
        #expect(afterThePoll == nil)
    }

    @MainActor
    @Test func aPickThatCouldNotBeSentKeepsTheReplyOpen() async throws {
        let (state, runtime, pickers) = try await Self.openChat()
        Self.openReply(to: "parent", in: state)
        runtime.replyToMessageError = MarmotKitError.Publish(details: "offline")

        await #expect(throws: MarmotKitError.self) { try await pickers.gif(Self.gif) }

        let openReply = state.replyDraftContext?.targetMessageId
        #expect(openReply == "parent")
    }

    @MainActor
    @Test func aReplyOpenedWhileAPickIsOnItsWayStaysOpen() async throws {
        let (state, runtime, pickers) = try await Self.openChat()
        Self.openReply(to: "parent", in: state)
        runtime.messageActionGateEnabled = true
        let sending = Task { try await pickers.gif(Self.gif) }
        #expect(await waitFor { runtime.didReachMessageActionGate })

        Self.openReply(to: "newer", in: state)
        runtime.releaseMessageActionGate()
        try await sending.value

        let openReply = state.replyDraftContext?.targetMessageId
        #expect(openReply == "newer")
    }

    @MainActor
    @Test func aPickUsesUpItsReplyAlsoWhenAnotherChatIsOpenByThen() async throws {
        let (state, runtime, pickers) = try await Self.openChat()
        let sendingChat = try #require(state.selectedComposerDraftKey)
        Self.openReply(to: "parent", in: state)
        runtime.messageActionGateEnabled = true
        let sending = Task { try await pickers.gif(Self.gif) }
        #expect(await waitFor { runtime.didReachMessageActionGate })

        state.selectChat(try #require(state.activeChats.first { $0.id == "group" }))
        Self.openReply(to: "elsewhere", in: state)
        runtime.releaseMessageActionGate()
        try await sending.value

        let leftBehind = state.replyDraftContextByConversation[sendingChat]?.targetMessageId
        #expect(leftBehind == nil)
        let openReply = state.replyDraftContext?.targetMessageId
        #expect(openReply == "elsewhere")
    }
}

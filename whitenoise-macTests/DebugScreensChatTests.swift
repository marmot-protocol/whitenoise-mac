import Testing

@testable import whitenoise_mac

/// Opens every state of the Chat part. See `DebugScreensTests`.
@Suite(.serialized) @MainActor struct DebugScreensChatTests {
    @Test func wholeChatsOpen() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Whole Chats"])
    }
}

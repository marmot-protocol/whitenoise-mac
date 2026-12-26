import Testing

@testable import whitenoise_mac

/// Opens every state of the Chat part. See `DebugScreensTests`.
@Suite(.serialized) @MainActor struct DebugScreensChatTests {
    @Test func creatingPolls() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["New Poll in Chat"])
    }
    @Test func hovering() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Hovering in Chat", "Playback in Chat"])
    }
    @Test func speech() async {
        await HostedDebugApp.openEveryState(
            of: DebugChatPart.part, in: ["Reading Messages Aloud", "Voice Message Transcripts"])
    }
    @Test func windows() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Chat Window", "GIFs in Chat"])
    }
    @Test func wholeChatsOpen() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Whole Chats"])
    }
    @Test func openingAndFinding() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Opening a Chat", "Find in Chat"])
    }
    @Test func messageActions() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Message Actions"])
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Message Edit History"])
    }
    @Test func selections() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Selecting Messages", "Forwarding Messages"])
    }
    @Test func polls() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Voting in Chat", "Chat Poll Votes"])
    }
    @Test func attachments() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Sending Messages", "Receiving Attachments"])
    }
    @Test func viewingPhotos() async {
        await HostedDebugApp.openEveryState(of: DebugChatPart.part, in: ["Photos in Chat", "Chat Downloads"])
    }
    @Test func stickersAndReactions() async {
        await HostedDebugApp.openEveryState(
            of: DebugChatPart.part, in: ["Chat Stickers and Emoji", "Message Reactions"])
    }
    @Test func noticesAndLinks() async {
        await HostedDebugApp.openEveryState(
            of: DebugChatPart.part, in: ["Notices in Chat", "Links in Chat", "Translating Messages"])
    }
}

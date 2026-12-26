import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensComposerTests {
    @Test func writing() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Message Field", "Replies and Edits"])
    }

    @Test func attachments() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Draft Attachments", "Voice Drafts"])
    }

    @Test func pointer() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Long Drafts", "Dropping Files"])
    }

    @Test func speech() async {
        var sections = ["Voice Recording"]
        if #available(macOS 26, *) { sections.append("Message Dictation") }
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: sections)
    }

    @Test func suggestions() async {
        await HostedDebugApp.openEveryState(
            of: DebugComposerPart.part, in: ["Mentions and Commands", "Composer Buttons"])
    }

    @Test func translations() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Draft Language", "Translated Drafts"])
    }

    @Test func invitations() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Chat Invitations"])
    }

    @Test func history() async {
        await HostedDebugApp.openEveryState(
            of: DebugComposerPart.part, in: ["Read-only Conversations", "Leaving as Last Admin"])
    }

    @Test func gifs() async {
        guard #available(macOS 26, *) else { return }
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["GIF Search"])
    }

    @Test func stickers() async {
        guard #available(macOS 26, *) else { return }
        await HostedDebugApp.openEveryState(
            of: DebugComposerPart.part, in: ["Composer Stickers", "Browse Sticker Packs", "Sticker Pack Details"])
    }

    @Test func emojiSets() async {
        await HostedDebugApp.openEveryState(of: DebugComposerPart.part, in: ["Browse Emoji Sets", "Emoji Set Details"])
    }
}

import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensChatInfoTests {
    @Test func directChats() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Direct Chat Info"])
    }
    @Test func groups() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Group Chat Info"])
    }
    @Test func profiles() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Member Profiles"])
    }
    @Test func nicknames() async {
        // Each nickname sheet needs its own turn with the field editor.
        let section = DebugChatInfoPart.nicknames
        for screen in section.screens {
            let one = DebugPart(title: DebugChatInfoPart.part.title, sections: [DebugSection(section.title, [screen])])
            await HostedDebugApp.openEveryState(of: one, in: [section.title])
        }
    }
    @Test func keys() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Profile Security Keys"])
    }
    @Test func quick() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Actions"])
    }
    @Test func members() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Group Member List"])
    }
    @Test func blocking() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Blocking"])
    }
    @Test func roles() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Leaving as Admin"])
    }
    @Test func leave() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Leaving a Group"])
    }
    @Test func delete() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Removing a Group"])
    }
    @Test func endingGroup() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Ending a Group"])
    }
    @Test func endStatus() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Group Ending Status"])
    }
    @Test func devices() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Invitations and Devices"])
    }
    @Test func encryption() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Encryption"])
    }
    @Test func diagnostics() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Diagnostics"])
    }
    @Test func mediaStrip() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Chat Info Shared Media"])
    }
    @Test func common() async {
        await HostedDebugApp.openEveryState(of: DebugChatInfoPart.part, in: ["Contact Details in Chat Info"])
    }
}

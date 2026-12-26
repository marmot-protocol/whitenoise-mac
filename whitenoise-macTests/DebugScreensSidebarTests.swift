import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensSidebarTests {
    @Test func rows() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Chat List Rows", "Chat List Previews"])
    }
    @Test func filtersAndPanel() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Chat List Filters"])
    }
    @Test func empty() async {
        await HostedDebugApp.openEveryState(
            of: DebugSidebarPart.part, in: ["First Chats on This Mac"]
        )
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Selecting Chats"])
    }
    @Test func search() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Sidebar Search"])
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Matching Chats"])
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Matching Messages"])
    }
    @Test func pages() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Older Sidebar Results"])
    }
    @Test func notices() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Chat List Notices"])
    }
    @Test func profiles() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Sidebar Profiles"])
    }
    @Test func window() async {
        await HostedDebugApp.openEveryState(of: DebugSidebarPart.part, in: ["Chat List Window"])
    }
}

import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensAgentsTests {
    @Test func activity() async {
        await HostedDebugApp.openEveryState(of: DebugAgentsPart.part, in: ["Agent Activity", "Agent Session"])
    }
    @Test func messages() async {
        await HostedDebugApp.openEveryState(of: DebugAgentsPart.part, in: ["Agent Messages", "Agent Plans"])
    }
    @Test func tools() async {
        await HostedDebugApp.openEveryState(of: DebugAgentsPart.part, in: ["Agent Tools"])
    }
    @Test func answers() async {
        await HostedDebugApp.openEveryState(of: DebugAgentsPart.part, in: ["Agent Approvals", "Agent Questions"])
    }
    @Test func threads() async {
        await HostedDebugApp.openEveryState(of: DebugAgentsPart.part, in: ["Agent Tasks", "Subagent Threads"])
    }
}

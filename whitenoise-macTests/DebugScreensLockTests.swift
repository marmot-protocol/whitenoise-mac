import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensLockTests {
    @Test func locked() async {
        await HostedDebugApp.openEveryState(of: DebugLockPart.part, in: ["White Noise Locked"])
    }
    @Test func settings() async {
        await HostedDebugApp.openEveryState(of: DebugLockPart.part, in: ["App Lock Settings"])
    }
}

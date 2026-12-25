import Testing

@testable import whitenoise_mac

struct FfiGateTests {
    /// A test that waits for a call that never comes would otherwise outlive its own time limit,
    /// which can only cancel it, and hold up the whole run.
    @Test func waitingForACallThatNeverComesEndsWithTheWaitingTask() async {
        let gate = AsyncFfiGate()
        gate.isEnabled = true

        let early = Task { await gate.waitUntilReached() }
        early.cancel()
        await early.value

        let waiting = Task { await gate.waitUntilReached() }
        try? await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        await waiting.value

        #expect(!gate.didReach)
    }
}

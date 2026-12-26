import Foundation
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

    /// A test lets go of its gate when it gives up waiting. A call that comes after that finds nobody left to
    /// release it, and would hold its thread for good.
    @Test func aCallAfterTheReleaseIsNotHeld() async {
        let gate = BlockingFfiGate()
        gate.isEnabled = true
        gate.release()
        // Should the gate forget that, the call below is held, and this lets go of it once the test has failed.
        defer { gate.release() }

        let passed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            gate.passIfArmed()
            passed.signal()
        }

        #expect(await waitForSemaphore(passed) == .success)
        #expect(gate.didReach)
    }
}

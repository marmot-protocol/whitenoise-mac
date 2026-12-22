import Foundation
import Testing

@testable import whitenoise_mac

/// Runs the hold's main-loop turns by hand, so the tests do not depend on how the run loop orders
/// its work.
@MainActor
private final class ManualTurns {
    private var queued: [() -> Void] = []

    func schedule(_ work: @escaping () -> Void) { queued.append(work) }

    /// Runs what was queued before this call; work queued while it runs waits for the next turn.
    func runTurn() {
        let batch = queued
        queued = []
        for work in batch { work() }
    }
}

/// Closing Chat Info must not raise the window's minimum width before AppKit has finished taking
/// the pane away: the 940 pt minimum is then checked while the 340 pt pane still counts, and the
/// window grows by the pane's width (#1419).
@MainActor
struct ReducedMinimumHoldTests {
    @Test func holdsTheReducedMinimumUntilTheSettleTurnsHavePassed() {
        let turns = ManualTurns()
        let hold = ReducedMinimumHold(schedule: turns.schedule)
        #expect(!hold.isHolding)

        hold.begin(afterTurns: 3)
        #expect(hold.isHolding)
        turns.runTurn()
        #expect(hold.isHolding)
        turns.runTurn()
        #expect(hold.isHolding)
        turns.runTurn()
        #expect(!hold.isHolding)
    }

    @Test func aNewerHoldIsNotReleasedByTheOlderOnesTurns() {
        let turns = ManualTurns()
        let hold = ReducedMinimumHold(schedule: turns.schedule)

        hold.begin(afterTurns: 2)
        turns.runTurn()
        // Chat Info was reopened and closed again before the first hold finished.
        hold.begin(afterTurns: 2)
        turns.runTurn()
        #expect(hold.isHolding, "the first hold's last turn must not release the second hold")
        turns.runTurn()
        #expect(!hold.isHolding)
    }

    @Test func aHoldOfOneTurnReleasesOnTheNextTurn() {
        let turns = ManualTurns()
        let hold = ReducedMinimumHold(schedule: turns.schedule)

        hold.begin(afterTurns: 1)
        #expect(hold.isHolding)
        turns.runTurn()
        #expect(!hold.isHolding)
    }

    @Test func aHoldWithTheDefaultSchedulerEndsAfterTheRunLoopTurns() async {
        let hold = ReducedMinimumHold()
        hold.begin()
        #expect(hold.isHolding)
        for _ in 0..<(ReducedMinimumHold.settleTurns * 3) {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        #expect(!hold.isHolding)
    }
}

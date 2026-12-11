import MarmotKit
import Testing
import os

@testable import whitenoise_mac

/// MarmotKit 0.15's account recovery status: which chats, and whether the inbox, are still catching
/// up after time offline. The app shows "Catching up" from it and re-reads on `RecoveryStatusChanged`.
@MainActor
struct AccountRecoveryStatusTests: WorkspaceTestSupport {
    private static let account = AccountItem.samples[0]

    private func makeModel(_ runtime: FakeMarmotRuntime, showDelay: Duration = .zero) -> AccountRecoveryStatusViewModel
    {
        AccountRecoveryStatusViewModel(
            accountRef: Self.account.accountRef,
            accountIdHex: Self.account.accountIdHex,
            runtime: runtime,
            showDelay: showDelay
        )
    }

    /// MDK reports every short fetch its recovery runner makes, so a chat or the inbox shows
    /// "Catching up" only after `showDelay` without a break, hides as soon as MDK clears it, and a
    /// break starts the wait over. No step depends on how late a sleep wakes: a model that kept
    /// the old start time would show the re-reported group within the same `refresh()`.
    @Test func catchingUpShowsOnlyAfterAnUnbrokenDelayAndABreakRestartsIt() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.catchingUpGroupIds = ["group"]
        runtime.inboxCatchingUp = true
        let model = makeModel(runtime, showDelay: .milliseconds(100))

        await model.refresh()
        #expect(!model.isCatchingUp)
        await Self.waitUntil { model.isCatchingUp(groupIdHex: "group") }
        #expect(model.isCatchingUp)

        runtime.catchingUpGroupIds = []
        runtime.inboxCatchingUp = false
        await model.refresh()
        #expect(!model.isCatchingUp)

        runtime.catchingUpGroupIds = ["group"]
        await model.refresh()
        #expect(!model.isCatchingUp(groupIdHex: "group"))
        #expect(!model.isCatchingUp)
        model.stop()
    }

    @Test func catchingUpGroupsAreMatchedWhateverTheirCase() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.catchingUpGroupIds = ["ABCDEF"]
        let model = makeModel(runtime)

        await model.refresh()

        #expect(model.isCatchingUp)
        #expect(model.isCatchingUp(groupIdHex: "abcdef"))
        #expect(!model.isCatchingUp(groupIdHex: "other"))
        #expect(!model.inboxCatchingUp)
    }

    @Test func theInboxAloneCountsAsCatchingUp() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.inboxCatchingUp = true
        let model = makeModel(runtime)

        await model.refresh()

        #expect(model.isCatchingUp)
        #expect(model.catchingUpGroupIds.isEmpty)
    }

    @Test func aFailedReadKeepsTheLastStatus() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.catchingUpGroupIds = ["group"]
        let model = makeModel(runtime)
        await model.refresh()
        runtime.accountRecoveryStatusError = FakeMarmotRuntimeError.unused

        await model.refresh()

        #expect(model.isCatchingUp(groupIdHex: "group"))
    }

    @Test func aChangeEventForThisAccountReReadsAndOthersAreIgnored() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.catchingUpGroupIds = ["group"]
        let model = makeModel(runtime)
        model.start()
        defer { model.stop() }
        await Self.waitUntil { runtime.accountRecoveryStatusCallCount == 1 }
        #expect(model.isCatchingUp(groupIdHex: "group"))

        runtime.catchingUpGroupIds = []
        runtime.eventHub.emit(
            .recoveryStatusChanged(accountIdHex: AccountItem.samples[1].accountIdHex, accountLabel: "other")
        )
        runtime.eventHub.emit(
            .recoveryStatusChanged(accountIdHex: Self.account.accountIdHex.uppercased(), accountLabel: "jeff")
        )
        await Self.waitUntil { !model.isCatchingUp }

        #expect(runtime.accountRecoveryStatusCallCount == 2)
        #expect(!model.isCatchingUp)
    }

    @Test func switchingAccountsDiscardsTheOldStatus() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.catchingUpGroupIds = ["group"]
        let session = SessionState()
        await session.activate(account: AccountItem.samples[0], runtime: runtime, connectivityAvailable: true)
        let first = try #require(session.accountScope?.recoveryStatus)
        await first.refresh()
        #expect(first.catchingUpGroupIds == ["group"])

        runtime.catchingUpGroupIds = []
        await session.activate(account: AccountItem.samples[1], runtime: runtime, connectivityAvailable: true)
        let second = try #require(session.accountScope?.recoveryStatus)

        #expect(second !== first)
        #expect(second.catchingUpGroupIds.isEmpty)
        #expect(!second.isCatchingUp)
        await session.deactivate()
    }

    @Test func stopDropsCoalescedRefreshInsteadOfRestartingReadsAfterStop() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let firstReadGate = AsyncFfiGate()
        firstReadGate.isEnabled = true
        defer { firstReadGate.release() }
        runtime.accountRecoveryStatusHandler = { callIndex in
            if callIndex == 1 {
                await firstReadGate.passIfArmed()
            }
            return AccountRecoveryStatusFfi(
                catchingUpGroupIdsHex: ["stale-group"],
                inboxCatchingUp: true,
                notices: []
            )
        }
        let model = makeModel(runtime)

        let firstRefresh = Task { await model.refresh() }
        await firstReadGate.waitUntilReached()

        let coalescedRefresh = Task { await model.refresh() }
        await Task.yield()

        model.stop()
        firstReadGate.release()
        await firstRefresh.value
        await coalescedRefresh.value

        #expect(runtime.accountRecoveryStatusCallCount == 1)
        #expect(model.catchingUpGroupIds.isEmpty)
        #expect(!model.inboxCatchingUp)
    }

    @Test func staleReadUnwindingAfterStopAndRestartPreservesReplacementReadTaskAndNeverOverlaps() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let firstReadGate = AsyncFfiGate()
        firstReadGate.isEnabled = true
        let secondReadGate = AsyncFfiGate()
        secondReadGate.isEnabled = true
        defer {
            firstReadGate.release()
            secondReadGate.release()
        }
        runtime.accountRecoveryStatusHandler = { callIndex in
            switch callIndex {
            case 1:
                await firstReadGate.passIfArmed()
                return AccountRecoveryStatusFfi(
                    catchingUpGroupIdsHex: ["stale-group"],
                    inboxCatchingUp: true,
                    notices: []
                )
            case 2:
                await secondReadGate.passIfArmed()
                return AccountRecoveryStatusFfi(
                    catchingUpGroupIdsHex: ["intermediate-group"],
                    inboxCatchingUp: false,
                    notices: []
                )
            default:
                return AccountRecoveryStatusFfi(
                    catchingUpGroupIdsHex: ["fresh-group"],
                    inboxCatchingUp: false,
                    notices: []
                )
            }
        }
        let model = makeModel(runtime)

        let firstRefresh = Task { await model.refresh() }
        await firstReadGate.waitUntilReached()

        model.stop()

        let secondRefresh = Task { await model.refresh() }
        await secondReadGate.waitUntilReached()

        // Let the cancelled generation unwind while generation 2's read is still in flight.
        firstReadGate.release()
        await firstRefresh.value

        // A concurrent refresh must coalesce behind generation 2's active read instead of starting
        // a third overlapping FFI call while call 2 is suspended.
        let thirdRefresh = Task { await model.refresh() }
        await Task.yield()
        #expect(runtime.accountRecoveryStatusCallCount == 2)

        secondReadGate.release()
        await secondRefresh.value
        await thirdRefresh.value

        #expect(runtime.accountRecoveryStatusCallCount == 3)
        #expect(model.catchingUpGroupIds == ["fresh-group"])
        #expect(!model.inboxCatchingUp)
        model.stop()
    }

    @Test func cancelledEventObserverReturningAfterStopAndRestartDoesNotTriggerExtraRead() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let firstNextEventGate = AsyncFfiGate()
        firstNextEventGate.isEnabled = true
        let secondReadGate = AsyncFfiGate()
        secondReadGate.isEnabled = true
        let nextEventCalls = OSAllocatedUnfairLock(initialState: 0)
        defer {
            firstNextEventGate.release()
            secondReadGate.release()
        }

        let accountIdHex = Self.account.accountIdHex
        runtime.nextEventHandler = { subscription in
            let call = nextEventCalls.withLock { count -> Int in
                count += 1
                return count
            }
            if call == 1 {
                await firstNextEventGate.passIfArmed()
                return .recoveryStatusChanged(accountIdHex: accountIdHex, accountLabel: "stale")
            }
            return await subscription.next()
        }
        runtime.accountRecoveryStatusHandler = { callIndex in
            if callIndex == 2 {
                await secondReadGate.passIfArmed()
                return AccountRecoveryStatusFfi(
                    catchingUpGroupIdsHex: ["restarted-group"],
                    inboxCatchingUp: false,
                    notices: []
                )
            }
            return AccountRecoveryStatusFfi(
                catchingUpGroupIdsHex: [],
                inboxCatchingUp: false,
                notices: []
            )
        }
        let model = makeModel(runtime)

        model.start()
        defer { model.stop() }
        await firstNextEventGate.waitUntilReached()
        #expect(runtime.accountRecoveryStatusCallCount == 1)

        model.stop()
        model.start()
        await secondReadGate.waitUntilReached()

        // Let the cancelled observer's `nextEvent` return `.recoveryStatusChanged` while generation
        // 1's read is in flight. Without cancellation/generation guards in `observe` and `refresh`,
        // it would set `readRequested = true` and trigger an unsolicited third read after call 2.
        firstNextEventGate.release()
        await Task.yield()
        await Task.yield()

        secondReadGate.release()
        await Self.waitUntil { model.catchingUpGroupIds == ["restarted-group"] }
        await Task.yield()

        #expect(runtime.accountRecoveryStatusCallCount == 2)
    }
}

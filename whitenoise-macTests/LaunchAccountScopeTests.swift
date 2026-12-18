import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// The restored account has to get its scope as soon as launch shows its chats. The shell used to
/// activate it only once `bootstrap()` returned, and bootstrap waits for every profile's relay
/// refresh after going `.ready`: the chats were listed, but none would open until an account switch
/// installed a scope.
@MainActor
struct LaunchAccountScopeTests: WorkspaceTestSupport {
    @Test func launchGoesReadyBeforeTheProfileRefreshAnswers() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        // A relay that never answers within the test.
        runtime.profileRefreshDelaysByAccountId[account.accountIdHex] = 30_000_000_000
        let state = WorkspaceState(clientFactory: { runtime })

        let bootstrapReturned = LaunchFlag()
        let launch = Task { @MainActor in
            await state.bootstrap()
            bootstrapReturned.isSet = true
        }
        defer { launch.cancel() }

        let wentReady = await waitFor(attempts: 300) { state.phase == .ready }
        #expect(wentReady)
        let refreshStarted = await waitFor(attempts: 300) {
            runtime.refreshedProfileIds.contains(account.accountIdHex)
        }
        #expect(refreshStarted)
        // The shell cannot wait for `bootstrap()` to activate the account: it is still waiting.
        #expect(!bootstrapReturned.isSet)

        let session = SessionState()
        #expect(session.needsScope(forAccountId: state.activeAccount?.id))

        launch.cancel()
        await launch.value
    }

    @Test func needsScopeOnlyForAnAccountWithoutOne() async throws {
        let session = SessionState()
        let runtime = FakeMarmotRuntime(accounts: [])
        let first = AccountItem.samples[0]
        let second = AccountItem.samples[1]

        #expect(!session.needsScope(forAccountId: nil))
        #expect(session.needsScope(forAccountId: first.id))

        await session.activate(account: first, runtime: runtime, connectivityAvailable: true)
        #expect(!session.needsScope(forAccountId: first.id))
        #expect(session.needsScope(forAccountId: second.id))

        await session.deactivate()
        #expect(session.needsScope(forAccountId: first.id))
    }
}

@MainActor
private final class LaunchFlag {
    var isSet = false
}

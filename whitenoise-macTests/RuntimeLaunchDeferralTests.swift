//
//  RuntimeLaunchDeferralTests.swift
//  whitenoise-macTests
//
//  On an empty root, launch and "Delete All Local Data" leave onboarding without a Marmot
//  runtime until the user signs in or signs up: opening one fixes the network policy for
//  the whole process, and nothing may connect before the route is chosen.
//

import Foundation
import MarmotKit
import Synchronization
import Testing

@testable import whitenoise_mac

/// Counts runtimes built and hands out the same fake each time.
@MainActor
private final class RuntimeFactoryProbe {
    let runtime: FakeMarmotRuntime
    private(set) var built = 0

    init(accounts: [AccountSummaryFfi] = []) {
        runtime = FakeMarmotRuntime(accounts: accounts)
    }

    func make() -> any MarmotRuntime {
        built += 1
        return runtime
    }
}

/// A launch gate a test flips, as a deletion empties the root.
private final class RootContents: Sendable {
    let holdsData: Mutex<Bool>

    init(holdsData: Bool) {
        self.holdsData = Mutex(holdsData)
    }

    var gate: RuntimeLaunchGate {
        RuntimeLaunchGate { [self] in holdsData.withLock { $0 } }
    }
}

@MainActor
struct RuntimeLaunchDeferralTests {
    private let account = AccountSummaryFfi(
        label: "Desktop Account",
        accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    @Test func anEmptyRootLaunchesIntoOnboardingWithoutARuntime() async {
        let factory = RuntimeFactoryProbe()
        let state = WorkspaceState(clientFactory: { factory.make() }, runtimeLaunchGate: RuntimeLaunchGate { false })

        await state.bootstrap()
        // The connectivity notice probes relays; with no route chosen it waits.
        state.startConnectivityMonitoring()

        #expect(state.phase == .onboarding)
        #expect(state.client == nil)
        #expect(state.launchRoute.deferredUntilSignIn)
        #expect(factory.built == 0)
        #expect(state.connectivityMonitorTask == nil)
    }

    @Test func signingInOpensTheDeferredRuntimeOnceWithItsStores() async {
        let factory = RuntimeFactoryProbe()
        let state = WorkspaceState(clientFactory: { factory.make() }, runtimeLaunchGate: RuntimeLaunchGate { false })
        await state.bootstrap()
        state.startConnectivityMonitoring()

        let first = await state.clientForAuthentication()
        let second = await state.clientForAuthentication()

        #expect(first != nil && second != nil)
        #expect(factory.built == 1)
        #expect(!state.launchRoute.deferredUntilSignIn)
        // The stores a launch with data sets up exist on this path too.
        #expect(state.hiddenMessageStore != nil)
        #expect(state.pinnedChatStore != nil)
        #expect(state.contactNicknameStore != nil)
        #expect(state.directPeerMemoryStore != nil)
        // Monitoring asked for earlier starts with the runtime.
        #expect(state.connectivityMonitorTask != nil)
        state.connectivityMonitorTask?.cancel()
    }

    @Test func aRootWithDataStillOpensAtLaunch() async {
        let factory = RuntimeFactoryProbe(accounts: [account])
        let state = WorkspaceState(clientFactory: { factory.make() }, runtimeLaunchGate: RuntimeLaunchGate { true })

        await state.bootstrap()

        #expect(factory.built == 1)
        #expect(state.client != nil)
        #expect(!state.launchRoute.deferredUntilSignIn)
    }

    @Test func deletingAllDataWaitsForSignInBeforeTheNextRuntime() async {
        let factory = RuntimeFactoryProbe(accounts: [account])
        let root = RootContents(holdsData: true)
        let state = WorkspaceState(clientFactory: { factory.make() }, runtimeLaunchGate: root.gate)
        await state.bootstrap()
        #expect(factory.built == 1)

        root.holdsData.withLock { $0 = false }
        await state.deleteAllData()

        #expect(state.phase == .onboarding)
        #expect(state.client == nil)
        #expect(state.launchRoute.deferredUntilSignIn)
        #expect(factory.built == 1)

        _ = await state.clientForAuthentication()
        #expect(factory.built == 2)
    }

    @Test(arguments: [
        ([String](), false),
        ([RuntimeLaunchGate.runtimeLockName], false),
        ([RuntimeLaunchGate.runtimeLockName, ".DS_Store"], false),
        ([RuntimeLaunchGate.runtimeLockName, "shared.sqlite3"], true),
        (["accounts"], true),
    ])
    func aRootHoldsDataWhenAnythingButTheLockOrFinderMetadataIsThere(entries: [String], holdsData: Bool) {
        #expect(RuntimeLaunchGate.holdsData(entryNames: entries) == holdsData)
    }

    @Test func aMissingRootHoldsNothing() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(!RuntimeLaunchGate.holdsData(contentsOf: missing))
    }
}

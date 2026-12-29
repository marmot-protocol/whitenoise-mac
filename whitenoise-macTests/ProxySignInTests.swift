//
//  ProxySignInTests.swift
//  whitenoise-macTests
//
//  The proxy choice made on Welcome is saved once, when Sign In or Sign Up leaves Welcome, before
//  the first runtime opens; a save that can't take effect in this process keeps the runtime closed
//  and Welcome in place. A launch that fails
//  on the saved proxy setting offers to replace it and starts again.
//

import Foundation
import MarmotKit
import Synchronization
import Testing

@testable import whitenoise_mac

@MainActor
private final class CountingFactory {
    let runtime = FakeMarmotRuntime(accounts: [])
    private(set) var built = 0
    var failure: Error?

    func make() throws -> any MarmotRuntime {
        built += 1
        if let failure { throw failure }
        return runtime
    }
}

@MainActor
struct ProxySignInTests {

    private func deferredWorkspace(
        _ scripted: ScriptedPolicyCalls,
        factory: CountingFactory
    ) async -> WorkspaceState {
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { false },
            networkSettings: .test(calls: scripted.calls)
        )
        await state.bootstrap()
        return state
    }

    @Test func signInSavesOffOnceBeforeTheRuntimeOpens() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)

        #expect(await state.clientForAuthentication() != nil)
        #expect(await state.clientForAuthentication() != nil)

        #expect(scripted.saved.withLock { $0.map(\.mode) } == [.off])
        #expect(factory.built == 1)
    }

    @Test func signInSavesTheChoiceKeptOnWelcome() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)
        let model = ProxySettingsModel.forWorkspace(state)
        await model.load()
        model.setKind(.tor)
        model.setEndpoint("192.168.1.20:9050")
        #expect(await model.save())
        // Kept in memory on Welcome: nothing reaches MDK until sign-in.
        #expect(scripted.saved.withLock { $0.isEmpty })

        #expect(await state.clientForAuthentication() != nil)

        let saved = try #require(scripted.saved.withLock { $0.first })
        #expect(saved.mode == .required && saved.torEgress && saved.proxyEndpoint == "192.168.1.20:9050")
        #expect(scripted.saved.withLock { $0.count } == 1)
    }

    @Test func aSaveForTheNextLaunchKeepsTheRuntimeClosed() async {
        let scripted = ScriptedPolicyCalls([.success(.savedForRestart)])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)

        #expect(await state.clientForAuthentication() == nil)

        #expect(factory.built == 0)
        #expect(state.launchRoute.settings.restartPending)
        #expect(state.lastError == L10n.string("Close and reopen White Noise to use the new proxy setting."))
        // A second attempt doesn't save again or open anything.
        #expect(await state.clientForAuthentication() == nil)
        #expect(scripted.saved.withLock { $0.count } == 1)
        #expect(factory.built == 0)
    }

    @Test func aFailedSaveKeepsTheRuntimeClosed() async {
        let scripted = ScriptedPolicyCalls([
            .failure(.NetworkPolicyUnavailable(details: "a client or a reset holds this root"))
        ])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)

        #expect(await state.clientForAuthentication() == nil)

        #expect(factory.built == 0)
        #expect(state.client == nil)
        #expect(state.lastError != nil)
    }

    @Test func aSavedProxyThatFailsStartupCanBeReplaced() async {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let factory = CountingFactory()
        factory.failure = MarmotKitError.NetworkPolicyUnavailable(details: "the saved proxy login can't be opened")
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { true },
            networkSettings: .test(calls: scripted.calls)
        )

        await state.bootstrap()

        guard case .failed = state.phase else {
            Issue.record("expected the failure screen, got \(state.phase)")
            return
        }
        #expect(state.launchRoute.startupFailure != nil)
        #expect(!state.launchRoute.startupNeedsRestart)
        #expect(ProxySettingsModel.canEdit(in: state))

        factory.failure = nil
        await state.retryBootstrap()

        #expect(state.client != nil)
        #expect(state.launchRoute.startupFailure == nil)
    }

    @Test func aFailureAfterTheRuntimeOpenedOffersNoRetry() async {
        let factory = CountingFactory()
        factory.runtime.listAccountsError = MarmotKitError.Runtime(details: "storage busy")
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { true },
            networkSettings: .test()
        )

        await state.bootstrap()
        guard case .failed = state.phase else {
            Issue.record("expected the failure screen, got \(state.phase)")
            return
        }
        #expect(state.client != nil)
        #expect(!state.canRetryBootstrap)

        // Retrying would set `.bootstrapping` and stall there: `bootstrap()` needs no client.
        await state.retryBootstrap()

        guard case .failed = state.phase else {
            Issue.record("expected the failure screen to stay, got \(state.phase)")
            return
        }
        #expect(factory.built == 1)
    }

    @Test func aProcessRoutedByAnotherPolicyOnlyOffersARestart() async {
        let factory = CountingFactory()
        factory.failure = MarmotKitError.NetworkPolicyUnavailable(
            details: "this process uses another policy; restart to open this root")
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { true },
            networkSettings: .test()
        )

        await state.bootstrap()

        #expect(state.launchRoute.startupNeedsRestart)
        #expect(state.launchRoute.startupFailure == nil)
    }

    @Test func signUpOnWelcomeSavesAndOpensTheRuntimeBeforeItsPane() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)
        let model = ProxySettingsModel.forWorkspace(state)
        await model.load()
        model.setKind(.tor)
        model.setEndpoint("192.168.1.20:9050")
        #expect(await model.save())
        #expect(WelcomeExit.opensRuntime(in: state))

        #expect(await WelcomeExit.leave(for: .signUp, in: state))

        // The pane opens on the chosen route, so its web image search has one to use.
        #expect(state.authenticationMode == .signUp)
        #expect(factory.built == 1)
        #expect(!state.launchRoute.deferredUntilSignIn)
        let saved = try #require(scripted.saved.withLock { $0.first })
        #expect(saved.mode == .required && saved.torEgress)
        // Creating the identity later neither saves again nor opens a second runtime.
        #expect(await state.clientForAuthentication() != nil)
        #expect(scripted.saved.withLock { $0.count } == 1)
        #expect(factory.built == 1)
    }

    @Test func signInOnWelcomeThatCanOnlyApplyAfterARestartStaysOnWelcome() async {
        let scripted = ScriptedPolicyCalls([.success(.savedForRestart)])
        let factory = CountingFactory()
        let state = await deferredWorkspace(scripted, factory: factory)

        #expect(await !WelcomeExit.leave(for: .signIn, in: state))

        #expect(state.authenticationMode == .landing)
        #expect(factory.built == 0)
        #expect(state.lastError == L10n.string("Close and reopen White Noise to use the new proxy setting."))
    }

    @Test func addProfileOnWelcomeOpensItsPaneAtOnce() async {
        let scripted = ScriptedPolicyCalls([])
        let factory = CountingFactory()
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { true },
            networkSettings: .test(calls: scripted.calls)
        )
        await state.bootstrap()

        #expect(!WelcomeExit.opensRuntime(in: state))
        WelcomeExit.enter(.signUp, in: state)

        #expect(state.authenticationMode == .signUp)
        #expect(scripted.saved.withLock { $0.isEmpty })
        #expect(factory.built == 1)
    }

    @Test func addProfileStartsWithoutSavingAPolicy() async {
        let scripted = ScriptedPolicyCalls([])
        let factory = CountingFactory()
        let state = WorkspaceState(
            clientFactory: { try factory.make() },
            runtimeLaunchGate: RuntimeLaunchGate { true },
            networkSettings: .test(calls: scripted.calls)
        )
        await state.bootstrap()

        #expect(await state.clientForAuthentication() != nil)
        #expect(scripted.saved.withLock { $0.isEmpty })
        #expect(factory.built == 1)
    }
}

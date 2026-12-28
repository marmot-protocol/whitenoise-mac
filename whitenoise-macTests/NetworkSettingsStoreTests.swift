import Foundation
import Synchronization
import Testing

@testable import MarmotKit
@testable import whitenoise_mac

@MainActor
struct NetworkSettingsStoreTests {
    private let root = NetworkPolicyTarget.root(path: "/unused")
    private let tor = NetworkChoice(kind: .tor, endpoint: "192.168.1.20:9050")

    @Test func restartPendingFollowsTheNewestSave() async throws {
        let scripted = ScriptedPolicyCalls([.success(.savedForRestart), .success(.installed)])
        let store = NetworkSettingsStore.test(calls: scripted.calls)

        _ = try await store.save(tor, on: root).get()
        #expect(store.restartPending)

        // Going back to the route in use needs no restart.
        _ = try await store.save(.direct, on: root).get()
        #expect(!store.restartPending)
    }

    @Test func failedSaveKeepsTheEarlierState() async throws {
        let scripted = ScriptedPolicyCalls([
            .success(.savedForRestart),
            .failure(.NetworkPolicyUnavailable(details: "a client is open on this root; use it")),
        ])
        let store = NetworkSettingsStore.test(calls: scripted.calls)
        _ = try await store.save(tor, on: root).get()

        let result = await store.save(.direct, on: root)

        #expect(result == .failure(.busy))
        #expect(store.restartPending)
    }

    @Test func invalidChoiceNeverReachesMDK() async {
        let scripted = ScriptedPolicyCalls([])
        let store = NetworkSettingsStore.test(calls: scripted.calls)

        let result = await store.save(NetworkChoice(kind: .tor, endpoint: "tor.lan:9050"), on: root)

        #expect(result == .failure(.invalid))
        #expect(scripted.saved.withLock { $0.isEmpty })
        #expect(!store.hasSavedThisLaunch)
    }

    @Test func welcomeExitSavesOffOnceWhenNothingWasChosen() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let store = NetworkSettingsStore.test(calls: scripted.calls)

        #expect(try await store.commitForWelcomeExit(on: root).get() == .installed)
        #expect(try await store.commitForWelcomeExit(on: root).get() == .installed)

        let saved = scripted.saved.withLock { $0 }
        #expect(saved.map(\.mode) == [.off])
    }

    @Test func welcomeExitKeepsTheChoiceSavedOnWelcome() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let store = NetworkSettingsStore.test(calls: scripted.calls)
        _ = try await store.save(tor, on: root).get()

        #expect(try await store.commitForWelcomeExit(on: root).get() == .installed)
        #expect(scripted.saved.withLock { $0.count } == 1)
    }

    @Test func welcomeExitAfterEraseKeepsTheRouteAlreadyInUse() async throws {
        let live = NetworkStatusFfi(
            mode: .required, proxyEndpoint: "192.168.1.20:9050", authenticated: false, torEgress: true)
        let scripted = ScriptedPolicyCalls([.success(.installed)], live: live)
        let store = NetworkSettingsStore.test(calls: scripted.calls)

        #expect(try await store.commitForWelcomeExit(on: root).get() == .installed)
        let saved = try #require(scripted.saved.withLock { $0.first })
        #expect(saved.mode == .required && saved.torEgress && saved.proxyEndpoint == "192.168.1.20:9050")
    }

    @Test func welcomeExitAfterEraseWithALoginAsksForTheLogin() async {
        let live = NetworkStatusFfi(
            mode: .required, proxyEndpoint: "192.168.1.20:9050", authenticated: true, torEgress: true)
        let scripted = ScriptedPolicyCalls([], live: live)
        let store = NetworkSettingsStore.test(calls: scripted.calls)

        #expect(await store.commitForWelcomeExit(on: root) == .failure(.loginNeeded))
        // Nothing was saved, so nothing waits for a restart.
        #expect(!store.restartPending)
        #expect(scripted.saved.withLock { $0.isEmpty })
    }

    @Test func eraseDropsAChoiceKeptForTheWelcomeExit() async throws {
        let scripted = ScriptedPolicyCalls([.success(.installed)])
        let store = NetworkSettingsStore.test(calls: scripted.calls)
        store.keepForWelcomeExit(tor)

        store.forgetSavesAfterErasure()

        #expect(store.welcomeDraft == nil)
        _ = try await store.commitForWelcomeExit(on: root).get()
        #expect(scripted.saved.withLock { $0.map(\.mode) } == [.off])
    }

    @Test func eraseMakesTheWelcomeExitSaveTheRouteInUseAgain() async throws {
        let live = NetworkStatusFfi(
            mode: .required, proxyEndpoint: "192.168.1.20:9050", authenticated: false, torEgress: true)
        let scripted = ScriptedPolicyCalls([.success(.savedForRestart), .success(.installed)], live: live)
        let store = NetworkSettingsStore.test(calls: scripted.calls)
        _ = try await store.save(.direct, on: root).get()
        #expect(store.restartPending)

        // The erase removed what was saved; the process still routes by Tor.
        store.forgetSavesAfterErasure()

        #expect(!store.restartPending)
        #expect(try await store.commitForWelcomeExit(on: root).get() == .installed)
        let saved = scripted.saved.withLock { $0 }
        #expect(saved.map(\.mode) == [.off, .required])
        #expect(store.savedKind == .tor)
    }

    @Test func aReadThatStartedBeforeASaveNeverReplacesIt() async throws {
        let held = HeldCall()
        var calls = NetworkPolicyCalls.unanswered
        // Nothing saved, nothing installed: alone, this read would say Off.
        calls.savedOnRoot = { _ in
            await held.wait()
            return nil
        }
        let store = NetworkSettingsStore.test(calls: calls)

        let refresh = Task { await store.refreshSavedKind(on: root) }
        while !held.started { await Task.yield() }
        _ = try await store.save(tor, on: root).get()
        held.release()
        await refresh.value

        #expect(store.savedKind == .tor)
    }

    @Test func aChoiceMadeWhileTheWelcomeExitSavesIsSavedToo() async throws {
        let held = HeldCall()
        let saves = Mutex<[NetworkPolicyFfi]>([])
        var calls = NetworkPolicyCalls.unanswered
        calls.saveOnRoot = { policy, _ in
            let isFirst = saves.withLock {
                $0.append(policy)
                return $0.count == 1
            }
            if isFirst {
                await held.wait()
                return .installed
            }
            // The process already routes by the first save.
            return .savedForRestart
        }
        let store = NetworkSettingsStore.test(calls: calls)
        store.keepForWelcomeExit(tor)

        let exit = Task { await store.commitForWelcomeExit(on: root) }
        while !held.started { await Task.yield() }
        store.keepForWelcomeExit(.direct)
        held.release()
        let result = try await exit.value.get()

        #expect(saves.withLock { $0 }.map(\.mode) == [.required, .off])
        #expect(result == .savedForRestart)
        #expect(store.restartPending)
        #expect(store.welcomeDraft == nil)
        #expect(store.savedKind == .direct)
    }

    @Test func entryKindShowsTheRouteInUseWhileNothingIsSaved() async {
        let live = NetworkStatusFfi(
            mode: .required, proxyEndpoint: "192.168.1.20:9050", authenticated: false, torEgress: false)
        let store = NetworkSettingsStore.test(calls: ScriptedPolicyCalls([], live: live).calls)

        await store.refreshSavedKind(on: root)

        #expect(store.savedKind == .socks5)
    }

    @Test func entryKindKeepsWhatItKnewWhenTheSavedPolicyCantBeRead() async throws {
        let scripted = ScriptedPolicyCalls(
            [.success(.installed)], saved: .failure(.NetworkPolicyUnavailable(details: "a client is open on this root"))
        )
        let store = NetworkSettingsStore.test(calls: scripted.calls)
        _ = try await store.save(tor, on: root).get()

        await store.refreshSavedKind(on: root)

        #expect(store.savedKind == .tor)
    }

    @Test(arguments: [
        (
            MarmotKitError.NetworkPolicyUnavailable(details: "stored credential does not open"),
            NetworkPolicyFailure?.some(.unavailable)
        ),
        (.InvalidNetworkPolicy(details: "endpoint"), .invalid),
        (.NetworkPolicyUnavailable(details: "a client is open on this root; use it"), nil),
        (.NetworkPolicyUnavailable(details: "a client or a reset holds this root"), nil),
        (
            .NetworkPolicyUnavailable(
                details: "this process routes by a different network policy; restart to open this root"), nil
        ),
        (.StorageClosed(details: "app storage is closed"), nil),
    ])
    func onlyAPolicyProblemStopsStartupAtTheProxy(error: MarmotKitError, expected: NetworkPolicyFailure?) {
        #expect(NetworkPolicyFailure(startupError: error) == expected)
    }

    @Test(arguments: [
        (
            MarmotKitError.NetworkPolicyUnavailable(
                details: "a client is open on this root; use it so closing it waits"), NetworkPolicyFailure.busy
        ),
        (
            .NetworkPolicyUnavailable(details: "the network policy key is missing from the keyring; reset this root"),
            .loginKeyLost
        ),
        (.NetworkPolicyUnavailable(details: "stored credential does not open"), .unavailable),
        (.StorageClosed(details: "app storage is closed"), .busy),
        (.InvalidNetworkPolicy(details: "endpoint"), .invalid),
    ])
    func failuresAreSortedForTheirWording(error: MarmotKitError, expected: NetworkPolicyFailure) {
        #expect(NetworkPolicyFailure(error) == expected)
    }
}

/// Holds one call until the test lets it finish.
private final class HeldCall: Sendable {
    private let state = Mutex<(started: Bool, continuation: CheckedContinuation<Void, Never>?)>((false, nil))

    var started: Bool { state.withLock { $0.started } }

    func wait() async {
        await withCheckedContinuation { continuation in
            state.withLock {
                $0.continuation = continuation
                $0.started = true
            }
        }
    }

    func release() {
        let continuation = state.withLock { held in
            defer { held.continuation = nil }
            return held.continuation
        }
        continuation?.resume()
    }
}

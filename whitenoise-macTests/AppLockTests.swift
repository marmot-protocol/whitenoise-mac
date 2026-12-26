//
//  AppLockTests.swift
//  whitenoise-macTests
//
//  Deterministic unit, lifecycle, routing, and hosted-window coverage for macOS App Lock (#1327).
//  Uses an injectable `DeviceOwnerAuthenticating` double and monotonic clock so tests never invoke
//  physical Touch ID / LocalAuthentication prompts.
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

private nonisolated final class ScriptedDeviceOwnerAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let state:
        OSAllocatedUnfairLock<
            (
                availability: DeviceOwnerAuthenticationAvailability,
                results: [DeviceOwnerAuthenticationResult],
                fallbackResult: DeviceOwnerAuthenticationResult,
                requestedReasons: [String]
            )
        >

    init(
        availability: DeviceOwnerAuthenticationAvailability = .available,
        results: [DeviceOwnerAuthenticationResult] = [],
        fallbackResult: DeviceOwnerAuthenticationResult = .authenticated
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: (availability, results, fallbackResult, [])
        )
    }

    var requestedReasons: [String] {
        state.withLock { $0.requestedReasons }
    }

    func setAvailability(_ availability: DeviceOwnerAuthenticationAvailability) {
        state.withLock { $0.availability = availability }
    }

    func enqueue(_ result: DeviceOwnerAuthenticationResult) {
        state.withLock { $0.results.append(result) }
    }

    func canAuthenticate() -> DeviceOwnerAuthenticationAvailability {
        state.withLock { $0.availability }
    }

    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
        state.withLock { s in
            s.requestedReasons.append(localizedReason)
            if !s.results.isEmpty {
                return s.results.removeFirst()
            }
            return s.fallbackResult
        }
    }
}

private nonisolated final class GatedDeviceOwnerAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    let gate: AsyncFfiGate

    init(gate: AsyncFfiGate) {
        self.gate = gate
    }

    func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
        await gate.passIfArmed()
        return .authenticated
    }
}

@MainActor
struct AppLockTests: WorkspaceTestSupport {
    private static func makeAccount(
        label: String = "Desktop Account",
        hexChar: Character = "a"
    ) -> AccountSummaryFfi {
        AccountSummaryFfi(
            label: label,
            accountIdHex: String(repeating: String(hexChar), count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
    }

    private static func makeNamedGroup(groupIdHex: String, name: String) -> AppGroupRecordFfi {
        var group = directGroup()
        group.groupIdHex = groupIdHex
        group.name = name
        return group
    }

    // MARK: - Preference Persistence & Enable/Disable Authentication

    @Test func preferencePersistsEnabledAndDelayAndResetsOnErase() {
        let defaults = EphemeralUserDefaults()
        let store = AppPreferencesStore(defaults: defaults)
        #expect(!store.appLock.isEnabled)
        #expect(store.appLock.delay == .fiveMinutes)

        // Explicit user preferences (including .immediately) persist across reloads.
        store.appLock.setEnabled(true)
        store.appLock.setDelay(.immediately)

        let reloadedImmediate = AppPreferencesStore(defaults: defaults)
        #expect(reloadedImmediate.appLock.isEnabled)
        #expect(reloadedImmediate.appLock.delay == .immediately)

        reloadedImmediate.appLock.setDelay(.fifteenMinutes)
        let reloadedFifteen = AppPreferencesStore(defaults: defaults)
        #expect(reloadedFifteen.appLock.delay == .fifteenMinutes)

        reloadedFifteen.resetFeaturePreferences()
        #expect(!reloadedFifteen.appLock.isEnabled)
        #expect(reloadedFifteen.appLock.delay == .fiveMinutes)
    }

    @Test func defaultFiveMinutePolicyRespectsGraceWhilePreservingManualSleepAndColdLaunchLocks() async {
        var now: TimeInterval = 500
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        #expect(pref.delay == .fiveMinutes)
        pref.setEnabled(true)

        // Cold launch still starts locked immediately even with the 5-minute background default.
        let coldLaunchController = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(fallbackResult: .authenticated),
            startsLockedIfEnabled: true,
            monotonicNow: { now }
        )
        #expect(coldLaunchController.isLocked)
        #expect(await coldLaunchController.unlock() == true)
        #expect(!coldLaunchController.isLocked)

        // Switching away for less than 5 minutes stays unlocked.
        coldLaunchController.handleAppDidResignActive()
        #expect(!coldLaunchController.isLocked)
        now += 299
        coldLaunchController.handleAppDidBecomeActive()
        #expect(!coldLaunchController.isLocked)

        // Switching away for 5 minutes or longer relocks on return.
        coldLaunchController.handleAppDidResignActive()
        now += 300
        coldLaunchController.handleAppDidBecomeActive()
        #expect(coldLaunchController.isLocked)
        #expect(await coldLaunchController.unlock() == true)

        // Manual lock and sleep / screen lock still lock immediately under the 5-minute default.
        coldLaunchController.lockNow()
        #expect(coldLaunchController.isLocked)
        #expect(await coldLaunchController.unlock() == true)

        coldLaunchController.handleSystemWillSleepOrScreenLocked()
        #expect(coldLaunchController.isLocked)
    }

    @Test func enablingRequiresAvailabilityAndSuccessfulAuthentication() async {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        let auth = ScriptedDeviceOwnerAuthenticator(
            availability: .unavailable(message: "No Mac password configured")
        )
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false
        )

        #expect(await controller.enableAppLock() == false)
        #expect(!pref.isEnabled)
        #expect(controller.settingsError == "No Mac password configured")
        #expect(auth.requestedReasons.isEmpty)

        auth.setAvailability(.available)
        auth.enqueue(.cancelled)
        #expect(await controller.enableAppLock() == false)
        #expect(!pref.isEnabled)

        auth.enqueue(.failed(message: "Biometry locked out"))
        #expect(await controller.enableAppLock() == false)
        #expect(!pref.isEnabled)
        #expect(controller.settingsError == "Biometry locked out")

        auth.enqueue(.authenticated)
        #expect(await controller.enableAppLock() == true)
        #expect(pref.isEnabled)
        #expect(!controller.isLocked)
        #expect(controller.settingsError == nil)
    }

    @Test func disablingRequiresAuthenticationAndKeepsLockOnCancelOrFailure() async {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(results: [
            .cancelled, .failed(message: "Wrong password"), .authenticated,
        ])
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false
        )

        #expect(await controller.disableAppLock() == false)
        #expect(pref.isEnabled)

        #expect(await controller.disableAppLock() == false)
        #expect(pref.isEnabled)
        #expect(controller.settingsError == "Wrong password")

        #expect(await controller.disableAppLock() == true)
        #expect(!pref.isEnabled)
        #expect(controller.settingsError == nil)
    }

    // MARK: - Cold Launch, Manual Lock, Relock Policies & Lifecycle

    @Test func relaunchStartsLockedWhenEnabledAndUnlocksIfNoSignedInAccountsExist() {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)

        let controller = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(),
            startsLockedIfEnabled: true
        )
        // Cold launch starts covered before bootstrap finishes so private content never flashes.
        #expect(controller.isLocked)

        controller.reconcileSignedInAccounts([], activeAccountId: nil, phase: .bootstrapping)
        #expect(controller.isLocked)

        // When bootstrap ends with zero signed-in accounts, onboarding is unlocked.
        controller.reconcileSignedInAccounts([], activeAccountId: nil, phase: .onboarding)
        #expect(!controller.isLocked)
    }

    @Test func manualLockStaysLockedAcrossCancelAndFailureAndStopsPlayback() async {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(
            results: [.cancelled, .failed(message: "Touch ID not recognized"), .authenticated]
        )
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false
        )

        var lockHookCount = 0
        var unlockHookCount = 0
        controller.installHandlers(
            onDidLock: { lockHookCount += 1 },
            onDidUnlock: { unlockHookCount += 1 },
            onReplayDeepLink: { _ in },
            onReplayNotificationResponse: { _ in },
            onReplaySettingsOpen: { _ in }
        )

        controller.lockNow()
        #expect(controller.isLocked)
        #expect(lockHookCount == 1)

        // Cancelled authentication keeps the lock up.
        #expect(await controller.unlock() == false)
        #expect(controller.isLocked)
        #expect(controller.unlockError != nil)
        #expect(unlockHookCount == 0)

        // Failed authentication keeps the lock up with the system error.
        #expect(await controller.unlock() == false)
        #expect(controller.isLocked)
        #expect(controller.unlockError == "Touch ID not recognized")
        #expect(unlockHookCount == 0)

        // Successful authentication unlocks and invokes onDidUnlock.
        #expect(await controller.unlock() == true)
        #expect(!controller.isLocked)
        #expect(controller.unlockError == nil)
        #expect(unlockHookCount == 1)
    }

    @Test func relockPoliciesHonorImmediateTimedAndManualOnlyModes() async {
        var now: TimeInterval = 100
        let timerGate = AsyncFfiGate()
        timerGate.isEnabled = true
        defer { timerGate.release() }

        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)
        pref.setDelay(.immediately)
        let auth = ScriptedDeviceOwnerAuthenticator(fallbackResult: .authenticated)
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false,
            monotonicNow: { now },
            sleepTimer: { _ in await timerGate.passIfArmed() }
        )

        // Immediately: locks as soon as the app resigns active.
        controller.handleAppDidResignActive()
        #expect(controller.isLocked)
        #expect(await controller.unlock() == true)

        // Returning from the CoreAuthUI sheet is not a new background interval and must not relock.
        controller.handleAppDidBecomeActive()
        #expect(!controller.isLocked)

        // Timed (5 minutes): stays unlocked within grace, locks once elapsed.
        controller.updateDelay(.fiveMinutes)
        controller.handleAppDidResignActive()
        #expect(!controller.isLocked)
        now += 120
        controller.handleAppDidBecomeActive()
        #expect(!controller.isLocked)

        controller.handleAppDidResignActive()
        now += 300
        controller.handleAppDidBecomeActive()
        #expect(controller.isLocked)
        #expect(await controller.unlock() == true)

        // Timed background timer fires while still away from White Noise.
        controller.handleAppDidResignActive()
        await timerGate.waitUntilReached()
        timerGate.release()
        let lockedByTimer = await Self.waitForCondition { controller.isLocked }
        #expect(lockedByTimer)
        #expect(await controller.unlock() == true)

        // Manual only: app switch does not lock, but Mac sleep / screen lock still locks.
        controller.updateDelay(.manualOnly)
        controller.handleAppDidResignActive()
        now += 7200
        controller.handleAppDidBecomeActive()
        #expect(!controller.isLocked)

        controller.handleSystemWillSleepOrScreenLocked()
        #expect(controller.isLocked)
    }

    @Test func lifecycleObserverLocksOnAppDeactivationSleepAndSessionResign() {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)
        pref.setDelay(.manualOnly)

        let controller = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(),
            startsLockedIfEnabled: false
        )
        let appCenter = NotificationCenter()
        let workspaceCenter = NotificationCenter()
        let observer = AppLockLifecycleObserver(
            controller: controller,
            appCenter: appCenter,
            workspaceCenter: workspaceCenter,
            distributedCenter: nil
        )
        _ = observer

        workspaceCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(controller.isLocked)

        // Reset via wake check with immediate delay on app resign active.
        pref.setDelay(.immediately)
        let second = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(),
            startsLockedIfEnabled: false
        )
        let secondObserver = AppLockLifecycleObserver(
            controller: second,
            appCenter: appCenter,
            workspaceCenter: workspaceCenter,
            distributedCenter: nil
        )
        _ = secondObserver
        appCenter.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(second.isLocked)
    }

    // MARK: - Deferred Opaque Routes & Account Sign-Out Hygiene

    @Test func deepLinksNotificationsAndSettingsWaitOpaqueUntilUnlock() async throws {
        let seed = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [seed])
        let initialChat = Self.makeNamedGroup(
            groupIdHex: String(repeating: "1", count: 64),
            name: "Initial Chat"
        )
        let targetChat = Self.makeNamedGroup(
            groupIdHex: String(repeating: "2", count: 64),
            name: "Private Chat"
        )
        runtime.installGroups([initialChat, targetChat])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        workspace.selection = .chat(initialChat.groupIdHex)

        let pref = workspace.preferences.appLock
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(results: [.cancelled, .failed(message: "Failed"), .authenticated])
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: true
        )
        let settings = SettingsWindowCoordinator(workspace: workspace)
        settings.installAppLockGuard { destination in
            guard controller.isLocked else { return false }
            controller.enqueueOrOpenSettings(page: destination) { _ in }
            return true
        }
        var openedSettingsPages: [SettingsPage?] = []
        var replayedURLs: [URL] = []
        let router = NotificationResponseRouter(
            workspace: workspace,
            onOpenSettingsPage: { page in openedSettingsPages.append(page) },
            appLock: controller,
            onboarding: { nil }
        )
        controller.installHandlers(
            onDidLock: {},
            onDidUnlock: {},
            onReplayDeepLink: { url in replayedURLs.append(url) },
            onReplayNotificationResponse: { userInfo in router.route(userInfo) },
            onReplaySettingsOpen: { page in openedSettingsPages.append(page) }
        )

        let deepLink = try #require(
            URL(string: "marmot://profile/\(try runtime.npub(accountIdHex: seed.accountIdHex))")
        )
        controller.enqueueOrRouteDeepLink(deepLink) { replayedURLs.append($0) }
        router.route(["accountIdHex": seed.accountIdHex, "groupIdHex": targetChat.groupIdHex])
        settings.open(at: .privacySecurity)

        // Nothing executes while locked, including across cancelled and failed auth.
        #expect(controller.hasDeferredRoutes)
        #expect(replayedURLs.isEmpty)
        #expect(openedSettingsPages.isEmpty)
        #expect(workspace.selectedChat?.id == initialChat.groupIdHex)

        #expect(await controller.unlock() == false)
        #expect(replayedURLs.isEmpty)
        #expect(openedSettingsPages.isEmpty)
        #expect(workspace.selectedChat?.id == initialChat.groupIdHex)

        #expect(await controller.unlock() == false)
        #expect(replayedURLs.isEmpty)
        #expect(openedSettingsPages.isEmpty)
        #expect(workspace.selectedChat?.id == initialChat.groupIdHex)

        // Successful unlock replays the deferred routes once.
        #expect(await controller.unlock() == true)
        #expect(!controller.hasDeferredRoutes)
        #expect(replayedURLs == [deepLink])
        #expect(openedSettingsPages == [.privacySecurity])
        #expect(workspace.selectedChat?.id == targetChat.groupIdHex)
    }

    @Test func signOutDiscardsDeferredRoutesAndUnlocksWhenNoAccountsRemain() async throws {
        let primary = Self.makeAccount(label: "Primary", hexChar: "a")
        let secondary = Self.makeAccount(label: "Secondary", hexChar: "b")
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let pref = workspace.preferences.appLock
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(fallbackResult: .authenticated)
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: true
        )
        controller.reconcileSignedInAccounts(
            workspace.signedInAccounts,
            activeAccountId: workspace.activeAccountId,
            phase: workspace.phase
        )

        var replayedDeepLinks: [URL] = []
        var replayedNotifications: [[String: String]] = []
        var replayedSettings: [SettingsPage?] = []
        controller.installHandlers(
            onDidLock: {},
            onDidUnlock: {},
            onReplayDeepLink: { replayedDeepLinks.append($0) },
            onReplayNotificationResponse: { replayedNotifications.append($0) },
            onReplaySettingsOpen: { replayedSettings.append($0) }
        )

        let deepLink = try #require(
            URL(string: "marmot://profile/\(try runtime.npub(accountIdHex: primary.accountIdHex))")
        )
        controller.enqueueOrRouteDeepLink(deepLink) { replayedDeepLinks.append($0) }
        controller.enqueueOrRouteNotificationResponse(
            ["accountIdHex": secondary.accountIdHex, "groupIdHex": String(repeating: "2", count: 64)]
        ) { replayedNotifications.append($0) }
        controller.enqueueOrOpenSettings(page: .devices) { replayedSettings.append($0) }
        #expect(controller.hasDeferredRoutes)

        // Secondary signs out: deferred deep link, Settings open, and secondary's notification are discarded.
        let remaining = workspace.signedInAccounts.filter { $0.id == primary.label }
        controller.reconcileSignedInAccounts(remaining, activeAccountId: primary.label, phase: .ready)
        #expect(!controller.hasDeferredRoutes)
        #expect(controller.isLocked)

        // Signing out the final account clears lock state too.
        controller.reconcileSignedInAccounts([], activeAccountId: nil, phase: .onboarding)
        #expect(!controller.isLocked)
        #expect(replayedDeepLinks.isEmpty)
        #expect(replayedNotifications.isEmpty)
        #expect(replayedSettings.isEmpty)
    }

    // MARK: - Hosted Window Coverage & Settings Search

    @Test func lockingCoversBothMainWindowAndSettingsWindowUntilUnlockSucceeds() async throws {
        let seed = Self.makeAccount(label: "Desktop", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [seed])
        let chat = Self.makeNamedGroup(
            groupIdHex: String(repeating: "9", count: 64),
            name: "Secret Project Chat"
        )
        runtime.installGroup(chat)
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let session = SessionState()
        await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)

        let pref = workspace.preferences.appLock
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(results: [.cancelled, .authenticated])
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false
        )
        let settings = SettingsWindowCoordinator(workspace: workspace)
        settings.open(at: .privacySecurity, show: {})

        let mainHost = HostedViewWindow(
            ContentView(settings: settings, addProfile: AddProfileSheetModel(), appLock: controller)
                .environment(workspace)
                .environment(session),
            size: CGSize(width: 960, height: 640)
        )
        defer { mainHost.close() }

        let settingsHost = HostedViewWindow(
            SettingsWindowView(coordinator: settings, workspace: workspace, session: session, appLock: controller),
            size: MessagesLayout.settingsWindowSize
        )
        defer { settingsHost.close() }

        // Lock while both conversation window and Settings window are open.
        ConversationWindowIdentity.window = mainHost.window
        defer {
            ConversationWindowIdentity.coveredByViewer.remove(mainHost.window)
            if ConversationWindowIdentity.window === mainHost.window {
                ConversationWindowIdentity.window = nil
            }
        }
        // Focus a native NSTextView (simulating a focused composer) before locking.
        let nativeEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 32))
        mainHost.window.contentView?.addSubview(nativeEditor)
        mainHost.window.makeFirstResponder(nativeEditor)
        #expect(mainHost.window.firstResponder === nativeEditor)
        #expect(
            WorkspaceState.defaultConversationWindowVisibilityProvider(
                keyWindow: mainHost.window, conversationWindow: mainHost.window
            ) == true
        )

        controller.lockNow()

        let mainLocked = await mainHost.settleDrawing { rep in
            DrawnText.contains("White Noise is locked", in: rep) && !DrawnText.contains("Secret Project Chat", in: rep)
        }
        #expect(mainLocked != nil)
        // Focused NSTextView lost first responder and conversation window is marked covered so
        // incoming messages cannot be marked read behind the lock screen.
        #expect(mainHost.window.firstResponder !== nativeEditor)
        #expect(
            WorkspaceState.defaultConversationWindowVisibilityProvider(
                keyWindow: mainHost.window, conversationWindow: mainHost.window
            ) == false
        )
        #expect(mainHost.window.title == "Locked")

        let settingsLocked = await settingsHost.settleDrawing { rep in
            DrawnText.contains("White Noise is locked", in: rep) && !DrawnText.contains("Erase App Data", in: rep)
        }
        #expect(settingsLocked != nil)
        #expect(settingsHost.window.title == "Locked")

        // Cancelled authentication keeps both windows covered and surfaces the error.
        #expect(await controller.unlock() == false)
        let stillCovered = await mainHost.settleDrawing { rep in
            DrawnText.contains("Authentication was canceled", in: rep)
                && !DrawnText.contains("Secret Project Chat", in: rep)
        }
        #expect(stillCovered != nil)

        // Successful authentication uncovers both windows and restores conversation visibility.
        #expect(await controller.unlock() == true)
        let settingsUnlocked = await settingsHost.settleDrawing { rep in
            DrawnText.contains("App Lock", in: rep) && !DrawnText.contains("White Noise is locked", in: rep)
        }
        #expect(settingsUnlocked != nil)
        let visibilityRestored = await Self.waitForCondition {
            WorkspaceState.defaultConversationWindowVisibilityProvider(
                keyWindow: mainHost.window, conversationWindow: mainHost.window
            ) == true
        }
        #expect(visibilityRestored)
    }

    @Test func notificationReplyAndMarkReadActionsAreBlockedWhileLocked() async throws {
        let seed = Self.makeAccount(label: "Alice", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [seed])
        let chat = Self.makeNamedGroup(groupIdHex: String(repeating: "3", count: 64), name: "Locked Chat")
        runtime.installGroups([chat])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let pref = workspace.preferences.appLock
        pref.setEnabled(true)
        let controller = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(),
            startsLockedIfEnabled: true
        )
        let router = NotificationResponseRouter(
            workspace: workspace,
            appLock: controller,
            onboarding: { nil }
        )

        let userInfo: [String: String] = [
            "accountIdHex": seed.accountIdHex,
            "groupIdHex": chat.groupIdHex,
            "messageIdHex": String(repeating: "9", count: 64),
        ]
        await router.route(
            LocalNotificationResponse(
                notificationIdentifier: "notif-reply",
                action: .reply(text: "sneaky reply"),
                userInfo: userInfo
            )
        )
        await router.route(
            LocalNotificationResponse(
                notificationIdentifier: "notif-read",
                action: .markRead,
                userInfo: userInfo
            )
        )

        #expect(runtime.recordedReplySubmissions.isEmpty)
        #expect(runtime.recordedMarkReadCalls.isEmpty)
    }

    @Test func enablingWithImmediateDelayDoesNotRelockAfterAuthPromptActivation() async {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setDelay(.immediately)
        let authGate = AsyncFfiGate()
        authGate.isEnabled = true

        let controller = AppLockController(
            preference: pref,
            authenticator: GatedDeviceOwnerAuthenticator(gate: authGate),
            startsLockedIfEnabled: false
        )
        let enableTask = Task { await controller.enableAppLock() }
        await authGate.waitUntilReached()

        // CoreAuthUI sheet causes didResignActive while enableAppLock() is authenticating.
        controller.handleAppDidResignActive()
        #expect(!controller.isLocked)

        authGate.release()
        #expect(await enableTask.value == true)

        // CoreAuthUI dismissal posts didBecomeActive right after enable finishes: must stay unlocked.
        controller.handleAppDidBecomeActive()
        #expect(!controller.isLocked)
    }

    @Test func lockStopsActiveAudioPlaybackFocusAndRemovesDistributedObserverOnDeinit() async {
        let defaults = EphemeralUserDefaults()
        let pref = AppLockPreference(defaults: defaults)
        pref.setEnabled(true)
        let controller = AppLockController(
            preference: pref,
            authenticator: ScriptedDeviceOwnerAuthenticator(),
            startsLockedIfEnabled: false
        )
        let focus = MessagePlaybackFocus()
        var audioStopped = false
        let claim = focus.claim { audioStopped = true }
        controller.installHandlers(
            onDidLock: { focus.yieldAll() },
            onDidUnlock: {},
            onReplayDeepLink: { _ in },
            onReplayNotificationResponse: { _ in },
            onReplaySettingsOpen: { _ in }
        )

        controller.lockNow()
        #expect(audioStopped)
        focus.release(claim)

        // Isolated local NotificationCenter avoids broadcasting real system-wide screen-lock
        // events via `distnoted` while deterministically verifying live delivery and deinit cleanup.
        let distributed = NotificationCenter()
        let lockNotification = Notification.Name("com.apple.screenIsLocked")
        var observer: AppLockLifecycleObserver? = AppLockLifecycleObserver(
            controller: controller,
            appCenter: NotificationCenter(),
            workspaceCenter: NotificationCenter(),
            distributedCenter: distributed
        )
        #expect(await controller.unlock() == true)
        #expect(!controller.isLocked)

        // While observer is alive, screen-lock notification locks the controller asynchronously.
        distributed.post(name: lockNotification, object: nil)
        let lockedWhileAlive = await Self.waitForCondition { controller.isLocked }
        #expect(lockedWhileAlive)

        // After unlocking and tearing down the observer, posting again must not re-lock.
        #expect(await controller.unlock() == true)
        #expect(observer != nil)
        observer = nil
        distributed.post(name: lockNotification, object: nil)
        for _ in 0..<5 {
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!controller.isLocked)
    }

    @Test func lockingCoversMediaLibraryWindowAndBlocksOpenUntilUnlockSucceeds() async throws {
        let seed = Self.makeAccount(label: "Desktop", hexChar: "a")
        let runtime = FakeMarmotRuntime(accounts: [seed])
        let chat = Self.makeNamedGroup(
            groupIdHex: String(repeating: "8", count: 64),
            name: "Private Vault Chat"
        )
        runtime.installGroup(chat)
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let session = SessionState()
        await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)

        let pref = workspace.preferences.appLock
        pref.setEnabled(true)
        let auth = ScriptedDeviceOwnerAuthenticator(results: [.authenticated])
        let controller = AppLockController(
            preference: pref,
            authenticator: auth,
            startsLockedIfEnabled: false
        )
        let mediaLibrary = MediaLibraryWindowCoordinator(workspace: workspace)
        mediaLibrary.installAppLockGuard { controller.isLocked }
        var showLibraryCalls = 0
        mediaLibrary.installPresentationActions(showLibrary: { showLibraryCalls += 1 }, showMain: {})

        let libraryHost = HostedViewWindow(
            AccountMediaLibraryWindowView(
                workspace: workspace,
                session: session,
                coordinator: mediaLibrary,
                appLock: controller
            ),
            size: CGSize(width: 600, height: 460)
        )
        defer { libraryHost.close() }

        let initiallyVisible = await libraryHost.settleDrawing { rep in
            DrawnText.contains("All Chats", in: rep) && !DrawnText.contains("White Noise is locked", in: rep)
        }
        #expect(initiallyVisible != nil)

        controller.lockNow()

        // While locked, Media & Files window unmounts private content and blocks programmatic open/jump.
        let libraryLocked = await libraryHost.settleDrawing { rep in
            DrawnText.contains("White Noise is locked", in: rep) && !DrawnText.contains("Private Vault Chat", in: rep)
        }
        #expect(libraryLocked != nil)
        #expect(libraryHost.window.title == "Locked")

        mediaLibrary.open()
        #expect(showLibraryCalls == 0)
        workspace.lastError = nil
        #expect(mediaLibrary.openAttachmentSource(groupIdHex: chat.groupIdHex, messageIdHex: "m1") == nil)
        #expect(workspace.lastError == nil)

        // Unlocking restores the Media & Files window and re-enables opening it.
        #expect(await controller.unlock() == true)
        let libraryUnlocked = await libraryHost.settleDrawing { rep in
            DrawnText.contains("All Chats", in: rep) && !DrawnText.contains("White Noise is locked", in: rep)
        }
        #expect(libraryUnlocked != nil)
        mediaLibrary.open()
        #expect(showLibraryCalls == 1)
    }

    @Test func settingsSearchFindsAppLockInPrivacyAndSecurity() {
        let context = SettingsSearchContext(
            devicesAvailable: true,
            developerModeEnabled: false,
            localSigning: true,
            dictationSupported: true
        )
        let touchIDMatches = SettingsSearchIndex.results(
            for: "Touch ID",
            context: context,
            locale: Locale(identifier: "en")
        )
        #expect(touchIDMatches.contains { $0.entry.target == .appLock && $0.entry.page == .privacySecurity })

        let lockMatches = SettingsSearchIndex.results(
            for: "app lock",
            context: context,
            locale: Locale(identifier: "en")
        )
        #expect(lockMatches.contains { $0.entry.target == .appLock && $0.entry.page == .privacySecurity })
    }

    @Test func appLockSettingsCopyClarifiesInterfaceLockAndMacAccountPassword() async {
        let controller = AppLockController.makeUnlockedPreview(isEnabled: false)
        #expect(controller.preference.delay == .fiveMinutes)
        let host = HostedViewWindow(
            Form {
                AppLockSettingsSection(controller: controller)
            }
            .formStyle(.grouped)
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: 560, height: 260),
            size: CGSize(width: 560, height: 260)
        )
        defer { host.close() }

        let rendered = await host.settleDrawing { rep in
            DrawnText.contains("app interface", in: rep)
                && DrawnText.contains("Mac account password", in: rep)
        }
        #expect(rendered != nil)
    }

    private static func waitForCondition(
        timeout: Duration = .seconds(5),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

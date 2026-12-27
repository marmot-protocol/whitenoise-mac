//
//  AppLockController.swift
//  whitenoise-mac
//
//  Per-launch session owner for optional macOS application lock (#1327).
//
//  Keeps all private windows, sheets, Settings, deep links, and notification responses
//  gated behind macOS Touch ID or account-password authentication (`DeviceOwnerAuthenticating`).
//  Pending navigation routes remain opaque while locked and are discarded on sign-out.
//

import AppKit
import Combine
import Foundation
import Observation

/// Per-launch controller owning app-lock visibility, authentication state, relock timing,
/// and opaque deferred navigation routes while White Noise is locked.
@MainActor
@Observable
final class AppLockController: AppLockPresenting {
    /// Opaque deferred actions captured while White Noise is locked and replayed once
    /// authentication succeeds (or discarded on sign-out / account removal).
    enum DeferredSettingsRequest: Equatable {
        case open(SettingsPage?)
    }

    let preference: AppLockPreference

    /// True whenever open windows and sheets must be obscured behind the lock screen.
    /// Initialized from `preference.isEnabled` so cold launch never flashes private chats
    /// before bootstrap completes or authentication succeeds.
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    private(set) var isTogglingSetting = false
    private(set) var unlockError: String?
    private(set) var settingsError: String?
    private(set) var hasSignedInAccounts: Bool

    /// Whether any protected navigation (deep link, notification click, or Settings request)
    /// is waiting for unlock. The payload itself stays private to the controller so the lock
    /// screen never displays account, chat, sender, or URL information.
    var hasDeferredRoutes: Bool {
        deferredDeepLink != nil || deferredNotificationResponse != nil || deferredSettings != nil
    }

    /// True when the user can lock White Noise right now (menu command or Settings button).
    var canLockManually: Bool {
        preference.isEnabled && hasSignedInAccounts && !isLocked
    }

    @ObservationIgnored private let authenticator: any DeviceOwnerAuthenticating
    @ObservationIgnored private let monotonicNow: @MainActor () -> TimeInterval
    @ObservationIgnored private let sleepTimer: @MainActor (TimeInterval) async -> Void
    @ObservationIgnored private var onDidLock: (@MainActor () -> Void)?
    @ObservationIgnored private var onDidUnlock: (@MainActor () -> Void)?
    @ObservationIgnored private var onReplayDeepLink: (@MainActor (URL) -> Void)?
    @ObservationIgnored private var onReplayNotificationResponse: (@MainActor ([String: String]) -> Void)?
    @ObservationIgnored private var onReplaySettingsOpen: (@MainActor (SettingsPage?) -> Void)?

    @ObservationIgnored private var deactivatedAt: TimeInterval?
    @ObservationIgnored private var pendingRelockTask: Task<Void, Never>?
    @ObservationIgnored private var knownSignedInAccountIDs: Set<String> = []
    @ObservationIgnored private var knownSignedInAccountHexes: Set<String> = []
    @ObservationIgnored private var lastActiveAccountID: String?

    @ObservationIgnored private var deferredDeepLink: URL?
    @ObservationIgnored private var deferredNotificationResponse: [String: String]?
    @ObservationIgnored private var deferredSettings: DeferredSettingsRequest?

    init(
        preference: AppLockPreference,
        authenticator: any DeviceOwnerAuthenticating = LocalAuthenticationDeviceOwnerAuthenticator(),
        startsLockedIfEnabled: Bool = true,
        hasSignedInAccounts: Bool = true,
        monotonicNow: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleepTimer: @escaping @MainActor (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.preference = preference
        self.authenticator = authenticator
        self.hasSignedInAccounts = hasSignedInAccounts
        self.monotonicNow = monotonicNow
        self.sleepTimer = sleepTimer
        self.isLocked = startsLockedIfEnabled && preference.isEnabled && hasSignedInAccounts
    }

    static func makeUnlockedPreview(
        isEnabled: Bool = false,
        delay: AppLockDelay = .fiveMinutes,
        isLocked: Bool = false,
        unlockError: String? = nil,
        settingsError: String? = nil
    ) -> AppLockController {
        let preference = AppLockPreference(defaults: EphemeralUserDefaults())
        preference.setEnabled(isEnabled)
        preference.setDelay(delay)
        let controller = AppLockController(
            preference: preference,
            startsLockedIfEnabled: isLocked
        )
        controller.unlockError = unlockError
        controller.settingsError = settingsError
        return controller
    }

    /// Installs shell-owned side effects executed on lock/unlock transitions and deferred replay.
    func installHandlers(
        onDidLock: @escaping @MainActor () -> Void,
        onDidUnlock: @escaping @MainActor () -> Void,
        onReplayDeepLink: @escaping @MainActor (URL) -> Void,
        onReplayNotificationResponse: @escaping @MainActor ([String: String]) -> Void,
        onReplaySettingsOpen: @escaping @MainActor (SettingsPage?) -> Void
    ) {
        self.onDidLock = onDidLock
        self.onDidUnlock = onDidUnlock
        self.onReplayDeepLink = onReplayDeepLink
        self.onReplayNotificationResponse = onReplayNotificationResponse
        self.onReplaySettingsOpen = onReplaySettingsOpen
    }

    // MARK: - Settings Configuration

    /// Enables app lock after verifying that macOS owner authentication is available and succeeds.
    /// Keeps the current session unlocked on success so enabling does not immediately interrupt work.
    @discardableResult
    func enableAppLock() async -> Bool {
        guard !isTogglingSetting else { return false }
        settingsError = nil
        if case .unavailable(let message) = authenticator.canAuthenticate() {
            preference.setEnabled(false)
            settingsError = message
            return false
        }

        isTogglingSetting = true
        let result = await authenticator.authenticate(
            localizedReason: L10n.string("Enable White Noise app lock")
        )
        isTogglingSetting = false

        switch result {
        case .authenticated:
            preference.setEnabled(true)
            settingsError = nil
            unlockError = nil
            deactivatedAt = nil
            cancelPendingRelockTimer()
            return true
        case .cancelled:
            preference.setEnabled(false)
            return false
        case .failed(let message):
            preference.setEnabled(false)
            settingsError = message
            return false
        }
    }

    /// Disables app lock after confirming device-owner authentication.
    @discardableResult
    func disableAppLock() async -> Bool {
        guard !isTogglingSetting else { return false }
        settingsError = nil
        guard preference.isEnabled else { return true }

        isTogglingSetting = true
        let result = await authenticator.authenticate(
            localizedReason: L10n.string("Turn off White Noise app lock")
        )
        isTogglingSetting = false

        switch result {
        case .authenticated:
            preference.setEnabled(false)
            cancelPendingRelockTimer()
            deactivatedAt = nil
            unlockError = nil
            settingsError = nil
            let wasLocked = isLocked
            isLocked = false
            if wasLocked {
                onDidUnlock?()
                flushDeferredRoutes()
            }
            return true
        case .cancelled:
            return false
        case .failed(let message):
            settingsError = message
            return false
        }
    }

    func updateDelay(_ delay: AppLockDelay) {
        preference.setDelay(delay)
        settingsError = nil
        // If already in the background with a timer running, cancel it so the new delay governs
        // the next deactivation or activation check cleanly.
        cancelPendingRelockTimer()
        if let deactivatedAt, preference.isEnabled, hasSignedInAccounts, !isLocked,
            let timeout = delay.timeoutSeconds
        {
            let elapsed = max(0, monotonicNow() - deactivatedAt)
            if elapsed >= timeout {
                lockNow()
            } else {
                scheduleRelockTimer(after: timeout - elapsed)
            }
        }
    }

    // MARK: - Locking & Unlocking

    /// Immediately locks White Noise, covering all open windows and stopping active playback/capture.
    func lockNow() {
        guard preference.isEnabled, hasSignedInAccounts else { return }
        cancelPendingRelockTimer()
        deactivatedAt = nil
        unlockError = nil
        let wasLocked = isLocked
        isLocked = true
        if !wasLocked {
            onDidLock?()
        }
    }

    /// Prompts for Touch ID or the macOS account password and unlocks White Noise on success.
    /// Replays any deferred protected routes once unlocked.
    @discardableResult
    func unlock() async -> Bool {
        guard isLocked else { return true }
        guard !isAuthenticating else { return false }
        guard preference.isEnabled, hasSignedInAccounts else {
            isLocked = false
            unlockError = nil
            onDidUnlock?()
            flushDeferredRoutes()
            return true
        }

        isAuthenticating = true
        unlockError = nil
        let result = await authenticator.authenticate(
            localizedReason: L10n.string("Unlock White Noise")
        )
        isAuthenticating = false

        // Account state may have changed (e.g. remote unlink or sign-out) while awaiting auth.
        guard hasSignedInAccounts, preference.isEnabled else {
            isLocked = false
            unlockError = nil
            discardPendingRoutes()
            return true
        }

        switch result {
        case .authenticated:
            cancelPendingRelockTimer()
            deactivatedAt = nil
            unlockError = nil
            isLocked = false
            onDidUnlock?()
            flushDeferredRoutes()
            return true
        case .cancelled:
            unlockError = L10n.string("Authentication was canceled.")
            return false
        case .failed(let message):
            unlockError = message
            return false
        }
    }

    // MARK: - App & System Lifecycle

    func handleAppDidResignActive() {
        guard preference.isEnabled, hasSignedInAccounts, !isLocked else { return }
        guard !isAuthenticating, !isTogglingSetting,
            !LocalAuthenticationDeviceOwnerAuthenticator.isPrompting
        else { return }
        deactivatedAt = monotonicNow()
        guard let timeout = preference.delay.timeoutSeconds else {
            // `.manualOnly`: switching apps does not start a background relock timer.
            cancelPendingRelockTimer()
            return
        }
        if timeout <= 0 {
            lockNow()
        } else {
            scheduleRelockTimer(after: timeout)
        }
    }

    func handleAppDidBecomeActive() {
        cancelPendingRelockTimer()
        guard preference.isEnabled, hasSignedInAccounts else {
            deactivatedAt = nil
            return
        }
        guard !isLocked else {
            deactivatedAt = nil
            return
        }
        guard let timeout = preference.delay.timeoutSeconds else {
            deactivatedAt = nil
            return
        }
        guard let resignedAt = deactivatedAt else { return }
        deactivatedAt = nil
        let elapsed = monotonicNow() - resignedAt
        if timeout <= 0 || elapsed < 0 || elapsed >= timeout {
            lockNow()
        }
    }

    /// Mac sleep, screen lock, or fast-user-switch session deactivation always locks before wake
    /// so waking never flashes private content.
    func handleSystemWillSleepOrScreenLocked() {
        guard preference.isEnabled, hasSignedInAccounts else { return }
        lockNow()
    }

    func handleSystemDidWake() {
        guard preference.isEnabled, hasSignedInAccounts else { return }
        if !isLocked, preference.delay != .manualOnly {
            lockNow()
        }
    }

    // MARK: - Account Lifecycle Reconciliation

    /// Reconciles app-lock state and deferred routes against account sign-out, removal, unlink,
    /// switching, or bootstrap completion.
    func reconcileSignedInAccounts(
        _ signedInAccounts: [AccountItem],
        activeAccountId: String?,
        phase: WorkspaceState.Phase
    ) {
        let currentIDs = Set(signedInAccounts.map(\.id))
        let currentHexes = Set(signedInAccounts.map { $0.accountIdHex.lowercased() })
        let removedIDs = knownSignedInAccountIDs.subtracting(currentIDs)
        let activeChanged = lastActiveAccountID != nil && lastActiveAccountID != activeAccountId

        knownSignedInAccountIDs = currentIDs
        knownSignedInAccountHexes = currentHexes
        lastActiveAccountID = activeAccountId

        if phase == .bootstrapping {
            // Preserve cold-launch lock scrim until bootstrap tells us whether any account is signed in.
            return
        }

        let anySignedIn = !signedInAccounts.isEmpty
        hasSignedInAccounts = anySignedIn

        if !anySignedIn {
            // Every account signed out, removed, or erased: discard any deferred protected routes
            // and unlock onboarding so first-run / sign-in screens remain accessible.
            cancelPendingRelockTimer()
            deactivatedAt = nil
            discardPendingRoutes()
            unlockError = nil
            settingsError = nil
            isLocked = false
            return
        }

        if !removedIDs.isEmpty {
            // A profile signed out, was removed, or was remotely unlinked: discard deferred deep
            // links/Settings opens so a route queued before sign-out never executes unexpectedly,
            // and discard any deferred notification targeting a departed account.
            deferredDeepLink = nil
            deferredSettings = nil
            if let userInfo = deferredNotificationResponse,
                let targetAccountHex = userInfo["accountIdHex"]?.lowercased(),
                !currentHexes.contains(targetAccountHex)
            {
                deferredNotificationResponse = nil
            }
        } else if activeChanged {
            // Switching active account discards stale Settings-open requests for the prior account.
            deferredSettings = nil
        }

        if !preference.isEnabled, isLocked {
            isLocked = false
            unlockError = nil
        }
    }

    // MARK: - Opaque Deferred Routing

    /// Handles an inbound `marmot://` deep link: runs immediately when unlocked, or holds it
    /// opaquely until authentication succeeds.
    func enqueueOrRouteDeepLink(_ url: URL, routeNow: (URL) -> Void) {
        guard isLocked else {
            routeNow(url)
            return
        }
        deferredDeepLink = url
    }

    /// Handles a notification banner click: runs immediately when unlocked, or holds the payload
    /// opaquely until authentication succeeds.
    func enqueueOrRouteNotificationResponse(
        _ userInfo: [String: String],
        routeNow: ([String: String]) -> Void
    ) {
        guard isLocked else {
            routeNow(userInfo)
            return
        }
        deferredNotificationResponse = userInfo
    }

    /// Handles a request to open Settings: runs immediately when unlocked, or defers until unlock.
    func enqueueOrOpenSettings(page: SettingsPage?, openNow: (SettingsPage?) -> Void) {
        guard isLocked else {
            openNow(page)
            return
        }
        deferredSettings = .open(page)
    }

    /// Discards all deferred navigation intents (for sign-out, removal, or Erase App Data).
    func discardPendingRoutes() {
        deferredDeepLink = nil
        deferredNotificationResponse = nil
        deferredSettings = nil
    }

    // MARK: - Private Helpers

    private func scheduleRelockTimer(after seconds: TimeInterval) {
        cancelPendingRelockTimer()
        let clamped = max(0, seconds)
        pendingRelockTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.sleepTimer(clamped)
            guard !Task.isCancelled else { return }
            guard self.preference.isEnabled, self.hasSignedInAccounts, !self.isLocked else { return }
            self.lockNow()
        }
    }

    private func cancelPendingRelockTimer() {
        pendingRelockTask?.cancel()
        pendingRelockTask = nil
    }

    private func flushDeferredRoutes() {
        guard !isLocked, hasSignedInAccounts else { return }
        let notificationResponse = deferredNotificationResponse
        let deepLink = deferredDeepLink
        let settingsRequest = deferredSettings
        discardPendingRoutes()

        if let notificationResponse {
            onReplayNotificationResponse?(notificationResponse)
        }
        if let deepLink {
            onReplayDeepLink?(deepLink)
        }
        if case .open(let page) = settingsRequest {
            onReplaySettingsOpen?(page)
        }
    }
}

/// Bridges AppKit/NSWorkspace/DistributedNotificationCenter lock triggers into `AppLockController`.
@MainActor
final class AppLockLifecycleObserver {
    private var cancellables: Set<AnyCancellable> = []
    private let distributedCenter: NotificationCenter?
    private var distributedObserver: NSObjectProtocol?

    init(
        controller: AppLockController,
        appCenter: NotificationCenter = .default,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedCenter: NotificationCenter? = DistributedNotificationCenter.default()
    ) {
        self.distributedCenter = distributedCenter
        appCenter.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak controller] _ in
                controller?.handleAppDidResignActive()
            }
            .store(in: &cancellables)

        appCenter.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak controller] _ in
                controller?.handleAppDidBecomeActive()
            }
            .store(in: &cancellables)

        workspaceCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak controller] _ in
                controller?.handleSystemWillSleepOrScreenLocked()
            }
            .store(in: &cancellables)

        workspaceCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)
            .sink { [weak controller] _ in
                controller?.handleSystemWillSleepOrScreenLocked()
            }
            .store(in: &cancellables)

        workspaceCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak controller] _ in
                controller?.handleSystemDidWake()
            }
            .store(in: &cancellables)

        if let distributedCenter {
            distributedObserver = distributedCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak controller] _ in
                Task { @MainActor in
                    controller?.handleSystemWillSleepOrScreenLocked()
                }
            }
        }
    }

    isolated deinit {
        if let distributedObserver {
            distributedCenter?.removeObserver(distributedObserver)
        }
    }
}

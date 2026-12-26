import AppKit
import Foundation

/// Where a click on one of the app's banners lands, whatever the shell is showing when it arrives.
///
/// `WorkspaceState.handleNotificationResponse(_:)` opens the banner's chat on the account it was
/// posted for, but it only knows the messenger: it switches identity and selects the chat, and
/// leaves `phase` alone. That is right once the chats are on screen and wrong everywhere else:
///
/// - **Launch.** A click on a banner from a quit app launches it, and the response arrives while
///   `bootstrap()` is still loading accounts. With none loaded the click matched nothing and was
///   dropped with "no longer available", and the app opened on whichever chat it restored.
/// - **Onboarding.** With Add Profile open, or a new identity's sign-up or setup on screen, the
///   click switched account and selected the chat *behind* the onboarding pane, so the user stayed
///   on Sign Up instead of seeing the invite they clicked. That is the usual way an invite is
///   clicked: a freshly signed-up identity is the one people invite first.
///
/// So a click that cannot be answered yet is held here and replayed once `phase` reaches `.ready`
/// (`phaseDidChange()`), and a click during onboarding leaves it the way the user would: Cancel on
/// the Welcome panes, Open Chats on a finished setup. A setup still running is never skipped — the
/// click waits for it, and lands when the user opens the chats.
///
/// Lives in the session layer, not on `WorkspaceState` (which is frozen): it needs the active
/// account's onboarding checkpoint, which only the account scope holds.
@MainActor
final class NotificationResponseRouter {
    /// Resumes a waiter continuation at most once, including on deinit if a cold-launch bootstrap
    /// never transitions out of `.bootstrapping`.
    private nonisolated final class PendingActionWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var finished = false

        func attach(_ continuation: CheckedContinuation<Void, Never>) {
            let shouldResumeImmediately = lock.withLock { () -> Bool in
                if finished { return true }
                self.continuation = continuation
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }

        func finish() {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                guard !finished else { return nil }
                finished = true
                let current = self.continuation
                self.continuation = nil
                return current
            }
            continuation?.resume()
        }

        deinit {
            finish()
        }
    }

    private struct PendingAction {
        let response: LocalNotificationResponse
        let completion: @MainActor () -> Void
    }

    private let workspace: WorkspaceState
    private let actionHandler: NotificationActionHandler
    /// The active account's onboarding checkpoint, read at the moment a click arrives. A closure
    /// because the shell replaces the account scope on every switch.
    private let onboarding: @MainActor () -> OnboardingCoordinator?
    private let onOpenSettingsPage: @MainActor (SettingsPage) -> Void
    private let appLock: AppLockController?
    /// The latest click that could not be answered yet. One, not a queue: a later click supersedes
    /// an earlier one, as it would on screen.
    private(set) var pendingResponse: [String: String]?
    /// Background Reply / Mark Read actions received during cold-launch `.bootstrapping`.
    private var pendingActions: [PendingAction] = []
    private var pendingActionsDrainTask: Task<Void, Never>?

    var pendingActionCount: Int { pendingActions.count }

    init(
        workspace: WorkspaceState,
        snapshotReader: (any ConversationMessageSnapshotReading)? = nil,
        onOpenSettingsPage: @escaping @MainActor (SettingsPage) -> Void = { _ in },
        appLock: AppLockController? = nil,
        onboarding: @escaping @MainActor () -> OnboardingCoordinator?
    ) {
        self.workspace = workspace
        self.actionHandler = NotificationActionHandler(workspace: workspace, snapshotReader: snapshotReader)
        self.onOpenSettingsPage = onOpenSettingsPage
        self.appLock = appLock
        self.onboarding = onboarding
    }

    func route(_ response: LocalNotificationResponse) async {
        let waiter = PendingActionWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.attach(continuation)
                route(response) {
                    waiter.finish()
                }
            }
        } onCancel: {
            waiter.finish()
        }
    }

    func route(_ response: LocalNotificationResponse, completion: @escaping @MainActor () -> Void) {
        switch response.action {
        case .open:
            route(response.userInfo)
            completion()
        case .reply, .markRead:
            guard appLock?.isLocked != true else {
                completion()
                return
            }
            switch workspace.phase {
            case .bootstrapping:
                pendingActions.append(PendingAction(response: response, completion: completion))
            case .ready, .onboarding:
                Task { @MainActor [weak self] in
                    if let self, self.appLock?.isLocked != true {
                        _ = await self.actionHandler.handle(response)
                    }
                    completion()
                }
            case .failed:
                completion()
            }
        }
    }

    func route(_ userInfo: [String: String]) {
        let isSecurityAlert = userInfo["settingsPage"] == "devices"
        guard userInfo["groupIdHex"] != nil || isSecurityAlert else { return }
        if let appLock, appLock.isLocked {
            appLock.enqueueOrRouteNotificationResponse(userInfo) { _ in }
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }
        switch workspace.phase {
        case .ready:
            pendingResponse = nil
            dispatchResponse(userInfo, isSecurityAlert: isSecurityAlert)
        case .bootstrapping:
            pendingResponse = userInfo
        case .onboarding:
            routeDuringOnboarding(userInfo)
        case .failed:
            // Nothing behind the failure pane can show a chat.
            pendingResponse = nil
        }
    }

    private func dispatchResponse(_ userInfo: [String: String], isSecurityAlert: Bool) {
        if isSecurityAlert {
            handleSecurityNotificationResponse(userInfo)
        } else {
            workspace.handleNotificationResponse(userInfo)
        }
    }

    private func handleSecurityNotificationResponse(_ userInfo: [String: String]) {
        guard let account = workspace.notificationAccount(from: userInfo),
            !account.signedOut,
            !account.unlinked
        else {
            workspace.setBackgroundStatus(
                L10n.string("This notification is for an account or chat that is no longer available.")
            )
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }
        if workspace.activeAccountId != account.id {
            workspace.switchActiveAccount(account, finalSelection: nil)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        WorkspaceAccountPresentation.focusMainWindow.post(from: workspace)
        onOpenSettingsPage(.devices)
    }

    /// Replays a held click once the chats are on screen. The shell calls this on every `phase`
    /// change; a bootstrap that ends in onboarding (nothing signed in) routes the click again,
    /// which drops it there.
    func phaseDidChange() {
        guard workspace.phase != .bootstrapping else { return }
        if let pendingResponse {
            self.pendingResponse = nil
            route(pendingResponse)
        }
        guard !pendingActions.isEmpty else { return }
        let queued = pendingActions
        pendingActions = []
        if case .failed = workspace.phase {
            for entry in queued {
                entry.completion()
            }
            return
        }
        let previousDrain = pendingActionsDrainTask
        pendingActionsDrainTask = Task { @MainActor [weak self] in
            await previousDrain?.value
            for entry in queued {
                if let self {
                    if case .failed = self.workspace.phase {
                    } else if self.appLock?.isLocked != true {
                        _ = await self.actionHandler.handle(entry.response)
                    }
                }
                entry.completion()
            }
        }
    }

    private func routeDuringOnboarding(_ userInfo: [String: String]) {
        // Only a signed-in identity has chats to show. A banner for one that is gone, or a click
        // with nothing signed in, leaves the user where they are.
        guard let account = workspace.notificationAccount(from: userInfo),
            !account.signedOut,
            !account.unlinked
        else {
            pendingResponse = nil
            return
        }
        // A sign-in or sign-up in flight is about to pick the active identity itself; switching
        // under it would land on one account and then be moved to the other.
        guard !workspace.isAuthenticating else {
            pendingResponse = nil
            return
        }

        if let setup = onboarding(), OnboardingView.showsAccountSetup(setup) {
            // The active identity's setup is on screen. It is not cancelled or skipped for a
            // banner: a finished one opens its chats the way Open Chats does, and the shell's
            // entry check takes the phase to `.ready`; an unfinished one keeps the click until it
            // is. Either way the chat opens from `phaseDidChange()`.
            pendingResponse = userInfo
            if setup.isDurablyReady {
                setup.openChats()
            }
            return
        }

        // Welcome, Sign In or Sign Up over identities already signed in — Add Profile, which is the
        // only way into those panes with one. Clicking the banner is choosing to leave it, which
        // is what Cancel does.
        guard workspace.canLeaveAccountOnboarding else {
            pendingResponse = nil
            return
        }
        pendingResponse = nil
        workspace.leaveAccountOnboarding(returningToSettings: false)
        guard workspace.phase == .ready else { return }
        dispatchResponse(userInfo, isSecurityAlert: userInfo["settingsPage"] == "devices")
    }
}

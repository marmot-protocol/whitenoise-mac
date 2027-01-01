import Foundation
import MarmotKit
import Observation

/// Per-launch state. The shell replaces `accountScope` whenever the selected
/// identity changes, making account teardown a lifetime boundary rather than a
/// checklist of fields to reset on `WorkspaceState`.
@MainActor
@Observable
final class SessionState {
    private(set) var accountScope: AccountScope?
    /// What the last sign-out-and-wipe left undone, for the shell's alert. Held here, not on the
    /// account's scope: the account it reports on is gone by the time it shows.
    private(set) var wipeReport: AccountWipeReport?
    /// Reports that came in while another was waiting or showing, shown after it in order: two
    /// unlinked profiles deleted in turn each leave one, and neither may be lost.
    @ObservationIgnored private var queuedWipeReports: [AccountWipeReport] = []
    /// Link requests for signed-in profiles other than the active one.
    let linkRequests = ProfileLinkRequestsMonitor()
    let chatLinkNotice = ChatLinkNoticeViewModel()
    /// "This Mac was unlinked", for any profile on this Mac. Here rather than on the shell so the
    /// sign-in pane can raise it when a key it was given belongs to an unlinked profile.
    let deviceUnlinks = DeviceUnlinkMonitor()
    /// Delivers unknown sign-in and compromise local notifications using authoritative per-account
    /// preferences and in-flight deduplication across active and inactive observers.
    @ObservationIgnored let securityNotifications = DeviceSecurityNotificationDelivery()
    /// Here, not on the account's scope: a profile's messages expire whichever one is open.
    @ObservationIgnored private var retentionSweeps: RetentionSweepScheduler?
    /// Single shared `LinkedDevicesNoticeFileStore` per runtime instance so `AccountScope`,
    /// `ProfileLinkRequestsMonitor`, and account removal never hold diverging in-memory caches.
    @ObservationIgnored private var noticeStoreEntry:
        (runtimeId: ObjectIdentifier, store: LinkedDevicesNoticeFileStore)?
    /// The app shell has two independent task owners (bootstrap and account-id observation), so
    /// cancelling either task cannot supersede an activation already suspended in old-scope
    /// revocation. This ticket lets only the most recent caller install a replacement scope.
    @ObservationIgnored private var activationToken = UUID()
    private enum PendingLinkPromptAction: Equatable {
        case review(accountIdHex: String)
        case handleRepeatedRequests(accountIdHex: String)
    }
    /// One-shot intent set when the user explicitly clicks an inactive profile's link-request
    /// notice, so the newly activated scope opens its prompt sheet or compromise flow once on load.
    @ObservationIgnored private var pendingLinkPromptAction: PendingLinkPromptAction?

    /// Signs `account` out and erases it from this Mac, for Sign Out and Erase Data. What the wipe
    /// left undone goes to the shell's report.
    func erase(_ account: AccountItem, in workspace: WorkspaceState) async {
        let linkedDevices = workspace.client.map { linkedDevicesNoticeStore(for: $0) }
        reportWipe(await workspace.removeAccount(account))
        guard !workspace.accounts.contains(where: { $0.id == account.id }) else { return }
        linkedDevices?.clear(accountIdHex: account.accountIdHex)
    }

    func requestLinkPromptReview(forAccountIdHex accountIdHex: String) {
        let normalized = accountIdHex.lowercased()
        if let scope = accountScope, scope.account.accountIdHex.lowercased() == normalized {
            pendingLinkPromptAction = nil
            scope.deviceLinking.requestOpenFirstAttentionPrompt()
            return
        }
        pendingLinkPromptAction = .review(accountIdHex: normalized)
    }

    func requestRepeatedLinkRequestsAction(forAccountIdHex accountIdHex: String) {
        let normalized = accountIdHex.lowercased()
        if let scope = accountScope, scope.account.accountIdHex.lowercased() == normalized {
            pendingLinkPromptAction = nil
            Task { await scope.deviceLinking.handleRepeatedLinkRequests() }
            return
        }
        pendingLinkPromptAction = .handleRepeatedRequests(accountIdHex: normalized)
    }

    /// Whether the account with `accountId` is on screen without its scope. Launch puts the
    /// workspace in `.ready`, chat list and all, before `bootstrap()` returns: it goes on to wait
    /// for every profile's relay refresh. Until the shell activates the scope, a clicked chat has
    /// no conversation model to open, so the account looks frozen.
    func needsScope(forAccountId accountId: String?) -> Bool {
        guard let accountId else { return false }
        return accountScope?.account.id != accountId
    }

    func activate(
        account: AccountItem?,
        runtime: (any MarmotRuntime)?,
        connectivityAvailable: Bool,
        preferences: AppPreferencesStore? = nil,
        translationSettingsStore: (any MessageTranslationSettingsStoring)? = nil,
        translationCatalog: MessageTranslationLanguageCatalog? = nil,
        ownerAuthenticator: any DeviceOwnerAuthenticating = LocalAuthenticationDeviceOwnerAuthenticator(),
        relayListsDidChange: @escaping @MainActor () -> Void = {},
        attachmentsDidChange: @escaping @MainActor () async -> Void = {},
        removeAccount: DeleteProfileViewModel.RemoveAccount? = nil,
        groupDisbandHooks: GroupDisbandHooks = GroupDisbandHooks(),
        chatsDidChange: @escaping @MainActor (ChatListBatchChanges) async -> Void = { _ in },
        chatWasDeleted: @escaping @MainActor (_ groupIdHex: String) async -> Void = { _ in },
        globalMessageSearchScopes: @escaping @MainActor () -> [GlobalMessageSearchScope] = { [] },
        globalMessageSearchNicknames: @escaping @MainActor () -> ContactNicknames = { .none },
        openAttachmentSource: (@MainActor (_ groupIdHex: String, _ messageIdHex: String) async -> Void)? = nil,
        isRecordingVoiceMessage: @escaping @MainActor () -> Bool = { false },
        chatNotificationsMuteDidChange: @escaping @MainActor () async -> Void = {},
        chatNotificationsErrorDidOccur: @escaping @MainActor (String) -> Void = { _ in },
        isConversationVisible: @escaping @MainActor (_ groupIdHex: String) -> Bool = { _ in false },
        isMessageHidden: @escaping @MainActor (_ groupIdHex: String, _ messageId: String) -> Bool = { _, _ in false },
        readAloudSystem: ReadAloudSystem = ReadAloudSystem()
    ) async {
        guard let account, let runtime else {
            await deactivate()
            return
        }
        guard accountScope?.account.id != account.id else { return }

        let ticket = UUID()
        activationToken = ticket
        let previous = accountScope
        accountScope = nil
        await previous?.cancelAll()
        guard activationToken == ticket, !Task.isCancelled else { return }
        let scope = AccountScope(
            account: account,
            runtime: runtime,
            preferences: preferences,
            linkedDevicesNotices: linkedDevicesNoticeStore(for: runtime),
            translationSettingsStore: translationSettingsStore,
            translationCatalog: translationCatalog,
            ownerAuthenticator: ownerAuthenticator,
            relayListsDidChange: relayListsDidChange,
            attachmentsDidChange: attachmentsDidChange,
            removeAccount: removeAccount,
            groupDisbandHooks: groupDisbandHooks,
            chatsDidChange: chatsDidChange,
            chatWasDeleted: chatWasDeleted,
            globalMessageSearchScopes: globalMessageSearchScopes,
            globalMessageSearchNicknames: globalMessageSearchNicknames,
            openAttachmentSource: openAttachmentSource,
            isRecordingVoiceMessage: isRecordingVoiceMessage,
            chatNotificationsMuteDidChange: chatNotificationsMuteDidChange,
            chatNotificationsErrorDidOccur: chatNotificationsErrorDidOccur,
            isConversationVisible: isConversationVisible,
            isMessageHidden: isMessageHidden,
            readAloudSystem: readAloudSystem
        )
        accountScope = scope
        let pendingAction = pendingLinkPromptAction
        pendingLinkPromptAction = nil
        switch pendingAction {
        case .review(let target) where target == account.accountIdHex.lowercased():
            scope.deviceLinking.requestOpenFirstAttentionPrompt()
        case .handleRepeatedRequests(let target) where target == account.accountIdHex.lowercased():
            scope.deviceLinking.requestHandleRepeatedLinkRequests()
        default:
            break
        }
        scope.start(connectivityAvailable: connectivityAvailable)
        await updateProductAnalyticsActivity(.accountChanged)
    }

    func signInFromWindow(in workspace: WorkspaceState) async {
        await signIn(in: workspace) { true }
    }

    func signInForAddProfile(_ sheet: AddProfileSheetModel, in workspace: WorkspaceState, presentationID: UUID) async {
        await signIn(in: workspace) { sheet.didFinishSignIn(in: workspace, presentationID: presentationID) }
    }

    func completeNip46SignInFromWindow(
        session: any Nip46SessionHandle,
        in workspace: WorkspaceState
    ) async -> RemoteSignerSignInModel.AdoptionOutcome {
        await completeNip46SignIn(session: session, in: workspace) { true }
    }

    func completeNip46SignInForAddProfile(
        _ sheet: AddProfileSheetModel,
        session: any Nip46SessionHandle,
        in workspace: WorkspaceState,
        presentationID: UUID
    ) async -> RemoteSignerSignInModel.AdoptionOutcome {
        await completeNip46SignIn(session: session, in: workspace) {
            sheet.didFinishSignIn(in: workspace, presentationID: presentationID)
        }
    }

    private func completeNip46SignIn(
        session: any Nip46SessionHandle,
        in workspace: WorkspaceState,
        presentSetup: @escaping () -> Bool
    ) async -> RemoteSignerSignInModel.AdoptionOutcome {
        await workspace.completeNip46SignIn(session: session) { accountIdHex in
            guard workspace.activeAccount?.accountIdHex == accountIdHex, presentSetup(),
                let scope = self.accountScope, scope.account.accountIdHex == accountIdHex
            else { return }
            scope.onboarding.resumeAfterCancelledSignIn()
        }
    }

    private func signIn(in workspace: WorkspaceState, presentSetup: @escaping () -> Bool) async {
        let unlinked = await workspace.login { accountIdHex in
            guard workspace.activeAccount?.accountIdHex == accountIdHex, presentSetup(),
                let scope = self.accountScope, scope.account.accountIdHex == accountIdHex
            else { return }
            scope.onboarding.resumeAfterCancelledSignIn()
        }
        if let unlinked { deviceUnlinks.present(unlinked) }
    }

    /// The Dock / ⌘-Tab badge. MDK's attention snapshot covers every signed-in account, so the
    /// active scope's model carries the whole total. Between scopes (an account switch) the
    /// count is unknown (`nil`) and the badge keeps its last value, unless the account it left
    /// was signed out or removed (see `DockBadgeController.activeAccountDidChange`); with nobody
    /// signed in it clears.
    func applicationBadgeCount(hasSignedInAccounts: Bool) -> Int? {
        if let accountScope {
            return accountScope.attentionModel.applicationBadgeCount
        }
        return hasSignedInAccounts ? nil : 0
    }

    func linkedDevicesNoticeStore(for runtime: any MarmotRuntime) -> LinkedDevicesNoticeFileStore {
        let runtimeId = ObjectIdentifier(runtime as AnyObject)
        if let entry = noticeStoreEntry, entry.runtimeId == runtimeId {
            return entry.store
        }
        let store = LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        noticeStoreEntry = (runtimeId: runtimeId, store: store)
        return store
    }

    func updateConnectivity(available: Bool) {
        accountScope?.updateConnectivity(available: available)
    }

    /// Product activity is best-effort and contains no account or content labels. MarmotKit
    /// applies the current combined consent before recording or exporting it.
    func updateProductAnalyticsActivity(_ activity: ProductAnalyticsActivityFfi) async {
        guard let runtime = accountScope?.runtime else { return }
        do {
            try await runtime.setProductAnalyticsActivity(activity: activity)
        } catch is CancellationError {
            return
        } catch {
            // Lifecycle reporting cannot block account activation or app suspension.
        }
    }

    /// The profiles whose expired disappearing messages are removed: every signed-in one, also while
    /// another is being added, but none before launch has read the chats.
    static func profilesToSweep(in workspace: WorkspaceState) -> [AccountItem] {
        workspace.phase == .bootstrapping ? [] : workspace.signedInAccounts
    }

    /// The shell calls this whenever the runtime or `profilesToSweep` changes.
    func startRetentionSweeps(in workspace: WorkspaceState) {
        retentionSweeps?.stop()
        retentionSweeps = nil
        guard let client = workspace.client else { return }
        let sweeps = RetentionSweepScheduler(accounts: Self.profilesToSweep(in: workspace), runtime: client) {
            [weak self, weak workspace] account in
            guard let workspace else { return false }
            let hadFailure = await workspace.sweepExpiredRetention(of: account)
            if let scope = self?.accountScope, scope.account.id == account.id {
                await scope.attachmentLibrary.handleAccountHistoryInvalidation()
            }
            return hadFailure
        }
        retentionSweeps = sweeps
        sweeps.start()
    }

    func deactivate() async {
        activationToken = UUID()
        pendingLinkPromptAction = nil
        let previous = accountScope
        accountScope = nil
        await previous?.cancelAll()
    }

    /// The report to show now. It waits while an unlink notice is up: SwiftUI shows one alert at a
    /// time, and Delete Everything on one unlinked profile brings the next one's notice straight up.
    var wipeReportToShow: AccountWipeReport? {
        deviceUnlinks.notice == nil ? wipeReport : nil
    }

    /// Shows `outcome`'s report when it has anything to say.
    func reportWipe(_ outcome: WipeOutcomeFfi?) {
        guard let outcome, let report = AccountWipeReport(outcome: outcome) else { return }
        if wipeReport == nil {
            wipeReport = report
        } else {
            queuedWipeReports.append(report)
        }
    }

    /// The user has read the report on screen; the next one waiting takes its place.
    func dismissWipeReport() {
        wipeReport = queuedWipeReports.isEmpty ? nil : queuedWipeReports.removeFirst()
    }
}

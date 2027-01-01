//
//  whitenoise_macApp.swift
//  whitenoise-mac
//
//  Created by Jeff Gardner on 26/05/2026.
//

import AppKit
import Combine
import MarmotKit
import SwiftUI

/// App-lifetime lifecycle bridge for events that must still fire when the messenger window is
/// closed while the Settings window remains open: tearing down active conversation work (such as
/// voice recording) when the messenger window closes, and flushing pending composer drafts on
/// application termination.
@MainActor
final class AppLifecycleObserver {
    private var cancellables: Set<AnyCancellable> = []

    init(workspace: WorkspaceState, center: NotificationCenter = .default) {
        center.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak workspace] notification in
                guard ConversationWindowIdentity.matches(notification.object) else { return }
                workspace?.leaveActiveConversation()
            }
            .store(in: &cancellables)

        center.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak workspace] _ in
                workspace?.flushComposerDraftPersistenceSynchronouslyForTermination()
            }
            .store(in: &cancellables)
    }
}

// A Debug build starts in `DebugLaunch`, which opens this app or Debug Screens.
#if !DEBUG
    @main
#endif
struct whitenoise_macApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var workspace: WorkspaceState
    @State private var session: SessionState
    @State private var settings: SettingsWindowCoordinator
    @State private var appLock: AppLockController
    @State private var mediaLibrary: MediaLibraryWindowCoordinator
    /// Add Profile from a signed-in workspace. App-owned rather than the window's, so a request
    /// made from Settings survives the main window being reopened to show it.
    @State private var addProfile: AddProfileSheetModel
    @State private var dockBadge = DockBadgeController()
    @State private var conversationProjection = ConversationProjectionCoordinator()
    @State private var accountUpdate: Task<Void, Never>?
    @State private var linkRequestsObservation: Task<Void, Never>?
    @State private var unlinksObservation: Task<Void, Never>?
    /// Answers clicks on the app's banners. Installed over the workspace's own handler, which
    /// only knows the messenger; see `NotificationResponseRouter`.
    private let notificationResponses: NotificationResponseRouter
    private let lifecycleObserver: AppLifecycleObserver
    private let appLockLifecycleObserver: AppLockLifecycleObserver?
    @State private var softwareUpdater: SoftwareUpdateController
    private let isUIFixture: Bool
    private let isUnitTestHost: Bool
    private let isBackgroundTestHost: Bool

    #if DEBUG
        // macOS keeps a window's place under its id, and Debug Screens must not move this app's windows.
        static let mainWindowID = AppLaunchConfiguration.isDebugScreens ? "debug-main" : "main"
        static let mediaLibraryWindowID =
            AppLaunchConfiguration.isDebugScreens ? "debug-media-library" : "media-library"
    #else
        static let mainWindowID = "main"
        static let mediaLibraryWindowID = "media-library"
    #endif

    init() {
        // Opt out before AppKit builds the menus. Each window also disallows manual tabbing.
        NSWindow.allowsAutomaticWindowTabbing = false
        ThinOverlayScroller.installAppWide()
        let configuration = AppLaunchConfiguration.current
        isBackgroundTestHost = configuration.isBackgroundTestHost
        if configuration.isBackgroundTestHost {
            // Tests still need real AppKit windows for layout and input.
            NSApplication.shared.setActivationPolicy(.accessory)
        }
        let workspace = configuration.makeWorkspace()
        let session = SessionState()
        _workspace = State(initialValue: workspace)
        _session = State(initialValue: session)
        let settings = SettingsWindowCoordinator(workspace: workspace)
        let appLock = AppLockController(
            preference: workspace.preferences.appLock,
            startsLockedIfEnabled: !configuration.isUnitTestHost && !configuration.isUIFixture
        )
        let addProfile = AddProfileSheetModel()
        settings.installAddProfileAction { [weak workspace] in
            if let workspace { addProfile.begin(in: workspace) }
        }
        settings.installAppLockGuard { [weak appLock] destination in
            guard let appLock, appLock.isLocked else { return false }
            appLock.enqueueOrOpenSettings(page: destination) { _ in }
            return true
        }
        _settings = State(initialValue: settings)
        _appLock = State(initialValue: appLock)
        let mediaLibrary = MediaLibraryWindowCoordinator(workspace: workspace)
        mediaLibrary.installDictationCanceller { [weak session] in
            session?.accountScope?.selectedConversationModel?.dictation.cancel(restoringDraft: true)
        }
        mediaLibrary.installAppLockGuard { [weak appLock] in
            appLock?.isLocked == true
        }
        _mediaLibrary = State(initialValue: mediaLibrary)
        _addProfile = State(initialValue: addProfile)
        let notificationResponses = NotificationResponseRouter(
            workspace: workspace,
            onOpenSettingsPage: { [weak settings] page in
                settings?.open(at: page)
            },
            appLock: appLock,
            onboarding: { [weak session] in
                session?.accountScope?.onboarding
            }
        )
        appLock.installHandlers(
            onDidLock: { [weak workspace, weak session] in
                if let window = ConversationWindowIdentity.window {
                    ConversationWindowIdentity.coveredByViewer.add(window)
                }
                for window in NSApplication.shared.windows {
                    window.makeFirstResponder(nil)
                    for sheet in window.sheets {
                        window.endSheet(sheet)
                    }
                }
                workspace?.cancelVoiceRecording()
                // The account's, so it is reading whichever chat is open, or with none open.
                session?.accountScope?.readAloud.appDidLock()
                if let conversation = session?.accountScope?.selectedConversationModel {
                    conversation.dictation.cancel(restoringDraft: true)
                    conversation.voicePlayback.stop()
                    conversation.playbackFocus.yieldAll()
                }
            },
            onDidUnlock: {
                if let window = ConversationWindowIdentity.window {
                    ConversationWindowIdentity.coveredByViewer.remove(window)
                }
            },
            onReplayDeepLink: { [weak workspace, weak session] url in
                workspace?.handleDeepLinkURL(url) { session?.chatLinkNotice.present() }
            },
            onReplayNotificationResponse: { [weak notificationResponses] userInfo in
                notificationResponses?.route(userInfo)
            },
            onReplaySettingsOpen: { [weak settings] page in
                settings?.open(at: page)
            }
        )
        workspace.localNotificationCenter.setResponseHandler { [weak notificationResponses] response, completion in
            guard let notificationResponses else {
                completion()
                return
            }
            notificationResponses.route(response, completion: completion)
        }
        self.notificationResponses = notificationResponses
        self.lifecycleObserver = AppLifecycleObserver(workspace: workspace)
        self.appLockLifecycleObserver =
            configuration.isUnitTestHost || configuration.isUIFixture
            ? nil
            : AppLockLifecycleObserver(controller: appLock)
        let shouldStartUpdater = !configuration.isUnitTestHost && !configuration.isUIFixture
        _softwareUpdater = State(initialValue: SoftwareUpdateController(shouldStartUpdater: shouldStartUpdater))
        isUIFixture = configuration.isUIFixture
        isUnitTestHost = configuration.isUnitTestHost
        appDelegate.quitConfirmation = QuitConfirmation(workspace: workspace)
    }

    private var mainWindow: some Scene {
        // The messenger keeps its single window and its existing selection, drafts and session.
        Window("White Noise", id: Self.mainWindowID) {
            ContentView(settings: settings, addProfile: addProfile, appLock: appLock, mediaLibrary: mediaLibrary)
                .environment(workspace)
                .environment(session)
                .task {
                    guard !isUnitTestHost else { return }
                    // Started before the bootstrap it runs alongside, not after: a cold start with
                    // no network is exactly when the offline notice has something to say, and
                    // bootstrap is the part that will be sitting there waiting on relays. A UI
                    // fixture skips it: its runtime is in memory, so it watches no network.
                    if !isUIFixture {
                        workspace.startConnectivityMonitoring()
                    }
                    await workspace.bootstrap()
                    let restoredAccountIdHex = workspace.activeAccount?.accountIdHex
                    await synchronizeAccountScope()
                    // A pending answer is asked for at launch too, as on iOS: a MarmotKit update
                    // that widens what diagnostics covers puts a yes back to pending, and that Mac
                    // would otherwise stop sharing unasked. Only now: the sheet draws the account
                    // scope's diagnostics model, which `synchronizeAccountScope()` installs.
                    await workspace.presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: restoredAccountIdHex)
                }
                // Keyed on the messenger being on screen, not on `activeAccountId`: launch restores
                // the saved id before bootstrap loads the accounts and then keeps it, so a task on
                // the id would run only while nothing could be asked and never again. Waiting for
                // the messenger also keeps the one-time system prompt off the splash screen and
                // account setup, where a reflexive "Don't Allow" would be permanent.
                .task(id: workspace.showsMessengerChrome ? workspace.activeAccount?.id : nil) {
                    await requestNotificationPermissionIfUndetermined()
                }
                .task(id: workspace.selectedChat?.id) {
                    await synchronizeConversationProjection()
                }
                .onChange(of: scenePhase) { _, phase in
                    let activity: ProductAnalyticsActivityFfi?
                    switch phase {
                    case .active:
                        activity = .foreground
                    case .background:
                        activity = .background
                    case .inactive:
                        activity = nil
                    @unknown default:
                        activity = nil
                    }
                    guard let activity else { return }
                    Task { await session.updateProductAnalyticsActivity(activity) }
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        // Account lifetime belongs to the app scene, including when Settings is the only open
        // window. Both windows use the same scope and observe the same account event streams.
        .onChange(of: workspace.phase) {
            settings.synchronize()
            mediaLibrary.synchronize()
            addProfile.synchronize(with: workspace)
            notificationResponses.phaseDidChange()
            appLock.reconcileSignedInAccounts(
                workspace.signedInAccounts,
                activeAccountId: workspace.activeAccountId,
                phase: workspace.phase
            )
            // Launch shows the chats as soon as they are read, but `bootstrap()` only returns once
            // every profile's relay refresh has answered, which can take a long time. Waiting for
            // it left the restored account without its scope: its chats were listed, but none
            // would open until an account switch installed one. Activate it on `.ready` instead;
            // the launch task's own synchronization then finds it in place.
            guard workspace.phase == .ready, session.needsScope(forAccountId: workspace.activeAccount?.id) else {
                return
            }
            accountUpdate?.cancel()
            accountUpdate = Task {
                guard !Task.isCancelled else { return }
                await synchronizeAccountScope()
            }
        }
        .onChange(of: workspace.showsMessengerChrome, initial: true) {
            settings.synchronize()
            mediaLibrary.synchronize()
        }
        .onChange(of: workspace.isOffline, initial: true) {
            session.updateConnectivity(available: !workspace.isOffline)
        }
        .onChange(of: workspace.developerMode) { settings.synchronize() }
        .onChange(of: workspace.signedInAccounts.map(\.id)) {
            settings.synchronize()
            mediaLibrary.synchronize()
            addProfile.synchronize(with: workspace)
            appLock.reconcileSignedInAccounts(
                workspace.signedInAccounts,
                activeAccountId: workspace.activeAccountId,
                phase: workspace.phase
            )
        }
        .onChange(of: applicationBadgeCount, initial: true) { _, count in
            dockBadge.apply(count: count)
        }
        .onChange(of: workspace.activeAccount?.accountRef) { _, newAccountRef in
            ProfileImageLoader.shared.install(runtime: workspace.client, accountRef: newAccountRef)
        }
        .onChange(of: workspace.activeAccountId) { previousAccountId, _ in
            settings.synchronize()
            mediaLibrary.synchronize()
            appLock.reconcileSignedInAccounts(
                workspace.signedInAccounts,
                activeAccountId: workspace.activeAccountId,
                phase: workspace.phase
            )
            // Clear the old account's badge before the replacement scope can publish its total.
            dockBadge.activeAccountDidChange(
                from: previousAccountId,
                signedInAccountIds: Set(workspace.signedInAccounts.map(\.id))
            )
            accountUpdate?.cancel()
            accountUpdate = Task {
                guard !Task.isCancelled else { return }
                await synchronizeAccountScope()
            }
        }
        .onChange(of: runtimeIdentity, initial: true) {
            // Profile pictures are fetched only through the open runtime; none open, none fetched.
            ProfileImageLoader.shared.install(
                runtime: workspace.client,
                accountRef: workspace.activeAccount?.accountRef
            )
            unlinksObservation?.cancel()
            guard let client = workspace.client else { return }
            unlinksObservation = Task { [weak workspace, weak session] in
                await session?.deviceUnlinks.observe(client) { [weak workspace] accountID in
                    guard let workspace else { return }
                    await AccountExit.leaveSignedOutAccount(accountIdHex: accountID, in: workspace)
                }
            }
        }
        .onChange(
            of: ProfilesKey(
                runtime: runtimeIdentity, signedIn: SessionState.profilesToSweep(in: workspace).map(\.id))
        ) {
            session.startRetentionSweeps(in: workspace)
        }
        .onChange(of: ProfilesKey(runtime: runtimeIdentity, signedIn: workspace.signedInAccounts.map(\.id))) {
            linkRequestsObservation?.cancel()
            guard let client = workspace.client else { return }
            let requestLedger = DeviceLinkRequestLedger(defaults: workspace.preferences.defaults)
            linkRequestsObservation = Task { [weak workspace, weak session] in
                guard let session else { return }
                let noticeStore = session.linkedDevicesNoticeStore(for: client)
                await session.linkRequests.observe(
                    client,
                    accounts: { workspace?.signedInAccounts ?? [] },
                    noticeStore: noticeStore,
                    requestLedger: requestLedger,
                    onSecurityNotification: { [weak workspace, weak session] account, request in
                        guard let workspace, let session else { return false }
                        return await session.securityNotifications.post(
                            request,
                            for: account,
                            in: workspace,
                            client: client
                        )
                    }
                )
            }
        }
        // Read Aloud goes on in a chat that is no longer open, so these reach it from here rather than
        // through the open conversation. This only silences a chat being deleted: whether the delete went
        // through is `ChatDeletion`'s to say.
        .onChange(of: workspace.deletingChatId) { _, deleting in
            if let deleting { session.accountScope?.readAloud.conversationIsUnavailable(groupIdHex: deleting) }
        }
        .onChange(of: withheldFromReading) { session.accountScope?.readAloud.recheckSources() }
        .onChange(of: workspace.accounts.filter(\.unlinked).map(\.accountIdHex), initial: true) {
            session.deviceUnlinks.remind(about: workspace.accounts)
        }
        .commands {
            if softwareUpdater.isSupported {
                CommandGroup(after: .appInfo) {
                    CheckForUpdatesCommandButton(
                        updater: softwareUpdater,
                        locale: workspace.preferredLocale
                    )
                }
            }
            CommandGroup(replacing: .appSettings) {
                SettingsCommandButton(
                    isEnabled: workspace.showsMessengerChrome && !appLock.isLocked,
                    locale: workspace.preferredLocale,
                    coordinator: settings
                )
            }
            CommandGroup(after: .appSettings) {
                Button(L10n.string("Lock White Noise", locale: workspace.preferredLocale)) {
                    appLock.lockNow()
                }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(!appLock.canLockManually)
            }
            CommandGroup(after: .sidebar) {
                MediaLibraryCommandButton(
                    isEnabled: workspace.showsMessengerChrome && !appLock.isLocked,
                    locale: workspace.preferredLocale,
                    coordinator: mediaLibrary
                )
            }
            MessengerCommands(
                locale: workspace.preferredLocale,
                endingGroupIDs: session.accountScope?.endingGroupIds ?? [],
                isLocked: appLock.isLocked,
                readAloud: session.accountScope?.readAloud
            )
            #if DEBUG
                DebugScreensLauncherCommands()
            #endif
        }
    }

    var body: some Scene {
        // Skipping bootstrap alone still lets SwiftUI open or restore a window.
        let launch: SceneLaunchBehavior = isBackgroundTestHost ? .suppressed : .automatic
        let restoration: SceneRestorationBehavior = isBackgroundTestHost ? .disabled : .automatic
        mainWindow
            .defaultLaunchBehavior(launch)
            .restorationBehavior(restoration)

        Settings {
            SettingsWindowView(coordinator: settings, workspace: workspace, session: session, appLock: appLock)
        }
        // The window takes the view's fixed size and cannot be resized (M-33). Unified, so the
        // history arrows sit beside the page title (see `SettingsWindowRegistration`).
        .defaultLaunchBehavior(launch)
        .restorationBehavior(restoration)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified(showsTitle: true))

        Window(L10n.string("Media & Files", locale: workspace.preferredLocale), id: Self.mediaLibraryWindowID) {
            AccountMediaLibraryWindowView(
                workspace: workspace,
                session: session,
                coordinator: mediaLibrary,
                appLock: appLock
            )
            .environment(\.locale, workspace.preferredLocale)
        }
        .defaultLaunchBehavior(launch)
        .defaultSize(width: 720, height: 560)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
    }

    private var runtimeIdentity: ObjectIdentifier? {
        workspace.client.map { ObjectIdentifier($0 as AnyObject) }
    }

    /// What the app no longer shows of the chat being read: MarmotKit reports neither to its window.
    private var withheldFromReading: WithheldFromReading? {
        guard let scope = session.accountScope else { return nil }
        return WithheldFromReading(
            blocked: scope.blockedUsers.knownBlockedAccountIDs,
            hidden: scope.readAloud.passage.map {
                workspace.hiddenMessageIds(accountId: scope.account.id, groupIdHex: $0.groupIdHex)
            })
    }

    private var applicationBadgeCount: Int? {
        session.applicationBadgeCount(hasSignedInAccounts: !workspace.signedInAccounts.isEmpty)
    }

    /// Without notification permission macOS never draws the app-icon badge, so ask once the
    /// messenger is showing (see `NotificationPermissionPrompt`). Never from a UI fixture or a unit-test host:
    /// both run this shell, and a system prompt would sit over the window they drive.
    @MainActor
    private func requestNotificationPermissionIfUndetermined() async {
        guard !isUIFixture,
            !isUnitTestHost,
            workspace.showsMessengerChrome,
            await NotificationPermissionPrompt.requestIfUndetermined(using: workspace.localNotificationCenter) != nil
        else { return }
        dockBadge.permissionDidChange()
        await workspace.refreshNotificationAuthorizationStatus()
    }

    @MainActor
    private func synchronizeAccountScope() async {
        conversationProjection.invalidate()
        let activatingAccountID = workspace.activeAccountId
        await session.activate(
            account: workspace.activeAccount,
            runtime: workspace.client,
            connectivityAvailable: !workspace.isOffline,
            preferences: workspace.preferences,
            relayListsDidChange: { [weak workspace] in
                guard let workspace, let accountID = activatingAccountID else { return }
                workspace.peerProfileLookupRelaysByAccountId[accountID] = nil
            },
            // Manage Storage removed attachments MDK holds; the host's decrypted copies of them
            // would otherwise keep showing as downloaded. Open conversations re-read through MDK.
            attachmentsDidChange: { [weak workspace] in
                await workspace?.clearMediaCache(includeLinkPreviews: false)
            },
            // Settings → Delete Profile.
            removeAccount: DeleteProfileRemoval.remover(for: workspace, session: session),
            // End Group runs in its own model but still has to respect, and refresh, the legacy
            // group-details and chat-list state the workspace owns.
            groupDisbandHooks: GroupDisbandHooks(
                isOtherGroupCommitInFlight: { [weak workspace] in
                    workspace?.hasInFlightGroupCommit ?? false
                },
                groupDetailsDidChange: { [weak workspace] in
                    await workspace?.reloadSelectedGroupDetails()
                },
                chatListDidChange: { [weak workspace] in
                    await workspace?.reloadChats(forceFreshSnapshot: true)
                }
            ),
            // A bulk action from the chat-list selection ran against MDK directly; bring the
            // legacy chat state along, as each single-row action does after its own mutation.
            chatsDidChange: { [weak workspace] changes in
                guard let workspace, let accountID = activatingAccountID else { return }
                // A switch to another account ends a bulk delete, but not what it has deleted.
                for groupIdHex in changes.deletedGroupIds {
                    workspace.purgeHiddenMessages(accountId: accountID, groupIdHex: groupIdHex)
                }
                guard workspace.activeAccountId == accountID else { return }
                let removed = changes.removedGroupIds
                if let open = workspace.groupDetailsSnapshot?.groupIdHex, removed.contains(open) {
                    workspace.closeGroupDetails()
                }
                // A left chat keeps its history, so its conversation may stay open; a deleted one
                // is gone, so it closes as a single-row delete closes it.
                if case .chat(let open) = workspace.selection, changes.deletedGroupIds.contains(open) {
                    workspace.leaveActiveConversation()
                    workspace.selection = nil
                }
                await workspace.reloadChats(forceFreshSnapshot: true)
            },
            // Runs also when another profile was opened meanwhile: the chat is gone either way.
            chatWasDeleted: { [weak workspace] groupIdHex in
                guard let workspace, let accountID = activatingAccountID else { return }
                await ChatDeletion.cleanUp(after: groupIdHex, accountId: accountID, in: workspace)
            },
            globalMessageSearchScopes: { [weak workspace] in
                guard let workspace, let accountID = activatingAccountID,
                    workspace.activeAccountId == accountID
                else { return [] }
                // Messages deleted for me stay out of the results; MDK still holds them.
                return workspace.activeChats.map { chat in
                    GlobalMessageSearchScope(
                        groupId: chat.id, title: chat.title,
                        hiddenMessageIDs: workspace.hiddenMessageIds(accountId: accountID, groupIdHex: chat.id))
                }
            },
            globalMessageSearchNicknames: { [weak workspace] in
                guard let workspace, let accountID = activatingAccountID,
                    workspace.activeAccountId == accountID
                else { return .none }
                return workspace.activeContactNicknames
            },
            openAttachmentSource: { [weak workspace, weak mediaLibrary] groupIdHex, messageIdHex in
                guard let workspace, let accountID = activatingAccountID,
                    workspace.activeAccountId == accountID
                else { return }
                _ = mediaLibrary?.openAttachmentSource(groupIdHex: groupIdHex, messageIdHex: messageIdHex)
            },
            // Read Aloud stays silent while the composer records: the recorder is the workspace's.
            isRecordingVoiceMessage: { [weak workspace] in
                guard let workspace else { return false }
                return workspace.isRecordingVoiceMessage || workspace.isPreparingVoiceRecording
            },
            chatNotificationsMuteDidChange: { [weak workspace] in
                guard let workspace, let accountID = activatingAccountID,
                    workspace.activeAccountId == accountID
                else { return }
                await workspace.reloadChats(forceFreshSnapshot: true)
            },
            chatNotificationsErrorDidOccur: { [weak workspace] message in
                guard let workspace, let accountID = activatingAccountID,
                    workspace.activeAccountId == accountID
                else { return }
                workspace.setBackgroundStatus(message)
            },
            // Auto-Read starts by itself only in the chat the person has in front of them.
            isConversationVisible: { [weak workspace, weak appLock] groupIdHex in
                guard let workspace, workspace.activeAccountId == activatingAccountID, appLock?.isLocked != true
                else { return false }
                return workspace.selectedChat?.id == groupIdHex && workspace.selectedConversationIsVisible()
            },
            isMessageHidden: { [weak workspace] groupIdHex, messageId in
                guard let workspace, let accountID = activatingAccountID else { return false }
                return workspace.hiddenMessageIds(accountId: accountID, groupIdHex: groupIdHex).contains(messageId)
            }
        )
        guard let scope = session.accountScope else { return }
        if scenePhase == .active {
            await session.updateProductAnalyticsActivity(.foreground)
        }

        let account = scope.account
        let chatListModel = scope.chatListModel
        // MDK names no peer for a direct chat either side left; the sidebar names it after the
        // peer the workspace remembered, as the open chat's header already does.
        chatListModel.rememberedDirectPeer = { [weak workspace] groupIdHex in
            workspace?.rememberedDirectPeer(groupIdHex: groupIdHex, accountId: account.id)
        }
        chatListModel.picturesRead = { [weak workspace, weak chatListModel] in
            guard let workspace, let chatListModel else { return }
            workspace.redrawChats(account: account, pictures: chatListModel.avatarBytesByReference)
        }
        await chatListModel.setSnapshotObserver { [weak workspace, weak chatListModel] reading in
            guard let workspace, let chatListModel else { return }
            await workspace.applyPresentedChatListSnapshot(
                reading.snapshot,
                account: reading.account,
                askedAt: reading.askedAt,
                avatarBytesByReference: chatListModel.avatarBytesByReference
            )
        }
        await synchronizeConversationProjection()
    }

    @MainActor
    private func synchronizeConversationProjection() async {
        await conversationProjection.synchronize(scope: session.accountScope, workspace: workspace)
    }
}

/// Tracks the single active `ConversationSnapshotPresenter` so switching chats (including
/// X → Y → X), clearing selection, or switching accounts invalidates the previous presenter
/// before a replacement can commit.
@MainActor
final class ConversationProjectionCoordinator {
    private var activePresenter: ConversationSnapshotPresenter?

    func invalidate() {
        activePresenter?.invalidate()
        activePresenter = nil
    }

    func synchronize(scope: AccountScope?, workspace: WorkspaceState) async {
        invalidate()
        guard let scope,
            let chat = workspace.selectedChat,
            workspace.activeAccountId == scope.account.id
        else {
            scope?.releaseSelectedConversation()
            await scope?.blockedUsers.setChangeObserver(nil)
            return
        }

        let model = scope.selectConversation(groupIdHex: chat.id)
        let account = scope.account
        let runtime = scope.runtime
        let avatarAssets = scope.avatarAssets
        let blockedUsers = scope.blockedUsers
        let presenter = ConversationSnapshotPresenter(
            account: account,
            groupIdHex: model.groupIdHex,
            runtime: runtime,
            workspace: workspace,
            loadAvatarAssets: {
                [weak avatarAssets, weak workspace, weak blockedUsers] snapshot in
                // Do not request an entire invitation or roster on a tap. Visible
                // profiles register their own automatic demand through the avatar view.
                let current = workspace?.selectedChat?.id == chat.id ? workspace?.selectedChat : chat
                let isPending = current?.pendingConfirmation ?? chat.pendingConfirmation
                let isHeld = LockdownModeMonitor.shared.isEnabled || isPending
                await avatarAssets?.load(
                    .conversation(
                        snapshot,
                        isHeldInvitation: isHeld,
                        blockedAccountIDs: blockedUsers?.knownBlockedAccountIDs
                    ))
            },
            avatarBytesByReference: { [weak avatarAssets] in
                avatarAssets?.bytesByReference ?? [:]
            },
            blockedAccountIDs: { [weak blockedUsers] in
                blockedUsers?.blockedAccountIDs ?? []
            },
            didPresent: { [weak model] messages in
                model?.translation.messagesDidLoad(messages)
            }
        )
        activePresenter = presenter
        let blockListAtFirstInstall = blockedUsers.knownBlockedAccountIDs
        await model.setSnapshotObserver { snapshot in
            await presenter.install(snapshot)
        }
        guard !presenter.isInvalidated,
            !Task.isCancelled,
            workspace.activeAccountId == account.id,
            workspace.selectedChat?.id == chat.id
        else {
            if activePresenter === presenter {
                invalidate()
            }
            return
        }
        await blockedUsers.setChangeObserver { [weak model] _ in
            await model?.presentAgain()
        }
        // A block list that loaded or changed before the observer above was attached reached no
        // one: present again, so avatars held while it was unknown are requested now.
        if blockedUsers.knownBlockedAccountIDs != blockListAtFirstInstall {
            await model.presentAgain()
        }
        guard !presenter.isInvalidated,
            !Task.isCancelled,
            workspace.activeAccountId == account.id,
            workspace.selectedChat?.id == chat.id
        else {
            if activePresenter === presenter {
                invalidate()
            }
            return
        }
        // `MessengerShellView` restores drafts on `.task(id: chat.id)` alone; calling the
        // idempotent/coalesced restore here also covers same-group account switches.
        await workspace.restoreComposerDraftIfNeeded(accountId: account.id, groupIdHex: chat.id)
    }
}

private struct WithheldFromReading: Equatable {
    let blocked: Set<String>?
    let hidden: Set<String>?
}

private struct ProfilesKey: Equatable {
    let runtime: ObjectIdentifier?
    let signedIn: [String]
}

/// Fences overlapping conversation snapshot presentations onto `WorkspaceState` for one open chat.
/// Task cancellation cannot replace `latestInstallGeneration` here because `install(_:)` is driven
/// concurrently by the window receive loop, user window commands (`page`/`jump`/`returnToLatest`),
/// `setSnapshotObserver`, a changed block list and a changed nickname on separate tasks that
/// interleave across avatar loads and off-main Markdown mapping.
@MainActor
final class ConversationSnapshotPresenter {
    private let account: AccountItem
    private let groupIdHex: String
    private let runtime: any MarmotRuntime
    private weak var workspace: WorkspaceState?
    private let loadAvatarAssets: @MainActor (ConversationWindowSnapshotFfi) async -> Void
    private let avatarBytesByReference: @MainActor () -> [String: AvatarBytesFfi]
    private let blockedAccountIDs: @MainActor () -> Set<String>
    /// Told the transcript's messages, oldest first, each time a window of this chat is shown.
    private let didPresent: @MainActor ([MessageItem]) -> Void
    private var latestInstallGeneration: UInt64 = 0
    private(set) var isInvalidated = false

    init(
        account: AccountItem,
        groupIdHex: String,
        runtime: any MarmotRuntime,
        workspace: WorkspaceState,
        loadAvatarAssets: @escaping @MainActor (ConversationWindowSnapshotFfi) async -> Void,
        avatarBytesByReference: @escaping @MainActor () -> [String: AvatarBytesFfi],
        blockedAccountIDs: @escaping @MainActor () -> Set<String>,
        didPresent: @escaping @MainActor ([MessageItem]) -> Void = { _ in }
    ) {
        self.account = account
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.workspace = workspace
        self.loadAvatarAssets = loadAvatarAssets
        self.avatarBytesByReference = avatarBytesByReference
        self.blockedAccountIDs = blockedAccountIDs
        self.didPresent = didPresent
    }

    func invalidate() {
        isInvalidated = true
        latestInstallGeneration &+= 1
    }

    func install(_ snapshot: ConversationWindowSnapshotFfi) async {
        guard !isInvalidated else { return }
        latestInstallGeneration &+= 1
        let generation = latestInstallGeneration
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self, !self.isInvalidated, let workspace = self.workspace else { return false }
            return self.latestInstallGeneration == generation
                && workspace.activeAccountId == self.account.id
                && workspace.selectedChat?.id == self.groupIdHex
        }
        guard let workspace, isCurrent() else { return }
        // The header's avatar too (`AvatarDemand.conversation`): a chat opened from search or a
        // notification may have no chat-list row whose retained asset the toolbar could draw.
        await loadAvatarAssets(snapshot)
        guard isCurrent() else { return }
        let timelineRecords = BlockedConversationPresentation.timelineRecords(
            snapshot: snapshot,
            blockedAccountIDs: blockedAccountIDs()
        )
        let page = TimelinePageFfi(
            messages: timelineRecords,
            hasMoreBefore: snapshot.hasMoreBefore,
            hasMoreAfter: snapshot.hasMoreAfter
        )
        let mentionNames = snapshot.mentionNames(
            activeAccount: account,
            nicknames: workspace.activeContactNicknames,
            npubForAccountIdHex: { runtime.npub(accountIdHex: $0) }
        )
        await workspace.applyTimelineWindow(
            page,
            groupIdHex: groupIdHex,
            account: account,
            client: runtime,
            preparedSenderProfiles: snapshot.senderProfiles(
                activeAccount: account,
                nicknames: workspace.activeContactNicknames,
                avatarBytesByReference: avatarBytesByReference()
            ),
            preparedMentionNames: mentionNames,
            preparedReactions: snapshot.preparedReactions(activeAccountIdHex: account.accountIdHex),
            // The transcript marks read from the messages it reports on screen.
            marksLatestRowRead: false,
            shouldCommit: isCurrent
        )
        // A window that was superseded while it was prepared was never shown.
        guard isCurrent() else { return }
        didPresent(workspace.transcript.messages)
    }
}

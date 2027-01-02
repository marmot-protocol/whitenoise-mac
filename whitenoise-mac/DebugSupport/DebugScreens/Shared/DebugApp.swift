// coverage:ignore-file
//
//  DebugApp.swift
//
//  A whole White Noise over made-up data: the app's own workspace, session and coordinators on
//  `FakeMarmotRuntime`, put together as `whitenoise_macApp` puts them together. When that wiring
//  changes there, it changes here too.
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    @Observable
    final class DebugApp {
        let scenario: DebugScenario
        let runtime: FakeMarmotRuntime
        let workspace: WorkspaceState
        let session = SessionState()
        let settings: SettingsWindowCoordinator
        let mediaLibrary: MediaLibraryWindowCoordinator
        let appLock: AppLockController
        let addProfile = AddProfileSheetModel()
        let linkConfirmation = ExternalLinkConfirmationController()
        /// Custom…, dropped from Chat Info's timer button. The app opens it from a menu.
        let durationPanel = ChatInfoFloatingPanel()
        let durationPanelAnchor = ChatInfoPanelAnchorBox()

        // What a view starts with, where the app starts it empty or closed. The app's own views read these
        // from the environment.
        var initialMemberSearch: String?
        var initialComposeHighlight: String?
        var initialDraftPicture: GroupDraftPicture?
        var initialPollDraft: PollDraft?
        var initialImageZoom: ImageZoomState?
        var setupStepStart: AccountSetupStepStart?

        // Models a sheet would make for itself, made here so the state can go on using them.
        var imageSearchModel: WebImageSearchViewModel?
        var reportDraft: ReportMessageViewModel?
        var groupDraft: GroupInfoEditViewModel?

        // What the app gets from the Mac, or from its build.
        var dictationEngine: DictationEngine?
        var readAloudVoices = [ReadAloudVoice(identifier: "river", language: "en-GB")]
        var translationSettingsStore: (any MessageTranslationSettingsStoring)?
        var translationCatalog: MessageTranslationLanguageCatalog?
        var gifKey: String? = "debug-screens"
        var sidebarOfficials = OfficialAccounts.current
        var windowAppearsActive: Bool?
        var sidebarSearchKey: SidebarSearchKey?
        var sidebarMediaPolicy: MediaAutoDownloadPolicy?

        /// Makes the open chat's model with the state's own parts, before the app makes it with the usual ones.
        var prepareConversation: ((AccountScope, String) -> Void)?
        /// The files being dragged over the chat.
        @ObservationIgnored var fileDrag: DebugDrop?
        /// How large the window was before `resizeWindow`.
        @ObservationIgnored private(set) var sizeBefore: NSSize?
        /// The window it shows in, for what is found by scrolling.
        @ObservationIgnored weak var window: NSWindow?
        /// Its Settings window, when it is open.
        @ObservationIgnored weak var settingsWindow: NSWindow?
        @ObservationIgnored weak var deviceSheetAnchor: NSView?
        /// Its Media & Files window, when it is open.
        @ObservationIgnored weak var mediaLibraryWindow: NSWindow?
        /// Leaves the next profile signed in to waiting for its setup to load.
        @ObservationIgnored var holdsNextProfile = false
        /// Reads and sends kept in progress until the chat closes.
        @ObservationIgnored var heldChatReads: [BlockingFfiGate] = []
        @ObservationIgnored var heldChatActions: [AsyncFfiGate] = []

        @ObservationIgnored private let conversationProjection = ConversationProjectionCoordinator()
        @ObservationIgnored private var accountUpdate: Task<Void, Never>?
        @ObservationIgnored private var acting: Task<Void, Never>?
        private(set) var isFinished = false

        init(
            _ scenario: DebugScenario, appearance: AppearancePreference = .system, language: AppLanguage = .system
        ) {
            self.scenario = scenario
            let profiles: [AccountSummaryFfi]
            if case .signedOut = scenario.start {
                profiles = scenario.profiles ?? []
            } else {
                profiles = scenario.profiles ?? [DebugFixtures.account]
            }
            runtime = DebugFixtures.makeRuntime(accounts: profiles)
            if case .chats = scenario.start, let owner = profiles.first {
                DebugChats.install(on: runtime, for: owner)
            }
            var failure: MarmotKitError?
            if case .launching(let reason) = scenario.start { failure = reason }
            workspace = DebugFixtures.makeWorkspace(
                runtime: runtime, failure: failure, appearance: appearance, language: scenario.language ?? language,
                imageLoader: scenario.imageLoader?())
            workspace.isOffline = scenario.isOffline
            settings = SettingsWindowCoordinator(workspace: workspace)
            settings.loginController = LaunchAtLoginController(service: DebugLaunchAtLoginService())
            settings.speechModelStatus = .unknown
            appLock = AppLockController(
                preference: workspace.preferences.appLock, authenticator: scenario.ownerAuthenticator)
            settings.installAppLockGuard { [weak appLock] page in
                guard let appLock, appLock.isLocked else { return false }
                appLock.enqueueOrOpenSettings(page: page) { _ in }
                return true
            }
            settings.installAddProfileAction { [weak workspace, addProfile] in
                if let workspace { addProfile.begin(in: workspace) }
            }
            mediaLibrary = MediaLibraryWindowCoordinator(workspace: workspace)
            mediaLibrary.installDictationCanceller { [weak session] in
                session?.accountScope?.selectedConversationModel?.dictation.cancel(restoringDraft: true)
            }
            mediaLibrary.installAppLockGuard { [weak appLock] in appLock?.isLocked == true }
            appLock.installHandlers(
                onDidLock: { [weak self] in self?.didLock() },
                onDidUnlock: { [weak self] in
                    if let window = self?.window { ConversationWindowIdentity.coveredByViewer.remove(window) }
                },
                onReplayDeepLink: { [weak workspace, weak session] url in
                    workspace?.handleDeepLinkURL(url) { session?.chatLinkNotice.present() }
                },
                onReplayNotificationResponse: { _ in },
                onReplaySettingsOpen: { [weak settings] in settings?.open(at: $0) })
        }

        // MARK: - Opening

        /// Opens the app at the state's starting point.
        func open() async {
            // Opening clears the app's temporary media, and in a preview that is White Noise Dev's.
            guard AppLaunchConfiguration.isRunningUnderTest else {
                isFinished = true
                return
            }
            switch scenario.start {
            case .chats, .noChats:
                scenario.prepare(self)
                await workspace.bootstrap()
            case .signedOut:
                await workspace.bootstrap()
                scenario.prepare(self)
            case .setup:
                // Signed in from Welcome. That leaves the app on its card until setup is done, where a
                // launch would go on to the chats.
                let profiles = runtime.storedAccounts
                runtime.storedAccounts = []
                await workspace.bootstrap()
                runtime.storedAccounts = profiles
                _ = try? await workspace.accountRoster.reload(from: runtime)
                workspace.restoreOrSelectFirstAccount()
                scenario.prepare(self)
            case .launching(let failure):
                scenario.prepare(self)
                if failure != nil { await workspace.bootstrap() }
                return
            }
            reconcileAppLock()
            await synchronizeAccountScope()
            await scenario.arrange(self)
            // Nobody is watching yet for a profile that signed out.
            if workspace.activeAccountId != session.accountScope?.account.id { await synchronizeAccountScope() }
        }

        /// The window is on screen: do what the user would.
        func begin() {
            guard !isFinished, acting == nil else { return }
            // Opening the step again starts it as the app does.
            setupStepStart = nil
            acting = Task { [weak self, act = scenario.act] in
                if let self { await act(self) }
            }
        }

        // Settings can reuse its content view even after the user closes its window.
        func removeDeviceSheetAnchor() {
            deviceSheetAnchor?.removeFromSuperview()
            deviceSheetAnchor = nil
        }

        /// Stops everything the state started and lets go of anything it holds open.
        func finish() {
            guard !isFinished else { return }
            isFinished = true
            removeDeviceSheetAnchor()
            durationPanel.close()
            reportDraft = nil
            groupDraft = nil
            runtime.groupAvatarUpdateGate.release()
            fileDrag?.draggingPasteboard.releaseGlobally()
            fileDrag = nil
            acting?.cancel()
            accountUpdate?.cancel()
            // What was held goes on for a moment, up to opening the chats. Without a runtime that starts
            // nothing new.
            workspace.client = nil
            for gate in heldChatReads { gate.release() }
            for gate in heldChatActions { gate.release() }
            runtime.stickerSyncGate.release()
            runtime.composerActionGate.release()
            runtime.messageDraftReadGate.release()
            runtime.messageActionGate.release()
            runtime.groupInviteGate.release()
            runtime.createGroupGate.release()
            runtime.groupMutationGate.release()
            runtime.groupDetailsGate.release()
            runtime.installStickerPackGate.release()
            runtime.fetchStickerAssetGate.release()
            runtime.syncEmojiSetsGate.release()
            runtime.fetchEmojiSetAssetGate.release()
            runtime.installEmojiSetGate.release()
            runtime.loginGate.release()
            runtime.createIdentityGate.release()
            runtime.onboardingRunGate.release()
            runtime.deviceLinking.linkReplyGate.release()
            conversationProjection.invalidate()
            workspace.remoteSignerSignIn.reset()
            workspace.leaveActiveConversation()
            workspace.stopNotificationListener()
            workspace.cancelChatListReload()
            workspace.resetDepartedPeerSearches()
            Task { [session, acting, accountUpdate, root = runtime.storageRootPath] in
                await session.deactivate()
                await acting?.value
                await accountUpdate?.value
                await session.deactivate()
                try? FileManager.default.removeItem(atPath: root)
            }
        }

        // MARK: - What the app's scene does

        private func didLock() {
            if let window { ConversationWindowIdentity.coveredByViewer.add(window) }
            for window in [window, settingsWindow, mediaLibraryWindow].compactMap(\.self) {
                window.makeFirstResponder(nil)
                for sheet in window.sheets { window.endSheet(sheet) }
            }
            workspace.cancelVoiceRecording()
            session.accountScope?.readAloud.appDidLock()
            guard let conversation = session.accountScope?.selectedConversationModel else { return }
            conversation.dictation.cancel(restoringDraft: true)
            conversation.voicePlayback.stop()
            conversation.playbackFocus.yieldAll()
        }

        func reconcileAppLock() {
            appLock.reconcileSignedInAccounts(
                workspace.signedInAccounts, activeAccountId: workspace.activeAccountId, phase: workspace.phase)
        }

        func accountDidChange() {
            accountUpdate?.cancel()
            accountUpdate = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await self?.synchronizeAccountScope()
            }
        }

        func synchronizeConversationProjection() async {
            guard !isFinished else { return }
            if let prepareConversation, let scope = session.accountScope, let chat = workspace.selectedChat {
                prepareConversation(scope, chat.id)
            }
            if let dictationEngine, let chat = workspace.selectedChat {
                _ = session.accountScope?.conversationModel(groupIdHex: chat.id, dictationEngine: dictationEngine)
            }
            await conversationProjection.synchronize(scope: session.accountScope, workspace: workspace)
        }

        /// `whitenoise_macApp.synchronizeAccountScope()`, for this workspace.
        private func synchronizeAccountScope() async {
            guard !isFinished, !holdsNextProfile else { return }
            conversationProjection.invalidate()
            let activatingAccountID = workspace.activeAccountId
            await session.activate(
                account: workspace.activeAccount,
                runtime: workspace.client,
                connectivityAvailable: !workspace.isOffline,
                preferences: workspace.preferences,
                translationSettingsStore: translationSettingsStore,
                translationCatalog: translationCatalog,
                ownerAuthenticator: scenario.ownerAuthenticator,
                relayListsDidChange: { [weak workspace] in
                    guard let workspace, let accountID = activatingAccountID else { return }
                    workspace.peerProfileLookupRelaysByAccountId[accountID] = nil
                },
                attachmentsDidChange: { [weak workspace] in
                    await workspace?.clearMediaCache(includeLinkPreviews: false)
                },
                removeAccount: DeleteProfileRemoval.remover(for: workspace, session: session),
                groupDisbandHooks: GroupDisbandHooks(
                    isOtherGroupCommitInFlight: { [weak workspace] in workspace?.hasInFlightGroupCommit ?? false },
                    groupDetailsDidChange: { [weak workspace] in await workspace?.reloadSelectedGroupDetails() },
                    chatListDidChange: { [weak workspace] in await workspace?.reloadChats(forceFreshSnapshot: true) }
                ),
                chatsDidChange: { [weak workspace] changes in
                    guard let workspace, let accountID = activatingAccountID else { return }
                    for groupIdHex in changes.deletedGroupIds {
                        workspace.purgeHiddenMessages(accountId: accountID, groupIdHex: groupIdHex)
                    }
                    guard workspace.activeAccountId == accountID else { return }
                    if let open = workspace.groupDetailsSnapshot?.groupIdHex, changes.removedGroupIds.contains(open) {
                        workspace.closeGroupDetails()
                    }
                    if case .chat(let open) = workspace.selection, changes.deletedGroupIds.contains(open) {
                        workspace.leaveActiveConversation()
                        workspace.selection = nil
                    }
                    await workspace.reloadChats(forceFreshSnapshot: true)
                },
                chatWasDeleted: { [weak workspace] groupIdHex in
                    guard let workspace, let accountID = activatingAccountID else { return }
                    await ChatDeletion.cleanUp(after: groupIdHex, accountId: accountID, in: workspace)
                },
                globalMessageSearchScopes: { [weak workspace] in
                    guard let workspace, let accountID = activatingAccountID, workspace.activeAccountId == accountID
                    else { return [] }
                    return workspace.activeChats.map { chat in
                        GlobalMessageSearchScope(
                            groupId: chat.id, title: chat.title,
                            hiddenMessageIDs: workspace.hiddenMessageIds(accountId: accountID, groupIdHex: chat.id))
                    }
                },
                globalMessageSearchNicknames: { [weak workspace] in workspace?.activeContactNicknames ?? .none },
                openAttachmentSource: { [weak workspace, weak mediaLibrary] groupIdHex, messageIdHex in
                    guard workspace?.activeAccountId == activatingAccountID else { return }
                    _ = mediaLibrary?.openAttachmentSource(groupIdHex: groupIdHex, messageIdHex: messageIdHex)
                },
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
                isConversationVisible: { [weak workspace, weak appLock] groupIdHex in
                    guard let workspace, workspace.activeAccountId == activatingAccountID, appLock?.isLocked != true
                    else { return false }
                    return workspace.selectedChat?.id == groupIdHex && workspace.selectedConversationIsVisible()
                },
                isMessageHidden: { [weak workspace] groupIdHex, messageId in
                    guard let workspace, let accountID = activatingAccountID else { return false }
                    return workspace.hiddenMessageIds(accountId: accountID, groupIdHex: groupIdHex).contains(messageId)
                },
                readAloudSystem: ReadAloudSystem(
                    makeSpeaker: { QuietChatSpeaker() }, voices: { [readAloudVoices] in readAloudVoices },
                    makeMediaControls: { nil })
            )
            guard let scope = session.accountScope else { return }
            let account = scope.account
            let chatListModel = scope.chatListModel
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
                    reading.snapshot, account: reading.account, askedAt: reading.askedAt,
                    avatarBytesByReference: chatListModel.avatarBytesByReference)
            }
            await synchronizeConversationProjection()
        }

        // MARK: - For the states

        /// Something the app reads, kept waiting until the state is left.
        func holdRead() -> BlockingFfiGate {
            let gate = BlockingFfiGate()
            hold(gate)
            return gate
        }

        /// Something the app does, kept waiting until the state is left.
        func holdAction() -> AsyncFfiGate {
            let gate = AsyncFfiGate()
            hold(gate)
            return gate
        }

        /// Always this way: a gate held as the state is being left has to open at once, or it never does.
        func hold(_ gate: BlockingFfiGate) {
            gate.isEnabled = true
            heldChatReads.append(gate)
            if isFinished { gate.release() }
        }

        func hold(_ gate: AsyncFfiGate) {
            gate.isEnabled = true
            heldChatActions.append(gate)
            if isFinished { gate.release() }
        }

        /// The open chat's model, once it has one.
        var chatModel: ConversationViewModel? { session.accountScope?.selectedConversationModel }

        /// The newest message, once the chat shows its messages.
        func lastMessage() async -> MessageItem? {
            await wait {
                self.hasLoadedChat && self.chatModel?.visibleMessageIds.isEmpty == false
                    && !self.workspace.transcript.messages.isEmpty
            }
            return Task.isCancelled ? nil : workspace.transcript.messages.last
        }

        /// A copied mark stays for as long as its state is open.
        static let copyConfirmationDuration = Duration.seconds(86_400)

        /// Gives the app window another size until the state is left.
        func resizeWindow(width: CGFloat, height: CGFloat) {
            if sizeBefore == nil { sizeBefore = window?.contentView?.frame.size }
            window?.setContentSize(NSSize(width: width, height: height))
        }

        var onboarding: OnboardingCoordinator? { session.accountScope?.onboarding }

        func wait(until condition: () -> Bool) async {
            while !Task.isCancelled, !condition() {
                try? await Task.sleep(for: .milliseconds(30))
            }
        }

        /// Whose chats they are: the profile the app opens on.
        var owner: AccountSummaryFfi { scenario.profiles?.first ?? DebugFixtures.account }

        /// Adds a chat, or puts it in place of the usual one with its number. For `prepare`.
        func add(_ chat: DebugChat) { DebugChats.add(chat, on: runtime, for: owner) }

        /// Changes the open chat's own record. For `prepare`: the app reads it once it opens.
        func changeOpenChat(_ change: (inout AppGroupRecordFfi) -> Void) {
            guard var details = runtime.groupDetailsById[DebugFixtures.groupIdHex] else { return }
            change(&details.group)
            runtime.installGroupDetailsRecord(details)
        }

        /// Changes what the open chat shows. For `prepare`: the app reads it once it opens.
        func changeOpenConversation(_ change: (inout ConversationWindowSnapshotFfi) -> Void) {
            guard var snapshot = runtime.conversationWindowInitialSnapshots[DebugFixtures.groupIdHex] else { return }
            change(&snapshot)
            runtime.conversationWindowInitialSnapshots[DebugFixtures.groupIdHex] = snapshot
        }

        /// Opens the chat a state is about, as clicking it does. For `arrange`, where the app itself would
        /// open another: a chat that can’t be written to any more is listed under Left.
        func selectChat() async {
            guard let chat = workspace.activeChats.first(where: { $0.id == DebugFixtures.groupIdHex }) else { return }
            workspace.selectChat(chat)
            await synchronizeConversationProjection()
        }

        /// Sends a text to the open chat, and has it fail as a real one does.
        func failMessage(_ text: String, with error: MarmotKitError = .NoUsableRelay) async {
            guard let account = workspace.activeAccount, let chat = workspace.selectedChat else { return }
            runtime.sendTextError = error
            await workspace.outgoingMessages.send(
                PendingOutgoingMessage(text: text), to: chat.id, from: account, client: runtime
            ).value
            runtime.sendTextError = nil
        }

        /// The open chat, once the app shows it.
        func openConversation() async -> ConversationViewModel? {
            await wait { self.session.accountScope?.selectedConversationModel?.snapshot != nil }
            return session.accountScope?.selectedConversationModel
        }

        /// Whether the chat with number 0 is open and all its messages are read.
        var hasLoadedChat: Bool {
            let chat = session.accountScope?.selectedConversationModel
            let messages = runtime.conversationWindowInitialSnapshots[DebugFixtures.groupIdHex]?.messages.count
            return workspace.selectedChat?.id == DebugFixtures.groupIdHex && messages != nil
                && chat?.snapshot?.messages.count == messages
        }

        /// Opens Chat Info for the open chat, as clicking its name does, and scrolls down it for a state
        /// that shows at its end.
        func openChatInfo(scrollingToEnd: Bool = false) async {
            await wait { self.workspace.selectedChat != nil }
            guard let chat = workspace.selectedChat else { return }
            await workspace.showGroupDetails(for: chat)
            guard scrollingToEnd else { return }
            // The pane slides in, then fills up.
            var height: CGFloat = 0
            var steadyLooks = 0
            for _ in 0..<100 where steadyLooks < 12 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                guard let list = chatInfoList else { continue }
                list.scroll(NSPoint(x: 0, y: list.bounds.maxY))
                steadyLooks = list.bounds.height == height ? steadyLooks + 1 : 0
                height = list.bounds.height
            }
        }

        /// Whether the end of Chat Info can be seen.
        var showsEndOfChatInfo: Bool {
            guard let list = chatInfoList else { return false }
            return list.bounds.height > 0 && list.visibleRect.maxY >= list.bounds.maxY - 1
        }

        /// Bring the newly revealed rows into view after a disclosure changes the height.
        func scrollChatInfo(by distance: CGFloat) async {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let list = chatInfoList else { return }
            list.scroll(NSPoint(x: 0, y: list.visibleRect.minY + distance))
        }

        /// What scrolls in Chat Info: the outermost list in the window's trailing half.
        private var chatInfoList: NSView? {
            guard let content = window?.contentView else { return nil }
            var views = [content]
            while !views.isEmpty {
                let view = views.removeFirst()
                if let scroll = view as? NSScrollView,
                    scroll.convert(scroll.bounds, to: content).minX > content.bounds.midX
                {
                    return scroll.documentView
                }
                views += view.subviews
            }
            return nil
        }
    }

    /// The app window's content for one state: the app's real main window, kept up to date the way
    /// `whitenoise_macApp` keeps its own.
    struct DebugAppContent: View {
        let app: DebugApp

        var body: some View {
            let content = ContentView(
                externalLinkConfirmation: app.linkConfirmation, settings: app.settings,
                addProfile: app.addProfile, appLock: app.appLock, mediaLibrary: app.mediaLibrary,
                mediaPolicy: app.sidebarMediaPolicy)
            Group {
                if let surround = app.scenario.surround { surround(app, content) } else { content }
            }
            .transformEnvironment(\.appearsActive) { active in
                if let override = app.windowAppearsActive { active = override }
            }
            .environment(\.durationPanelAnchor, app.durationPanelAnchor)
            .environment(\.initialMemberSearch, app.initialMemberSearch)
            .environment(\.initialComposeHighlight, app.initialComposeHighlight)
            .environment(\.accountSetupStepStart, app.setupStepStart)
            .environment(\.initialPollDraft, app.initialPollDraft)
            .environment(\.initialImageZoom, app.initialImageZoom)
            .environment(\.sidebarSearchKey, app.sidebarSearchKey)
            .environment(\.officialAccounts, app.sidebarOfficials)
            .environment(\.composerGIFKey, app.gifKey)
            .environment(\.copyConfirmationDuration, DebugApp.copyConfirmationDuration)
            .environment(app.workspace)
            .environment(app.session)
            .modifier(DebugAppUpdates(app: app))
            .modifier(DebugReadingUpdates(app: app))
        }
    }

    /// The window between two states, at the size the app opens in.
    struct DebugEmptyWindow: View {
        var body: some View {
            Color.clear.frame(minWidth: 940, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
        }
    }

    /// Mirror the app scene when the message being read disappears from this Mac.
    private struct DebugReadingUpdates: ViewModifier {
        let app: DebugApp

        func body(content: Content) -> some View {
            let scope = app.session.accountScope
            let hidden = scope.flatMap { scope in
                scope.readAloud.passage.map {
                    app.workspace.hiddenMessageIds(accountId: scope.account.id, groupIdHex: $0.groupIdHex)
                }
            }
            content
                .onChange(of: app.workspace.deletingChatId) { _, deleting in
                    if let deleting { scope?.readAloud.conversationIsUnavailable(groupIdHex: deleting) }
                }
                .onChange(of: scope?.blockedUsers.knownBlockedAccountIDs) { scope?.readAloud.recheckSources() }
                .onChange(of: hidden) { scope?.readAloud.recheckSources() }
        }
    }

    private struct DebugAppUpdates: ViewModifier {
        let app: DebugApp

        func body(content: Content) -> some View {
            let workspace = app.workspace
            let session = app.session
            content
                .onChange(of: workspace.phase) {
                    app.settings.synchronize()
                    app.mediaLibrary.synchronize()
                    app.addProfile.synchronize(with: workspace)
                    app.reconcileAppLock()
                    if workspace.phase == .ready, session.needsScope(forAccountId: workspace.activeAccount?.id) {
                        app.accountDidChange()
                    }
                }
                .onChange(of: workspace.showsMessengerChrome) {
                    app.settings.synchronize()
                    app.mediaLibrary.synchronize()
                }
                .onChange(of: workspace.isOffline) { session.updateConnectivity(available: !workspace.isOffline) }
                .onChange(of: workspace.developerMode) { app.settings.synchronize() }
                .onChange(of: workspace.signedInAccounts.map(\.id)) {
                    app.settings.synchronize()
                    app.mediaLibrary.synchronize()
                    app.addProfile.synchronize(with: workspace)
                    app.reconcileAppLock()
                }
                .onChange(of: workspace.activeAccountId) {
                    app.settings.synchronize()
                    app.mediaLibrary.synchronize()
                    app.reconcileAppLock()
                    app.accountDidChange()
                }
                .onChange(of: workspace.accounts.filter(\.unlinked).map(\.accountIdHex), initial: true) {
                    session.deviceUnlinks.remind(about: workspace.accounts)
                }
                .task(id: workspace.selectedChat?.id) { await app.synchronizeConversationProjection() }
                .task {
                    await session.deviceUnlinks.observe(app.runtime) { [weak workspace] accountID in
                        guard let workspace else { return }
                        await AccountExit.leaveSignedOutAccount(accountIdHex: accountID, in: workspace)
                    }
                }
                .task(id: workspace.signedInAccounts.map(\.id)) {
                    await session.linkRequests.observe(
                        app.runtime,
                        accounts: { [weak workspace] in workspace?.signedInAccounts ?? [] },
                        noticeStore: session.linkedDevicesNoticeStore(for: app.runtime),
                        requestLedger: DeviceLinkRequestLedger(defaults: workspace.preferences.defaults)
                    )
                }
        }
    }

    private final class QuietChatSpeaker: ReadAloudSpeaking {
        var onUtteranceFinished: ((Int) -> Void)?
        func speak(_ text: String, voiceIdentifier: String?, token: Int) {}
        func pause() {}
        func resume() {}
        func stop() {}
    }

    #Preview("Between two states") {
        DebugEmptyWindow()
    }

    #Preview("Starting") {
        DebugAppContent(app: DebugApp(DebugScenario(start: .launching(failure: nil))))
    }
#endif

import MarmotKit
import SwiftUI

struct MessengerShellView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The shared-media viewer, drawn over the whole window rather than the pane that opened it.
    @State private var mediaViewer = SharedMediaViewerHost()

    @State private var isDeletingMessageSelection = false
    @State private var sidebarComposerEditor = SidebarSelectionComposerEditor()
    @State private var showsSidebarSelection = false

    let settings: SettingsWindowCoordinator
    let addProfile: AddProfileSheetModel
    var mediaLibrary: MediaLibraryWindowCoordinator? = nil

    /// Add Profile is a sheet over this window, so what it was opened from stays underneath.
    private var isCoveredByAddProfile: Bool {
        addProfile.isPresented(in: workspace)
    }

    /// The Add Profile sheet carries its own offline notice, so this window's steps aside while the
    /// sheet is up: two at once read as a duplicate.
    private var showsOfflineNotice: Bool {
        workspace.isOffline && !isCoveredByAddProfile
    }

    private var showsChatsUnderAddProfile: Bool {
        addProfile.coversOrigin(in: workspace) && workspace.activeAccount?.signedOut == false
    }

    /// The chat list can't be hidden for now (M-19): with no sidebar toggle and no View › Show
    /// Sidebar, a collapse the split view reports (a divider dragged to the edge, a narrowed
    /// window) would leave nothing to bring it back, so the columns always read as all shown.
    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { .all },
            set: { _ in }
        )
    }

    /// Settings counts as the screen in view while its window is open for this account, so opening
    /// it records `.settings` and closing it records the chat screen again, as when Settings
    /// replaced the conversation in this window.
    private var isShowingSettings: Bool {
        settings.isPresented(in: session.accountScope)
    }

    var body: some View {
        let isCardWindow = OnboardingView.isCardWindow(workspace, addProfile: addProfile)
        let statusBanner = BackgroundStatusBanner(chatLinkNotice: session.chatLinkNotice)
        let batchEscape = sidebarSelectionEscape
        Group {
            if workspace.showsMessengerChrome || showsChatsUnderAddProfile {
                NavigationSplitView(columnVisibility: sidebarVisibility) {
                    ChatListDrawerView(
                        model: session.accountScope?.chatListModel,
                        historyNotices: session.accountScope?.historyNotices,
                        recoveryStatus: session.accountScope?.recoveryStatus,
                        selection: session.accountScope?.chatListSelection,
                        chatNotifications: session.accountScope?.chatNotifications,
                        search: session.accountScope?.chatListSearch,
                        globalSearch: session.accountScope?.globalMessageSearch,
                        attentionModel: session.accountScope?.attentionModel,
                        deviceLinking: session.accountScope?.deviceLinking,
                        otherProfileLinkRequests: session.linkRequests.requests(
                            excluding: workspace.activeAccount?.accountIdHex,
                            accounts: workspace.signedInAccounts,
                            requestLedger: DeviceLinkRequestLedger(defaults: workspace.preferences.defaults)
                        ),
                        onReviewOtherProfileLinkRequest: { request in
                            if let account = workspace.signedInAccounts.first(where: {
                                $0.accountIdHex.lowercased() == request.accountIdHex
                            }) {
                                if request.hasRepeatedRequests {
                                    session.requestRepeatedLinkRequestsAction(
                                        forAccountIdHex: request.accountIdHex)
                                } else {
                                    session.requestLinkPromptReview(forAccountIdHex: request.accountIdHex)
                                }
                                workspace.selectAccount(account)
                            }
                        },
                        onOpenSettings: { settings.open() },
                        onAddProfile: { addProfile.begin(in: workspace) },
                        onOpenDevicesSettings: { settings.open(at: .devices) },
                        onOpenGlobalSearchResult: { result, query in
                            session.accountScope?.globalMessageSearch.openResult(
                                result, query: query,
                                onOpenFromCoveredComposer: {
                                    if workspace.isNewChatComposerVisible { workspace.closeNewChatComposer() }
                                }
                            ) { result, searchQuery in
                                await workspace.openGlobalMessageSearchResult(
                                    result, searchQuery: searchQuery)
                            }
                        }
                    )
                    // For now one fixed width that can't be resized, collapsed or hidden (M-19). The
                    // stored drawer width is left as it is; nothing writes it while the column is fixed.
                    // Minimum, ideal and maximum all pinned, and the AppKit split item too: on
                    // macOS 26 the single-value form left the column free to grow past 300 pt.
                    .navigationSplitViewColumnWidth(
                        min: MessagesLayout.chatListColumnWidth,
                        ideal: MessagesLayout.chatListColumnWidth,
                        max: MessagesLayout.chatListColumnWidth
                    )
                    .background(SplitColumnThicknessPin(width: MessagesLayout.chatListColumnWidth))
                    .toolbar(removing: .sidebarToggle)
                } detail: {
                    DetailPaneView(
                        settings: settings, addProfile: addProfile,
                        isDeletingMessageSelection: $isDeletingMessageSelection
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if showsOfflineNotice {
                            OfflineNoticeBubble()
                                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
            } else {
                DetailPaneView(
                    settings: settings, addProfile: addProfile,
                    isDeletingMessageSelection: $isDeletingMessageSelection
                )
                .environment(\.onboardingStatusBanner, isCardWindow ? statusBanner : nil)
                .onboardingCardWindow(
                    isPresented: isCardWindow, isStarting: workspace.phase == .bootstrapping,
                    isCovered: isCoveredByAddProfile
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    // The standalone card lays the bubble out under its own header.
                    if showsOfflineNotice && !isCardWindow {
                        OfflineNoticeBubble()
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .background {
                    // None while the window is the onboarding card: the card's rounded corners
                    // are the window's, and a background would square them off (M-108).
                    if !isCardWindow {
                        MessagesWindowBackground()
                    }
                }
            }
        }
        // Over the split view — chat list, conversation and inspector alike — and under the
        // banners and toasts below, so a save started from the viewer confirms itself over it.
        .disabled(mediaViewer.content != nil)
        .overlay { SharedMediaViewerLayer(host: mediaViewer) }
        // The viewer covers the window's toolbar and buttons too, so they step aside while it is up.
        .sharedMediaViewerWindowChrome(mediaViewer)
        // Through the environment rather than each pane's initialiser, so every conversation in this
        // window opens the same viewer however it was built.
        .environment(mediaViewer)
        .onChange(of: mediaLibrary.map(ObjectIdentifier.init), initial: true) { _, _ in
            mediaLibrary?.installMainViewerDismisser {
                mediaViewer.dismiss()
            }
        }
        .onChange(of: workspace.pendingMessageNavigation?.requestId) { _, requestId in
            if requestId != nil {
                mediaViewer.dismiss()
            }
        }
        // A dismissible, transient failure keeps floating over the content instead of
        // shifting the transcript down and back up for a few seconds.
        .overlay(alignment: .top) {
            ZStack {
                if !isCardWindow { statusBanner }
            }
            .onChange(of: workspace.pendingDeepLink?.reference) { _, reference in
                if reference == nil { session.chatLinkNotice.dismiss() }
            }
            .onChange(of: workspace.backgroundStatus) { _, status in
                // A startup warning can arrive before Welcome has shown the queued link.
                if status != nil, session.chatLinkNotice.presentation == .presented {
                    session.chatLinkNotice.dismiss()
                }
            }
        }
        .onPreferenceChange(VisibleSidebarSelectionKey.self) { showsSidebarSelection = $0 }
        .environment(\.sidebarSelectionEscape, batchEscape)
        .onExitCommand(perform: batchEscape.map { action in { action.perform() } })
        .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: showsOfflineNotice)
        // Above the conversation pane rather than inside it, so a notice shows over the image
        // gallery, which is an overlay on the transcript, and a download that finishes after the
        // user has moved to another chat still reports.
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
                TranslationDownloadToast(model: session.accountScope?.translationDownloads)
                MediaDownloadToast(model: session.accountScope?.mediaDownloadNotices)
                ModerationReportToast(reporter: session.accountScope?.moderationReporter)
                RefusedIntentToast(model: session.accountScope?.refusedIntents)
            }
        }
        .focusedSceneValue(
            \.messengerCommands,
            (mediaViewer.content == nil ? workspace.activeAccountId : nil).map {
                MessengerCommandContext(
                    workspace: workspace,
                    accountID: $0,
                    chatNotifications: session.accountScope?.chatNotifications,
                    selectedConversation: { session.accountScope?.selectedConversationModel },
                    onSearchAllMessages: openSidebarGlobalSearch,
                    isComposerCovered: { session.accountScope?.globalMessageSearch.coversComposer == true },
                    onUncoverComposer: {
                        SidebarGlobalSearchViewModel.uncoverComposer(
                            in: workspace, globalSearch: session.accountScope?.globalMessageSearch)
                    },
                    isMessengerWindowTarget: {
                        mediaViewer.content == nil && MessengerCommandContext.acceptsCommandsInKeyWindow()
                    }
                )
            }
        )
        // Settings used to replace the composer, whose dictation bar cancels on disappear. The chat
        // now stays mounted behind the Settings window, so end dictation the same way when it
        // opens; words spoken into Settings must not land in the draft.
        .onChange(of: settings.isPresented) { _, presented in
            if presented { session.accountScope?.selectedConversationModel?.dictation.cancel(restoringDraft: true) }
        }
        // Covered by Add Profile, the chats stay mounted; stop what the full-window welcome ended
        // by unmounting them: dictation into the draft, and bulk selection with its Done out of reach.
        .onChange(of: isCoveredByAddProfile) { _, covered in
            guard covered else { return }
            session.accountScope?.selectedConversationModel?.dictation.cancel(restoringDraft: true)
            session.accountScope?.chatListSelection.end()
        }
        .onChange(of: workspace.showsMessengerChrome) { _, shows in
            if !shows { session.accountScope?.globalMessageSearch.dismiss() }
        }
        .background {
            GlobalSearchVisibleChatsObserver(
                workspace: workspace,
                globalSearch: session.accountScope?.globalMessageSearch
            )
            ProductScreenAnalyticsObserver(
                workspace: workspace,
                session: session,
                isShowingSettings: isShowingSettings
            )
        }
    }

    /// An unhandled Escape in either pane clears the sidebar selection. Focused commands in an
    /// overlay, a search field, or the composer get the first chance to handle it.
    private var sidebarSelectionEscape: SidebarSelectionEscape? {
        guard let scope = session.accountScope else { return nil }
        let selection = scope.chatListSelection
        guard showsSidebarSelection, selection.isActive, !isCoveredByAddProfile else { return nil }

        return SidebarSelectionEscape(editor: sidebarComposerEditor) {
            guard session.accountScope === scope, selection.isActive else { return false }
            if sidebarComposerEditor.isVisible, !workspace.isTimelineSelectionMode {
                if workspace.editingMessageContext != nil {
                    guard !workspace.isSending else { return false }
                    workspace.cancelEditingMessage()
                    return true
                }
                if workspace.replyDraftContext != nil {
                    guard !workspace.isSending else { return false }
                    workspace.cancelReply()
                    return true
                }
                if workspace.isRecordingVoiceMessage {
                    guard let conversation = scope.selectedConversationModel else { return false }
                    Task { await conversation.attempt { await workspace.finishVoiceRecording() } }
                    return true
                }
            }
            guard !selection.isBusy else { return false }
            selection.end()
            return true
        }
    }

    private func openSidebarGlobalSearch() {
        SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: session.accountScope?.globalMessageSearch)
    }
}

/// Synchronizes active chat membership with sidebar global search in a zero-size observer leaf so
/// chat row updates (preview, unread count, timestamp) never invalidate `MessengerShellView` or
/// rebuild its `NavigationSplitView`, and allocates nothing while global search is inactive.
struct GlobalSearchVisibleChatsObserver: View {
    let workspace: WorkspaceState
    let globalSearch: SidebarGlobalSearchViewModel?

    var body: some View {
        if let globalSearch, globalSearch.isActive {
            GlobalSearchActiveChatsSync(workspace: workspace, globalSearch: globalSearch)
        }
    }
}

private struct GlobalSearchActiveChatsSync: View {
    let workspace: WorkspaceState
    let globalSearch: SidebarGlobalSearchViewModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: Set(workspace.activeChats.map(\.id))) { oldIds, newIds in
                guard oldIds != newIds else { return }
                globalSearch.handleVisibleChatsChanged(visibleGroupIds: newIds)
            }
    }
}

/// Records the active screen for product analytics in a zero-size observer leaf so reading
/// `workspace.selectedChat` (which changes with every update of the open chat) never invalidates
/// `MessengerShellView`.
struct ProductScreenAnalyticsObserver: View {
    let workspace: WorkspaceState
    let session: SessionState
    let isShowingSettings: Bool

    private var productScreen: ProductScreen? {
        guard workspace.phase == .ready, workspace.activeAccount != nil else { return nil }
        if isShowingSettings { return .settings }
        return workspace.selectedChat == nil ? .inbox : .conversation
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: productScreen) {
                guard let productScreen else { return }
                session.accountScope?.productAnalytics.record(.screen(productScreen))
            }
    }
}

private struct DetailPaneView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let settings: SettingsWindowCoordinator
    let addProfile: AddProfileSheetModel

    /// Under the Add Profile sheet the pane keeps what it showed before: the chats, or the profile
    /// chooser it was opened from.
    ///
    /// Sign-out empties the account list a moment before the phase becomes `.onboarding`. Both draw
    /// the same `OnboardingView`: a second one would replace the card, and the window with it.
    private var shownPhase: WorkspaceState.Phase {
        let phase = addProfile.coversOrigin(in: workspace) ? .ready : workspace.phase
        return phase == .ready && workspace.signedInAccounts.isEmpty ? .onboarding : phase
    }

    /// After cancelling setup and signing in to a different account, the previous
    /// checkpoint can still be present until the app replaces its account scope.
    private var activeOnboarding: OnboardingCoordinator? {
        guard let scope = session.accountScope, scope.account.id == workspace.activeAccountId else { return nil }
        return scope.onboarding
    }

    @Binding var isDeletingMessageSelection: Bool

    var body: some View {
        Group {
            switch shownPhase {
            case .bootstrapping:
                StartupView()
                    .modifier(OnboardingEntryCard(isOffline: workspace.isOffline))
            case .onboarding:
                if addProfile.isPresented(in: workspace) {
                    // Once the origin changes, the active form or setup belongs to the sheet.
                    Color.clear
                } else {
                    OnboardingView(model: activeOnboarding, chatLinkNotice: session.chatLinkNotice)
                }
            case .failed(let message):
                FailureView(message: message)
                    .modifier(OnboardingEntryCard(isOffline: workspace.isOffline))
            case .ready:
                if workspace.activeAccount?.signedOut != false, !workspace.signedInAccounts.isEmpty {
                    // The active profile was deleted or signed out of, and two or more others are
                    // still signed in. The user picks the next one, as on iOS, rather than being
                    // dropped into whichever identity happens to be listed first. With exactly one
                    // left the workspace switches into it and this branch is not reached — unlike
                    // iOS, which asks even then (see `ProfileChooserView`).
                    ProfileChooserView(
                        accounts: workspace.signedInAccounts,
                        isBusy: workspace.isAccountMutationInProgress,
                        onChoose: { account in
                            workspace.selectAccountFromSettings(account)
                            Task {
                                await workspace.configureObservabilityRuntimeBestEffort()
                                await workspace.loadSettingsData()
                            }
                        },
                        onAddProfile: { addProfile.begin(in: workspace) }
                    )
                    .modifier(
                        OnboardingEntryCard(
                            isOffline: workspace.isOffline && !addProfile.isPresented(in: workspace),
                            scrollsIndependently: true))
                } else if let chat = workspace.selectedChat,
                    let scope = session.accountScope,
                    scope.account.id == workspace.activeAccountId
                {
                    if let model = scope.selectedConversationModel,
                        model.groupIdHex == chat.id
                    {
                        ConversationView(
                            chat: chat,
                            model: model,
                            chatListModel: scope.chatListModel,
                            attachmentModel: scope.attachmentModel(groupIdHex: chat.id),
                            safetyModel: scope.safetyModel(groupIdHex: chat.id),
                            disbandModel: scope.disbandModel(groupIdHex: chat.id),
                            accountDevicesModel: scope.accountDevicesModel(groupIdHex: chat.id),
                            deviceLinking: scope.deviceLinking,
                            blockedUsersModel: scope.blockedUsers,
                            avatarAssets: scope.avatarAssets,
                            isDeletingMessageSelection: $isDeletingMessageSelection
                        )
                        .onOpenPreferences { settings.open(at: .preferences) }
                        // The header, transcript and Chat Info of an invitation draw no
                        // picture until the user loads them (`InviteImageReveals`).
                        .holdingInviteImages(chatID: chat.id, isPendingInvitation: chat.pendingConfirmation)
                        .onChange(
                            of: RowsKey(nicknames: workspace.contactNicknameStamp, transcript: workspace.transcript)
                        ) {
                            Task { await model.presentAgain() }
                        }
                    } else {
                        ConversationSwitchingPlaceholderView(
                            chat: chat,
                            metadata: workspace.conversationMetadataByChat[chat.id]
                        )
                        .holdingInviteImages(chatID: chat.id, isPendingInvitation: chat.pendingConfirmation)
                    }
                } else {
                    EmptyDetailView(
                        chatListModel: session.accountScope?.chatListModel,
                        deviceLinking: session.accountScope?.deviceLinking,
                        onOpenDevicesSettings: { settings.open(at: .devices) }
                    )
                    // Reading goes on with no chat open, and must stay in reach to stop it.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if let readAloud = session.accountScope?.readAloud {
                            ReadAloudEmptyPaneFooter(model: readAloud)
                        }
                    }
                }
            }
        }
        // An account whose chats are showing is past onboarding, whatever its checkpoint says, so
        // Settings → Add Profile lands on Welcome and stays there. See `chatsAreShowing()`.
        .task(id: ChatsShowingKey(accountId: session.accountScope?.account.id, isReady: workspace.phase == .ready)) {
            guard workspace.phase == .ready, workspace.activeAccount != nil else { return }
            session.accountScope?.onboarding.chatsAreShowing()
        }
        // Refresh the active account's display name and picture as soon as onboarding finishes its
        // profile check (or reaches ready), so the profile switcher and post-setup device-linking
        // sheet already show the fetched profile instead of the initial npub fallback.
        .onChange(
            of: OnboardingProfileRefreshTrigger(phase: workspace.phase, scope: session.accountScope),
            initial: true
        ) { _, trigger in
            guard trigger.shouldRefresh, workspace.activeAccount != nil else { return }
            Task { await workspace.refreshAccountProfiles() }
        }
        .task(
            id: OnboardingEntryTrigger(
                revision: session.accountScope?.onboarding.snapshot?.revision,
                canEnterChats: session.accountScope?.onboarding.canEnterChats == true
            )
        ) {
            // Only the onboarding of an account not yet in its chats ends by entering them. Add
            // Profile reopens onboarding with the current account still active, and a new revision
            // of its checkpoint must not take the user back out of it.
            guard workspace.phase == .onboarding,
                session.accountScope?.onboarding.canEnterChats == true,
                session.accountScope?.onboarding.hasEnteredChats == false,
                workspace.activeAccount != nil
            else { return }
            let enteredAccountIdHex = workspace.activeAccount?.accountIdHex
            let onboarding = session.accountScope?.onboarding
            if let client = workspace.client {
                _ = try? await workspace.accountRoster.reload(from: client)
            }
            await workspace.activateReadyState()
            onboarding?.didEnterChats()
            await workspace.presentImprovementsPromptIfNeeded(forEnteredAccountIdHex: enteredAccountIdHex)
        }
    }
}

/// What the rows of the open chat are made with: the names in them are written there and then. They
/// are also made again when the transcript is another one although the chat is the same, after going
/// to another chat and back before the window redrew.
private struct RowsKey: Equatable {
    let nicknames: ContactNicknameStamp
    /// Kept rather than its `ObjectIdentifier`, which a later transcript can have again.
    let transcript: MessageTimelineStore

    static func == (one: Self, other: Self) -> Bool {
        one.nicknames == other.nicknames && one.transcript === other.transcript
    }
}

/// What re-runs the shell's "these chats are showing" mark: another account's scope, or the phase
/// returning to the chats.
private struct ChatsShowingKey: Equatable {
    let accountId: String?
    let isReady: Bool
}

/// Fires once onboarding's profile step settles (or setup is ready) while still in onboarding so
/// the account roster picks up the fetched profile before entering Chats. Stays false once the
/// account has already entered Chats (e.g. Settings → Add Profile).
struct OnboardingProfileRefreshTrigger: Equatable {
    let accountId: String?
    let shouldRefresh: Bool

    @MainActor
    init(phase: WorkspaceState.Phase, scope: AccountScope?) {
        accountId = scope?.account.id
        shouldRefresh =
            phase == .onboarding
            && scope?.onboarding.hasEnteredChats == false
            && (scope?.onboarding.isProfileStepComplete == true
                || scope?.onboarding.isDurablyReady == true)
    }
}

/// What re-runs the shell's leave-onboarding check: a new checkpoint revision, or the user
/// pressing Open Chats on an already-ready one (which changes no revision).
private struct OnboardingEntryTrigger: Equatable {
    let revision: UInt64?
    let canEnterChats: Bool
}

private struct StartupView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 24) {
            // The window's splash. It showed a spinner over an empty pane before — the app's own
            // mark was on disk as a baked dark tile that could not be drawn on a light surface,
            // so the first thing a launch showed was nothing in particular. `WhiteNoiseMarkView`
            // is ink rather than a tile, so it can stand here.
            WhiteNoiseMarkView(width: OnboardingLayout.markWidth)

            OnboardingActionLabel(
                title: L10n.string("Starting White Noise…", locale: locale),
                isLoading: true, fillsWidth: false
            )
            .font(.body)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

private struct FailureView: View {
    @Environment(\.locale) private var locale
    let message: UserFacingError.StartupFailure

    private var presentation: (title: String, symbol: String, instruction: String) {
        switch message.cause {
        case .keychain:
            (
                L10n.string("Can’t Access Keychain", locale: locale), "key",
                L10n.string("Make sure your keychain is unlocked, then quit and reopen White Noise.", locale: locale)
            )
        case .storageFull:
            (
                L10n.string("Not Enough Storage", locale: locale), "internaldrive",
                L10n.string("Free up space on this Mac, then quit and reopen White Noise.", locale: locale)
            )
        case .other:
            (L10n.string("Startup Failed", locale: locale), "exclamationmark.triangle", message.message)
        }
    }

    var body: some View {
        let failure = presentation
        ContentUnavailableView {
            Label {
                Text(failure.title)
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: failure.symbol)
                    .foregroundStyle(WNColor.intentionErrorContent)
            }
        } description: {
            Text(failure.instruction)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: OnboardingLayout.contentWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("startup.failure")
    }
}

#Preview("Startup") {
    StartupView()
        .frame(width: 480, height: 360)
}

#Preview("Startup failure") {
    FailureView(message: UserFacingError.startupFailure(for: MarmotKitError.StorageFull(details: "")))
        .frame(width: OnboardingLayout.contentWidth)
}

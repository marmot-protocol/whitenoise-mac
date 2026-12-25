import AVFoundation
import AVKit
import AppKit
import CoreImage
import ImageIO
import MarmotKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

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
        let batchEscape = sidebarSelectionEscape
        Group {
            if workspace.showsMessengerChrome || showsChatsUnderAddProfile {
                NavigationSplitView(columnVisibility: sidebarVisibility) {
                    ChatListDrawerView(
                        model: session.accountScope?.chatListModel,
                        historyNotices: session.accountScope?.historyNotices,
                        relayHealth: session.accountScope?.relayHealth,
                        recoveryStatus: session.accountScope?.recoveryStatus,
                        selection: session.accountScope?.chatListSelection,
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
                        onOpenRelaysSettings: { settings.open(at: .relays) },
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    // The fixed-size standalone card lays the bubble out under its own header.
                    if showsOfflineNotice
                        && !OnboardingView.isCardWindow(workspace, coveredByAddProfile: isCoveredByAddProfile)
                    {
                        OfflineNoticeBubble()
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .background {
                    // None while the window is the onboarding card: the card's rounded corners
                    // are the window's, and a background would square them off (M-108).
                    if !OnboardingView.isCardWindow(workspace, coveredByAddProfile: isCoveredByAddProfile) {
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
            BackgroundStatusBanner()
        }
        .environment(\.hasWindowTopNoticeBand, true)
        .onPreferenceChange(VisibleSidebarSelectionKey.self) { showsSidebarSelection = $0 }
        .environment(\.sidebarSelectionEscape, batchEscape)
        .onExitCommand(perform: batchEscape.map { action in { action.perform() } })
        .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: showsOfflineNotice)
        // Above the conversation pane rather than inside it, so a notice shows over the image
        // gallery, which is an overlay on the transcript, and a download that finishes after the
        // user has moved to another chat still reports.
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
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
        .modifier(
            SignedOutLaunchWindow(
                isStarting: workspace.phase == .bootstrapping, isSignedOut: workspace.activeAccountId == nil))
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

/// Drops the transcripts of recordings that left the conversation's window, in a zero-size observer
/// leaf so `ConversationView` neither reads the window's messages nor builds their set: that happens
/// here, and only while some recording has a transcript or one under way.
private struct AudioTranscriptionWindowObserver: View {
    let workspace: WorkspaceState
    let transcriptions: AudioTranscriptionsViewModel

    var body: some View {
        if transcriptions.hasWork {
            AudioTranscriptionWindowSync(workspace: workspace, transcriptions: transcriptions)
        }
    }
}

private struct AudioTranscriptionWindowSync: View {
    let workspace: WorkspaceState
    let transcriptions: AudioTranscriptionsViewModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: AudioTranscriptionSources.liveMessageIDs(in: workspace.selectedMessages), initial: true) {
                _, liveMessageIDs in
                transcriptions.retain(liveMessageIDs: liveMessageIDs)
            }
    }
}

#Preview("Audio transcription window observer") {
    let workspace = WorkspaceState.preview()
    let transcriptions = AudioTranscriptionsViewModel(
        engine: AudioTranscriptionEngine(isAvailable: true) { _, _ in
            try await Task.sleep(for: .seconds(3_600))
            return ""
        },
        localeIdentifiers: { [] },
        requestModelDownload: { _ in .unknown }
    )
    // A recording in the window, mid-transcription: the observer mounts the sync, which keeps it.
    let key = AudioTranscriptionKey(
        messageID: workspace.selectedMessages.first?.id ?? "preview", attachmentID: "audio", contentID: "sha")
    transcriptions.transcribe(key, audio: Data())
    return Text(verbatim: "Transcript window")
        .padding()
        .background {
            AudioTranscriptionWindowObserver(workspace: workspace, transcriptions: transcriptions)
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
        switch workspace.selection {
        case .chat:
            return workspace.selectedChat == nil ? .inbox : .conversation
        case .settings, nil:
            return .inbox
        }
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
    @Binding var isDeletingMessageSelection: Bool

    var body: some View {
        Group {
            switch shownPhase {
            case .bootstrapping:
                StartupView()
            case .onboarding:
                if addProfile.isPresented(in: workspace) {
                    // Once the origin changes, the active form or setup belongs to the sheet.
                    Color.clear
                } else {
                    OnboardingView(model: session.accountScope?.onboarding)
                }
            case .failed(let message):
                FailureView(message: message)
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
                } else {
                    switch workspace.selection {
                    case .chat:
                        if let chat = workspace.selectedChat,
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
                        }
                    case .settings, nil:
                        EmptyDetailView(
                            chatListModel: session.accountScope?.chatListModel,
                            deviceLinking: session.accountScope?.deviceLinking,
                            onOpenDevicesSettings: { settings.open(at: .devices) }
                        )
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

/// A history page the transcript should load for the messages on screen.
nonisolated struct TimelinePageRequest: Equatable {
    let direction: ConversationPageDirectionFfi
    /// The top visible message, reported to MarmotKit with `set_visible_anchor` before paging.
    let visibleAnchorMessageId: String
}

/// Older history when a visible message is within `edgeRows` of the window's first row, newer
/// when one is within `edgeRows` of its last; older wins when both are due, and the next
/// visibility report asks for the other. Decided from which messages are on screen, not from
/// pixel distances, so it reads the same however tall the rows are.
func timelinePageRequest(
    visibleMessageIds: Set<String>,
    messageIDs: [String],
    hasMoreBefore: Bool,
    hasMoreAfter: Bool,
    edgeRows: Int = 15
) -> TimelinePageRequest? {
    let visibleIndices = messageIDs.indices.filter { visibleMessageIds.contains(messageIDs[$0]) }
    guard let first = visibleIndices.first, let last = visibleIndices.last else { return nil }
    let anchor = messageIDs[first]
    if hasMoreBefore, first < edgeRows {
        return TimelinePageRequest(direction: .older, visibleAnchorMessageId: anchor)
    }
    if hasMoreAfter, last >= messageIDs.count - edgeRows {
        return TimelinePageRequest(direction: .newer, visibleAnchorMessageId: anchor)
    }
    return nil
}

/// The visible messages the reader has reached, for read marking. The bottom-most visible message
/// is only partly on screen unless the transcript is at its foot — a tall message being read, or
/// the next one peeking in — so it counts once the reader reaches the bottom or a later message
/// comes into view.
func timelineReadableMessageIds(
    visibleMessageIds: Set<String>,
    messageIDs: [String],
    isAtBottom: Bool
) -> Set<String> {
    guard !isAtBottom, let lowest = messageIDs.last(where: visibleMessageIds.contains) else {
        return visibleMessageIds
    }
    return visibleMessageIds.subtracting([lowest])
}

/// What reaching the foot of the window should do. A window that ends before the newest message
/// loads the next page; one that ends at it but retains an anchor (an unread open, a jump, a page
/// that reported a visible anchor) is re-attached to the tail, or later arrivals would only flip
/// `hasMoreAfter` and the reader would sit at a foot that never grows.
nonisolated enum TimelineFootAction: Equatable {
    case none
    case loadNewer
    case returnToLatest
}

func timelineFootAction(isAtBottom: Bool, hasMoreAfter: Bool, isFollowingTail: Bool) -> TimelineFootAction {
    guard isAtBottom else { return .none }
    if hasMoreAfter { return .loadNewer }
    return isFollowingTail ? .none : .returnToLatest
}

/// What a transcript row's height depends on beyond its own message: anything here changing
/// re-measures the row. Kept in the row value so the table's height cache sees it.
nonisolated struct TranscriptRowContext: Equatable {
    let canVoteInPolls: Bool
    let showsDebugMetadata: Bool
    let isSelectionMode: Bool
    let localeIdentifier: String
    let referenceDay: Int
    let isDirect: Bool
}

/// One row of the transcript table.
nonisolated enum TranscriptRow: Identifiable, Equatable {
    case loadingOlder(isLoading: Bool)
    case message(
        TimelineMessageDisplayItem,
        showsUnreadDivider: Bool,
        /// The open search, on the row of the match the reader is on; its words are marked in the
        /// bubble. Part of the row's value so a new query redraws the row.
        searchHighlight: MessageSearchHighlight?,
        context: TranscriptRowContext,
        /// Where the history just above came from, on the first live row after imported ones: the
        /// transcript marks where messages stop being copied from another device.
        importedAbove: MessageImportSource? = nil,
        /// Where the row sits in its run of messages from one person (`MessageClusterProjection`).
        cluster: MessageClusterPosition = .standalone,
        /// The reader opened this long message with "Read more". Part of the row's value so the
        /// table re-measures the row when it opens.
        isBodyExpanded: Bool = false
    )
    case loadingNewer(isLoading: Bool)
    case pending(PendingOutgoingMessageRow, cluster: MessageClusterPosition = .standalone)
    case footer(height: CGFloat = 28)

    /// Loading indicators and the foot do not travel with the messages, so they never anchor the
    /// reader's position (`TranscriptTableView.anchorsPosition`).
    var anchorsPosition: Bool {
        switch self {
        case .message, .pending: true
        case .loadingOlder, .loadingNewer, .footer: false
        }
    }

    /// A message the reader just opened with "Read more" grows downward from where its top is,
    /// even at the foot of the transcript, so reading continues from where the preview stopped
    /// (`TranscriptTableView.holdsTop`). A search match is opened by the search instead
    /// (`ConversationViewModel.searchMatchDidChange(to:)`), and is already drawn whole: the search
    /// places it on screen itself, so it holds nothing.
    static func holdsTop(from old: TranscriptRow, to new: TranscriptRow) -> Bool {
        guard case .message(_, _, let oldHighlight, _, _, _, let wasExpanded) = old,
            case .message(_, _, let newHighlight, _, _, _, let isExpanded) = new
        else { return false }
        return !wasExpanded && isExpanded && oldHighlight == nil && newHighlight == nil
    }

    var id: String {
        switch self {
        case .loadingOlder: "transcript-loading-older"
        case .message(let item, _, _, _, _, _, _): item.message.id
        case .loadingNewer: "transcript-loading-newer"
        case .pending(let row, _): "transcript-pending-\(row.id.uuidString)"
        case .footer: "transcript-footer"
        }
    }

    static func == (lhs: TranscriptRow, rhs: TranscriptRow) -> Bool {
        switch (lhs, rhs) {
        case (.loadingOlder(let a), .loadingOlder(let b)), (.loadingNewer(let a), .loadingNewer(let b)):
            return a == b
        case (
            .message(let a, let dividerA, let matchA, let contextA, let importedA, let clusterA, let expandedA),
            .message(let b, let dividerB, let matchB, let contextB, let importedB, let clusterB, let expandedB)
        ):
            return a.message == b.message && a.dayLabel == b.dayLabel && dividerA == dividerB
                && matchA == matchB && contextA == contextB && importedA == importedB && clusterA == clusterB
                && expandedA == expandedB
        case (.pending(let a, let clusterA), .pending(let b, let clusterB)):
            return a == b && clusterA == clusterB
        case (.footer(let a), .footer(let b)):
            return a == b
        default:
            return false
        }
    }

    /// The transcript's rows: the window's messages between its loading indicators, then the
    /// messages still being sent, then the foot.
    /// A subagent thread's transcript: its rows drawn as the main chat draws its own, with the
    /// open search's match and words, and no paging, pending sends or unread divider of its own.
    static func threadRows(
        _ messages: [MessageItem],
        searchMatchMessageId: String?,
        searchHighlight: MessageSearchHighlight?,
        context: TranscriptRowContext,
        expandedBodies: ExpandedMessageBodies = ExpandedMessageBodies(),
        footerHeight: CGFloat = 28
    ) -> [TranscriptRow] {
        rows(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            paging: .empty,
            pendingOutgoingRows: [],
            unreadDividerMessageId: nil,
            searchMatchMessageId: searchMatchMessageId,
            searchHighlight: searchHighlight,
            context: context,
            expandedBodies: expandedBodies,
            footerHeight: footerHeight
        )
    }

    static func rows(
        displayItems: [TimelineMessageDisplayItem],
        paging: TimelinePagingState,
        pendingOutgoingRows: [PendingOutgoingMessageRow],
        unreadDividerMessageId: String?,
        searchMatchMessageId: String? = nil,
        searchHighlight: MessageSearchHighlight? = nil,
        context: TranscriptRowContext,
        expandedBodies: ExpandedMessageBodies = ExpandedMessageBodies(),
        footerHeight: CGFloat = 28
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(displayItems.count + pendingOutgoingRows.count + 3)
        if paging.hasMoreBefore { rows.append(.loadingOlder(isLoading: paging.isLoadingBefore)) }
        var previousImport: MessageImportSource?
        for item in displayItems {
            let importSource = item.message.importSource
            rows.append(
                .message(
                    item,
                    showsUnreadDivider: item.message.id == unreadDividerMessageId,
                    searchHighlight: item.message.id == searchMatchMessageId ? searchHighlight : nil,
                    context: context,
                    importedAbove: importSource == nil ? previousImport : nil,
                    isBodyExpanded: expandedBodies.contains(item.message.id)
                ))
            previousImport = importSource
        }
        if paging.hasMoreAfter { rows.append(.loadingNewer(isLoading: paging.isLoadingAfter)) }
        rows += pendingOutgoingRows.map { TranscriptRow.pending($0) }
        rows.append(.footer(height: footerHeight))
        let entries = rows.indices.map { index in
            rows[index].clusterEntry(after: index > rows.startIndex ? rows[index - 1] : nil)
        }
        let positions = MessageClusterProjection.positions(for: entries)
        return zip(rows, positions).map { $0.placed(in: $1) }
    }

    /// What this row groups as, or nil when it breaks a run of messages.
    ///
    /// A failed send starts its own run after a committed message: it draws "Not delivered" where
    /// its time would be, so continuing the run would leave the run with no time at all.
    private func clusterEntry(after previous: TranscriptRow?) -> MessageClusterProjection.Entry? {
        switch self {
        case .message(let item, let showsUnreadDivider, _, _, let importedAbove, _, _):
            MessageClusterProjection.Entry(
                message: item.message,
                followsBoundary: showsUnreadDivider || importedAbove != nil
            )
        case .pending(let row, _):
            MessageClusterProjection.Entry(
                author: .me,
                sentAt: row.createdAt,
                followsBoundary: row.isFailed && previous?.isMessage == true
            )
        case .loadingOlder, .loadingNewer, .footer:
            nil
        }
    }

    private var isMessage: Bool {
        if case .message = self { true } else { false }
    }

    private func placed(in cluster: MessageClusterPosition) -> TranscriptRow {
        switch self {
        case .message(
            let item, let showsUnreadDivider, let searchHighlight, let context, let importedAbove, _, let isBodyExpanded
        ):
            .message(
                item,
                showsUnreadDivider: showsUnreadDivider,
                searchHighlight: searchHighlight,
                context: context,
                importedAbove: importedAbove,
                cluster: cluster,
                isBodyExpanded: isBodyExpanded
            )
        case .pending(let row, _):
            .pending(row, cluster: cluster)
        case .loadingOlder, .loadingNewer, .footer:
            self
        }
    }

    /// The day the floating date shows while this row is the top one on screen: its own day, unless
    /// it carries that day's header and the header is still on screen.
    func pinnedDay(startsAboveViewport: Bool) -> Date? {
        switch self {
        case .message(let item, _, _, _, _, _, _):
            item.dayLabel == nil || startsAboveViewport ? item.message.sentAt : nil
        case .pending(let row, _):
            row.createdAt
        case .loadingOlder, .loadingNewer, .footer:
            nil
        }
    }

    /// Room above and below the row's content. Rows in one run sit close together and a run keeps
    /// a wider gap from whatever comes next, as on iOS; every other row keeps the standard gap.
    /// While selecting, a message keeps room for its selection band around it (M-199).
    var verticalInsets: (top: CGFloat, bottom: CGFloat) {
        let cluster: MessageClusterPosition
        switch self {
        case .message(_, _, _, let context, _, let position, _):
            let insets = Self.clusterInsets(position)
            guard context.isSelectionMode else { return insets }
            let least = TranscriptRowHighlight.selectionRowInset
            return (max(insets.top, least), max(insets.bottom, least))
        case .pending(_, let position):
            cluster = position
        case .loadingOlder, .loadingNewer, .footer:
            return (Self.standardInset, Self.standardInset)
        }
        return Self.clusterInsets(cluster)
    }

    private static func clusterInsets(_ cluster: MessageClusterPosition) -> (top: CGFloat, bottom: CGFloat) {
        (
            cluster.startsCluster ? clusterEdgeInset : withinClusterInset,
            cluster.endsCluster ? clusterEdgeInset : withinClusterInset
        )
    }

    /// Half the gap between two rows of one run (3pt in all) and between two runs (16pt in all),
    /// iOS's standard-density spacing.
    static let withinClusterInset: CGFloat = 1.5
    static let clusterEdgeInset: CGFloat = 8
    static let standardInset: CGFloat = 6
}

/// What `TranscriptRowCell` captures that can change while its row stays the same. A cell on screen
/// keeps what it was last configured with, so anything of that kind belongs here: a change
/// configures the cells again (`TranscriptTableView.cellContext`).
private struct TranscriptCellContext: Hashable {
    /// The model the rows' actions go to; opening the chat again makes a new one.
    let conversationModel: ObjectIdentifier
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy
    let canAnswerSecret: Bool
    /// The agents that take no interrupts, whose rows offer no Stop.
    let uninterruptibleAgents: Set<String>
}

/// One transcript row's SwiftUI content, hosted in a table cell. A cell's `NSHostingView` does not
/// inherit the conversation's environment, so everything the rows read is passed in and applied
/// here — including the transcript's `.textSelection(.disabled)`, which bubbles re-enable on hover.
private struct TranscriptRowCell: View {
    let row: TranscriptRow
    let workspace: WorkspaceState
    let session: SessionState
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    let agentActions: AgentRowActions
    let locale: Locale
    let timestampReferenceDate: Date
    let openURL: OpenURLAction
    let hoverSelectionCoordinator: ConversationHoverSelectionCoordinator
    let composerFocusRequester: ComposerFocusRequester
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void
    /// Whether this chat's media loads as it scrolls into view (not in a pending invitation, nor
    /// from a blocked sender).
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy

    var body: some View {
        Group {
            switch row {
            case .loadingOlder(let isLoading), .loadingNewer(let isLoading):
                TimelinePageLoadingRow(isLoading: isLoading)
            case .message(
                let item, let showsUnreadDivider, let searchHighlight, let context, let importedAbove, let cluster,
                let isBodyExpanded
            ):
                VStack(spacing: 12) {
                    if let importedAbove {
                        ImportedHistoryDivider(
                            source: importedAbove,
                            deviceName: session.accountScope?.deviceLinking.deviceName(for: importedAbove)
                        )
                    }
                    if showsUnreadDivider {
                        UnreadMessagesDivider()
                    }
                    if let dayLabel = item.dayLabel {
                        TimelineDayHeaderView(title: dayLabel)
                    }
                    ConversationMessageRow(
                        message: item.message,
                        safetyModel: safetyModel,
                        conversationModel: conversationModel,
                        isDirect: context.isDirect,
                        canVoteInPolls: context.canVoteInPolls,
                        // Observed here, not part of the row: it changes no row's height.
                        isSearchActive: conversationModel.search.isActive,
                        showsDebugMetadata: context.showsDebugMetadata,
                        timestampReferenceDate: timestampReferenceDate,
                        timestampLocale: locale,
                        cluster: cluster,
                        isBodyExpanded: isBodyExpanded,
                        agentActions: agentActions,
                        onOpenImageGallery: onOpenImageGallery,
                        onNavigateToMessage: onNavigateToMessage
                    )
                    .environment(\.messageSearchHighlight, searchHighlight)
                }
            // While selecting, a pending or failed send's Retry and recovery menu stay visible but
            // take no clicks, like every other row's actions.
            case .pending(.text(let message), _):
                PendingOutgoingTextBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale
                )
                .modifier(PendingSendMenuTarget(rowID: row.id))
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
            case .pending(.media(let message), _):
                PendingOutgoingMessageBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale,
                    onNavigateToMessage: onNavigateToMessage
                )
                .modifier(PendingSendMenuTarget(rowID: row.id))
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
            case .footer(let height):
                Color.clear.frame(height: height)
            }
        }
        // On the conversation's side line, with the header's avatar and the composer's ends.
        .padding(.horizontal, TranscriptRowHighlight.transcriptSideMargin)
        .padding(.top, row.verticalInsets.top)
        .padding(.bottom, row.verticalInsets.bottom)
        .frame(maxWidth: .infinity)
        .textSelection(.disabled)
        .environment(workspace)
        .environment(session)
        .environment(\.locale, locale)
        .environment(\.timestampReferenceDate, timestampReferenceDate)
        .environment(\.openURL, openURL)
        .environment(\.conversationHoverSelectionCoordinator, hoverSelectionCoordinator)
        .environment(\.composerFocusRequester, composerFocusRequester)
        // The hover strip's and context menu's Download report to the account's toast.
        .environment(\.mediaDownloadNotices, session.accountScope?.mediaDownloadNotices)
        .environment(\.mediaAutoDownloadPolicy, mediaAutoDownloadPolicy)
        // A cell is its own hosting view, so the conversation's picture hold does not reach it:
        // an invitation's sender avatars are held here too (`InviteImageReveals`).
        .holdingInviteImages(
            chatID: conversationModel.groupIdHex, isPendingInvitation: mediaAutoDownloadPolicy.isPendingInvitation
        )
        .environment(\.inviteImageReveals, session.accountScope?.inviteImageReveals)
        .environment(\.lockdownAvatarReveals, session.accountScope?.lockdownAvatarReveals)
    }
}

/// Where the jump-to-latest button floats over the transcript's trailing corner.
private enum JumpToLatestLayout {
    static let size: CGFloat = 36
    /// On the conversation's side line, with the composer's end and the sent bubbles.
    static let trailing: CGFloat = TranscriptRowHighlight.transcriptSideMargin
    /// Above the composer's top edge.
    static let composerGap: CGFloat = 12
    /// The least room above the window's bottom edge, when nothing is measured below the transcript.
    static let minimumBottomInset: CGFloat = 18

    /// The same in selection mode: the marks sit at the leading edge (M-213), so nothing on the
    /// trailing side needs clearing.
    static func trailingInset(isSelecting: Bool) -> CGFloat {
        trailing
    }

    /// Above the footer: the composer, or whatever stands in its place.
    static func bottomInset(isSelecting: Bool, composerHeight: CGFloat) -> CGFloat {
        // The footer is measured in every mode, selection's own bar included, so the button clears
        // whatever stands in the composer's place.
        max(minimumBottomInset, composerHeight + composerGap)
    }

    /// The button's place over the transcript, for the hover actions it covers.
    static func floatingControl(isSelecting: Bool, composerHeight: CGFloat) -> TranscriptFloatingControl {
        TranscriptFloatingControl(
            size: CGSize(width: size, height: size),
            trailingInset: trailingInset(isSelecting: isSelecting),
            bottomInset: bottomInset(isSelecting: isSelecting, composerHeight: composerHeight))
    }
}

/// How bringing a message on screen ended.
private enum MessageRevealOutcome: Equatable {
    /// Scrolling to it; the id is the scroll request's.
    case shown(requestId: UUID)
    /// The message is gone, or the transcript does not draw it.
    case unavailable
    /// The window could not move there right now; the message may still exist.
    case failed
}

/// What an open search must re-read the chat's history for: a change to its newest message.
private struct ConversationSearchHistoryKey: Equatable {
    let updatedAt: Date?
    let preview: String
}

private struct TranscriptOpeningKey: Equatable {
    let chatId: String
    let model: ObjectIdentifier
    let hasPresentedWindow: Bool
}

private struct PendingNavigationKey: Equatable {
    let requestId: UUID?
    let hasPresentedWindow: Bool
}

private struct ConversationView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    @Environment(\.openURL) private var openURL
    @Environment(SessionState.self) private var session
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    /// Whether the transcript is scrolled to the foot of its content, as the table reports it.
    @State private var isPinnedToBottom = false
    /// Whether an open subagent thread is scrolled to its own foot. Kept apart from
    /// `isPinnedToBottom`, the main chat's, which a thread never moves.
    @State private var isThreadAtBottom = false
    /// The floating date at the top of the transcript (iOS's pinned date).
    @State private var pinnedDate = TranscriptPinnedDate()
    /// The open's starting scroll (the unread divider, the newest message, or a search target).
    /// The open has landed once the table confirms it applied this request; until then neither
    /// paging nor read marking acts on what is on screen.
    @State private var openingRequestId: UUID?
    @State private var hasLanded = false
    @State private var coveredFindToRefresh: ObjectIdentifier?
    /// The model whose opening position has been applied; a new open gets its own.
    @State private var openedModel: ObjectIdentifier?
    @State private var isFileImporterPresented = false
    @State private var isPollComposerPresented = false
    /// The open "Forward To" sheet's model, built when the workspace opens a forward and dropped
    /// when it closes one.
    @State private var forwardModel: MessageForwardViewModel?
    @State private var isFileDropTargeted = false
    /// The files staging batches could not attach, shown as failed tiles in the staging strip.
    /// Each batch adds to them (`ComposerAttachmentRejections.merging`), so a later pick of other
    /// files does not take away the reason an earlier file was refused; a tile goes when it is
    /// dismissed, the message is sent, or a later batch stages that same file. Batches overlap (a
    /// second drop while the first is still preparing) and finish in any order, which merging makes
    /// harmless: tiles follow the order batches finish in, not the order they were picked, and no
    /// generation token is wanted to put them back in pick order.
    @State private var attachmentRejections: ComposerAttachmentRejections?
    /// Isolated composer panel/overlay state (mentions, emoji picker, `+` menu, expand pill,
    /// dictation insertion). Mutated by composer controls and read only by composer leaves so
    /// typing, voice ticks, and panel toggles never invalidate `ConversationView.body`.
    @State private var composerPanels = ComposerPanelState()
    /// The transcript's own photo gallery, for a photo the window-wide viewer cannot show: an
    /// own send still going out, which MDK holds no slot for yet.
    @State private var imageGallery: MessageImageGalleryPresentation?
    /// A video opened from a bubble, while the chat's shared media is read to open it in the
    /// window-wide viewer. Leaving the chat drops it, which cancels the read.
    @State private var pendingBubbleMedia: MessageImageGalleryPresentation?
    /// The Shared Media library is pushed over Chat Info in the inspector.
    @State private var isSharedMediaLibraryPresented = false
    /// Chat Info has finished sliding in; the toolbar's ✕ waits for it (M-148).
    @State private var isChatInfoSettledOpen = false
    @State private var sharedMediaCategory: SharedMediaLibraryCategory = .media
    /// Hover-scoped text-selection gate for chat bubbles. Not read by `body` — bubbles
    /// register local `isSelectable` state so hover only updates the previous and active row
    /// (whitenoise-mac#397).
    @State private var hoverSelectionCoordinator = ConversationHoverSelectionCoordinator()
    @State private var composerFocusRequester = ComposerFocusRequester()
    /// True during a live scroll (the user dragging or flinging). Read marking waits for it to end.
    @State private var isActivelyScrolling = false
    /// Brings the latest search match on screen. Each one waits for the one before it, because two
    /// window jumps quoting the same revision would leave the loser stale.
    @State private var searchRevealTask: Task<Void, Never>?
    /// The search this view opened. Conversation models outlive a chat switch, so the switch ends
    /// it: coming back reopens the transcript at its landing, where a stale cursor would mislead.
    @State private var openedSearch: ConversationSearchViewModel?
    /// Measured height of the conversation footer (composer and notices), fed into
    /// `TranscriptRow.footer` so the newest message rests above the composer while scrolled
    /// messages pass behind it.
    @State private var floatingComposerHeight: CGFloat = 68
    /// How far the window's toolbar reaches over the top of the transcript, measured against the
    /// window (`WindowToolbarOverlapReader`); nil until first measured. macOS 26 and later only.
    @State private var transcriptToolbarOverlap: CGFloat?
    @State private var inspectorPresentation = ConversationInspectorPresentation()
    let chat: ChatItem
    let model: ConversationViewModel
    let chatListModel: ChatListViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    /// For the "bringing earlier messages from another device" notice over the composer.
    let deviceLinking: DeviceLinkingViewModel
    let blockedUsersModel: BlockedUsersViewModel
    /// Avatar bytes for the snapshot's identities, so the mention picker draws the same pictures
    /// the transcript does.
    let avatarAssets: AvatarAssetStore
    /// Owned by `MessengerShellView` so it survives Settings replacing this view.
    @Binding var isDeletingMessageSelection: Bool
    /// The window's one media viewer, drawn over the whole window (M-155); none outside it.
    @Environment(SharedMediaViewerHost.self) private var mediaViewer: SharedMediaViewerHost?

    /// Chat Info is asked for: the window's minimum makes room for it from this moment.
    private var wantsInspector: Bool {
        workspace.wantsChatInfoPane
    }

    /// Opens Settings → Preferences, where the Quick Reactions the emoji panel offers are edited.
    /// Set with `onOpenPreferences(_:)`, so it rides along whichever initializer builds the view.
    fileprivate var openPreferences: () -> Void = {}
    /// The selection the open Delete confirmation describes: asked for by the selection bar,
    /// shown by the toolbar, which stays when the bar leaves with selection mode (M-1).
    @State private var pendingSelectionDeletion: SelectedMessagesDeletion?

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { inspectorPresentation.isShown },
            set: { presented in
                if presented {
                    // Chat Info opens only from its toolbar and menu actions, which open it
                    // directly. This setter is reached when AppKit shows the collapsed column on its
                    // own: a drag from the window's edge where its hidden divider sits, or the window
                    // growing again after a resize collapsed it. That opened Chat Info by accident,
                    // so the column is put back instead.
                    guard !wantsInspector, let window = ConversationWindowIdentity.window else { return }
                    DispatchQueue.main.async { [weak window] in
                        guard !wantsInspector else { return }
                        InspectorCollapse.collapseNow(in: window)
                    }
                } else if wantsInspector {
                    // At once, not sliding: the pane's content is gone on the first frame of a
                    // slide, which would only widen the chat over an empty strip (M-148).
                    inspectorPresentation.dismissVisibleInspector(
                        in: ConversationWindowIdentity.window, workspace: workspace)
                }
            }
        )
    }

    private var mediaAutoDownloadPolicy: MediaAutoDownloadPolicy {
        MediaAutoDownloadPolicy(
            isPendingInvitation: chat.pendingConfirmation,
            blockedAccountIDs: blockedUsersModel.blockedAccountIDs,
            isBlockListKnown: blockedUsersModel.isKnown,
            automaticPermission: session.accountScope?.attachmentPolicy.effectivePermission
                ?? AttachmentAutomaticPermissionFfi(images: false, videos: false, audio: false, files: false),
            isLockdownModeEnabled: LockdownModeMonitor.shared.isEnabled
        )
    }

    private var isBlockedDirectPeer: Bool {
        chat.directPeerAccountIdHex.map {
            blockedUsersModel.isBlocked(accountID: $0)
        } ?? false
    }

    private var canUseComposer: Bool {
        chat.canUseComposer && !isBlockedDirectPeer
    }

    /// Whether a file dropped on the conversation would join the draft: never behind a notice
    /// that replaces the composer, and never into an edit, which keeps the message's media.
    private var canAcceptFileDrop: Bool {
        canUseComposer && !model.isSendingRecordedTake && workspace.editingMessageContext == nil
    }

    private var messengerContext: MessengerCommandContext {
        MessengerCommandContext(
            workspace: workspace,
            accountID: workspace.activeAccountId ?? "",
            selectedConversation: { model },
            isMessengerWindowTarget: { true }
        )
    }

    /// Escape ends message selection unless the sidebar's chat selection, focused sidebar search,
    /// or an open media viewer owns Escape first.
    private var escapeEndsMessageSelection: Bool {
        session.accountScope?.chatListSelection.isActive != true
            && session.accountScope?.globalMessageSearch.isFieldFocused != true
            && imageGallery == nil
            && mediaViewer?.content == nil
    }

    var body: some View {
        @Bindable var workspace = workspace
        // Agent items in a loaded subagent thread go to that thread, and every agent row carries
        // its presses and its thread's state (`AgentTranscript`).
        let agentTranscript = model.agents.transcript(
            displayItems: workspace.selectedTimelineDisplayItems,
            localAccountIdHex: model.account.accountIdHex
        )
        let displayItems = agentTranscript.mainItems
        // A subagent's thread fills the pane in the main chat's place (`AgentThreadBar`).
        let openThreadId = model.agents.threadPath.last
        let agentSlashCommands = slashCommands(in: agentTranscript)
        let agentActions = model.agents.actions(
            memberCount: model.snapshot?.header.memberCount,
            isDirect: chat.isDirect,
            localAccountIdHex: model.account.accountIdHex,
            uninterruptibleAgents: agentTranscript.uninterruptibleAgents,
            navigateToMessage: { targetMessageId in
                Task { await revealMessage(targetMessageId) }
            },
            insertCommand: { name, agentAccountIdHex in
                composerPanels.prependSlashCommand(
                    commandName: name,
                    agentAccountIdHex: agentAccountIdHex,
                    candidates: slashCommands(in: self.agentTranscript()),
                    isDirectChat: chat.isDirect,
                    in: workspace
                )
            },
            copyText: { workspace.copyText($0) }
        )
        let cellContext = TranscriptCellContext(
            conversationModel: ObjectIdentifier(model),
            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy,
            canAnswerSecret: agentActions.canAnswerSecret,
            uninterruptibleAgents: agentActions.uninterruptibleAgents
        )
        let messageIDs = workspace.selectedMessageIDs
        let paging = workspace.selectedTimelinePaging
        let isLoadingInitialPage = workspace.selectedTimelineIsLoadingInitialPage
        let pendingOutgoingRows = workspace.selectedPendingOutgoingMessageRows
        let hasTranscriptMessages = !messageIDs.isEmpty || !pendingOutgoingRows.isEmpty
        let canOpenFind =
            (hasTranscriptMessages || paging.hasMoreBefore || paging.hasMoreAfter)
            && !workspace.isTimelineSelectionMode
        let rowContext = TranscriptRowContext(
            canVoteInPolls: canUseComposer,
            showsDebugMetadata: workspace.streamingDebugEnabled,
            isSelectionMode: workspace.isTimelineSelectionMode,
            localeIdentifier: locale.identifier,
            referenceDay: Calendar.current.ordinality(of: .day, in: .era, for: timestampReferenceDate) ?? 0,
            isDirect: chat.isDirect
        )
        let searchMatchMessageId = model.search.isActive ? model.search.currentMatchMessageId : nil
        let searchHighlight = model.search.isActive ? MessageSearchHighlight(query: model.search.query) : nil
        let nativeScrollEdges = ConversationScrollEdges.areNative
        let transcriptRows = TranscriptRow.rows(
            displayItems: displayItems,
            paging: paging,
            pendingOutgoingRows: pendingOutgoingRows,
            unreadDividerMessageId: model.unreadDivider.map { agentTranscript.mainChatRow(for: $0.messageIdHex) },
            searchMatchMessageId: searchMatchMessageId,
            searchHighlight: searchHighlight,
            context: rowContext,
            expandedBodies: model.expandedBodies,
            footerHeight: max(28, floatingComposerHeight + TranscriptEdgeFadeContainer.composerClearance)
        )
        let threadRows = openThreadId.map { id in
            TranscriptRow.threadRows(
                agentTranscript.threads[id] ?? [],
                searchMatchMessageId: searchMatchMessageId,
                searchHighlight: searchHighlight,
                context: rowContext,
                expandedBodies: model.expandedBodies,
                footerHeight: max(28, floatingComposerHeight + TranscriptEdgeFadeContainer.composerClearance)
            )
        }
        let footer = ConversationFooter(
            chat: chat,
            model: model,
            deviceLinking: deviceLinking,
            blockedUsersModel: blockedUsersModel,
            moderationReporter: session.accountScope?.moderationReporter,
            isSelectionMode: workspace.isTimelineSelectionMode,
            isBlockedDirectPeer: isBlockedDirectPeer,
            declineInvite: { [workspace, chat, model, advisory = session.accountScope?.groupChangeAdvisory] confirm in
                await model.attempt {
                    await workspace.declineGroupInvite(for: chat, confirmAdminStepDown: confirm, advisory: advisory)
                }
            },
            isDecliningInvite: workspace.isDecliningGroupInvite,
            isAcceptingInvite: workspace.isAcceptingGroupInvite,
            measuredHeight: $floatingComposerHeight,
            selectionBar: workspace.isTimelineSelectionMode
                ? ConversationSelectionBar(
                    messenger: messengerContext,
                    chat: chat,
                    isDeletingSelection: isDeletingMessageSelection,
                    escapeEndsMessageSelection: escapeEndsMessageSelection,
                    requestDeletion: { pendingSelectionDeletion = $0 }
                )
                : nil,
            composer: {
                if isShowingThread {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                        Text(L10n.string("Viewing a subagent’s thread. Messages sent here go to the main chat."))
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button(L10n.string("Back to Main Chat")) {
                            model.agents.scroll(TranscriptScrollRequest(target: .bottom), inThreads: [])
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background { GlassCapsuleBackground() }
                }
                if agentTranscript.hasAgentActivity || model.agents.failure != nil {
                    AgentActivityBar(
                        transcript: agentTranscript,
                        failure: model.agents.failure,
                        actions: agentActions,
                        onDismissFailure: model.agents.dismissFailure
                    )
                }
                ConversationComposerControls(
                    workspace: workspace,
                    chat: chat,
                    model: model,
                    avatarAssets: avatarAssets,
                    canUseComposer: canUseComposer,
                    isBlockedDirectPeer: isBlockedDirectPeer,
                    composerFocusRequester: composerFocusRequester,
                    attachmentRejections: $attachmentRejections,
                    onAttachFiles: { isFileImporterPresented = true },
                    onCreatePoll: { isPollComposerPresented = true },
                    onStageMediaAttachments: { stage in await stageMediaAttachments(stage) },
                    onJumpToNewest: jumpToNewest,
                    panels: composerPanels,
                    blockedUsersModel: blockedUsersModel,
                    composerOwnsEscape: composerOwnsEscape,
                    canShowEmojiPicker: canShowEmojiPicker,
                    agentSlashCommands: agentSlashCommands
                )
                .background {
                    SidebarSelectionComposerSurface().frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                }
            }
        )

        let showsJumpToLatest = hasLanded && !isPinnedToBottom && !isShowingThread
        let isSelecting = workspace.isTimelineSelectionMode
        ZStack {
            VStack(spacing: 0) {
                if model.search.isActive {
                    // No divider: the transcript's faded top band separates the bar from the rows.
                    ConversationSearchBar(model: model.search, onClose: closeSearch)
                }
                if let openThreadId {
                    AgentThreadBar(
                        task: agentTranscript.mainItems.first { $0.id == openThreadId }?.message
                            ?? agentTranscript.threads.values.lazy.flatMap { $0 }.first { $0.id == openThreadId },
                        isEmpty: (agentTranscript.threads[openThreadId] ?? []).isEmpty,
                        actions: agentActions,
                        onBack: model.agents.closeThread
                    )
                }

                let transcript = Group {
                    // From macOS 26 the table also stands behind an empty or loading chat: it
                    // hosts the composer, which has to be there before the first message is.
                    if hasTranscriptMessages || nativeScrollEdges {
                        ZStack {
                            // Behind the (then empty, transparent) table, so the footer and its
                            // pickers draw over it, and centred in the space above the footer.
                            if !hasTranscriptMessages {
                                ConversationPlaceholder(
                                    failure: model.openingFailure, isLoading: isLoadingInitialPage,
                                    isAwaitingInvitation: chat.pendingConfirmation
                                )
                                .padding(.bottom, nativeScrollEdges ? floatingComposerHeight : 0)
                                .allowsHitTesting(false)
                            }

                            // From macOS 26 the table runs under the toolbar, so messages scroll
                            // beneath its glass (M-20, M-38). A probe measures how far the
                            // toolbar reaches over it, against the window itself: this reader
                            // ignores the top safe area, so its own inset covers only part of a
                            // toolbar with a two-line title. A short ramp is added below that; rows
                            // are hidden under the toolbar and fade in across the ramp, and the
                            // table keeps the band out of what it reports as visible and lands
                            // below it. The pinned date's strip is faded only while the date shows.
                            // Under the Find or thread bar the table starts below them: the same
                            // ramp fades rows in right below the bar, so none is cut off by it.
                            GeometryReader { proxy in
                                // An `NSTableView`: rows measured once and cached, only visible rows
                                // hosted, and the reader's row held in place by explicit offset
                                // arithmetic whenever the window changes — see `TranscriptTableView`.
                                TranscriptTableView(
                                    rows: hasTranscriptMessages ? (threadRows ?? transcriptRows) : [],
                                    // The model changes this with the view it scrolls (`AgentChatModel`).
                                    // An empty table has nowhere to land; the open lands once the
                                    // first rows arrive, as it did when the table mounted with them.
                                    scrollRequest: hasTranscriptMessages ? model.agents.scrollRequest : nil,
                                    // Pin the foot only while the reader follows the live edge; a
                                    // thread holds its newest row in view as the subagent adds to it.
                                    followsBottom: threadRows != nil || (hasLanded && !paging.hasMoreAfter),
                                    onViewportChanged: viewportChanged,
                                    onLiveScrollChanged: { isScrolling in
                                        isActivelyScrolling = isScrolling
                                        pinnedDate.liveScrollChanged(isScrolling)
                                        if !isScrolling { markVisibleMessagesRead() }
                                    },
                                    onReaderScrolled: { pinnedDate.readerScrolled() },
                                    onScrollRequestApplied: scrollRequestApplied,
                                    bottomBar: nativeScrollEdges ? AnyView(footer) : nil,
                                    topObscuredHeight: nativeScrollEdges
                                        ? (transcriptToolbarOverlap ?? proxy.safeAreaInsets.top)
                                            + transcriptTopGap + TranscriptPinnedDateView.restingRampHeight : 0,
                                    topFadeRampHeight: nativeScrollEdges
                                        ? TranscriptPinnedDateView.restingRampHeight : 0,
                                    // Rows fade out before the footer's top edge, so none shows
                                    // through its glass. The footer is measured in every mode, so
                                    // a notice that remains visible during selection is cleared too.
                                    bottomObscuredHeight: floatingComposerHeight,
                                    // The jump button floats over the rows like the composer's
                                    // glass; only hover actions beneath it are withheld.
                                    floatingControl: showsJumpToLatest
                                        ? JumpToLatestLayout.floatingControl(
                                            isSelecting: isSelecting, composerHeight: floatingComposerHeight)
                                        : nil,
                                    // ⌘F with the transcript focused opens the same Find as the
                                    // header's button; not while selecting, which has its own Done
                                    // and Escape.
                                    onFind: {
                                        guard !isSelecting else { return false }
                                        openSearch()
                                        return true
                                    },
                                    // Chat Info's slide re-wraps the bubbles once, at the width
                                    // they end at, rather than on every step (M-148).
                                    trailingPaneWidth: inspectorPresented.wrappedValue
                                        ? MessagesLayout.chatInfoColumnWidth : 0,
                                    // The main chat and each thread get a table of their own, so
                                    // going into a thread and back starts each from its own scroll
                                    // request.
                                    contentID: openThreadId.map { "\(chat.id)/\($0)" } ?? chat.id,
                                    anchorsPosition: \.anchorsPosition,
                                    onTopRowChanged: { row, startsAbove in
                                        pinnedDate.day = row?.pinnedDay(startsAboveViewport: startsAbove)
                                    },
                                    holdsTop: TranscriptRow.holdsTop(from:to:),
                                    cellContext: cellContext,
                                    cell: { row in
                                        TranscriptRowCell(
                                            row: row,
                                            workspace: workspace,
                                            session: session,
                                            safetyModel: safetyModel,
                                            conversationModel: model,
                                            agentActions: agentActions,
                                            locale: locale,
                                            timestampReferenceDate: timestampReferenceDate,
                                            openURL: openURL,
                                            hoverSelectionCoordinator: hoverSelectionCoordinator,
                                            composerFocusRequester: composerFocusRequester,
                                            onOpenImageGallery: { gallery in
                                                openBubbleMedia(gallery)
                                            },
                                            onNavigateToMessage: { targetMessageId in
                                                Task { await revealMessage(targetMessageId) }
                                            },
                                            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy
                                        )
                                    }
                                )
                                // Before macOS 26 the same, by identity: a fresh table per thread.
                                .id(nativeScrollEdges ? nil : openThreadId ?? "")
                                // A recording deleted, hidden from this device or moved out of the
                                // window stops being transcribed, and its transcript goes with it.
                                .background {
                                    AudioTranscriptionWindowObserver(
                                        workspace: workspace, transcriptions: model.audioTranscriptions)
                                }
                                .background {
                                    if nativeScrollEdges {
                                        WindowToolbarOverlapReader(overlap: $transcriptToolbarOverlap)
                                    }
                                }
                                .overlay(alignment: .top) {
                                    // Centred in the strip below the toolbar, over rows still
                                    // fading in, so it never covers a row at full contrast.
                                    if nativeScrollEdges {
                                        TranscriptPinnedDateView(model: pinnedDate, now: timestampReferenceDate)
                                            .frame(height: TranscriptPinnedDateView.bandHeight)
                                            .padding(
                                                .top, transcriptToolbarOverlap ?? proxy.safeAreaInsets.top)
                                    }
                                }
                            }
                            .ignoresSafeArea(.container, edges: nativeScrollEdges ? .top : [])
                            // The transcript under the toolbar would take clicks on its empty
                            // space; the band gives them back to the window, to drag it.
                            .overlay {
                                if nativeScrollEdges { WindowDragBand().ignoresSafeArea() }
                            }
                        }
                    } else {
                        ConversationPlaceholder(
                            failure: model.openingFailure, isLoading: isLoadingInitialPage,
                            isAwaitingInvitation: chat.pendingConfirmation)
                    }
                }
                .accessibilityIdentifier("conversation.transcript")
                // Before macOS 26 each chat gets a fresh table. From 26 the representable also
                // hosts the footer, whose composer keeps its identity across chats as it did as an
                // overlay, so it stays and builds a fresh table inside for each chat (`contentID`).
                .id(nativeScrollEdges ? nil : chat.id)
                // An arrival into a window the reader is at the foot of can change only
                // `hasMoreAfter`, with no row or viewport change to react to.
                .onChange(of: paging.hasMoreAfter) { _, _ in
                    handleFoot()
                }
                .onChange(of: blockedUsersModel.blockedAccountIDs) { previous, current in
                    if !previous.subtracting(current).isEmpty {
                        model.customEmojiImages.clearBlockedHolds()
                    }
                }
                // Switching chats resets the per-chat state in the same handler that opens the
                // new window: a cached model can arrive already presented, in the same update as
                // the new chat id, and SwiftUI does not order two `onChange` handlers, so a
                // separate reset could run after the opening and leave the chat unlanded.
                .onChange(
                    of: TranscriptOpeningKey(
                        chatId: chat.id,
                        model: ObjectIdentifier(model),
                        hasPresentedWindow: model.hasPresentedWindow
                    ),
                    initial: true
                ) { previous, key in
                    if previous.chatId != key.chatId { resetForNewChat() }
                    applyOpeningPosition(key)
                }
                // Opening a chat puts the caret in its composer, ready to type — but only once the
                // saved draft is in place: a keystroke into the still-empty field would count as a
                // live edit and the restore would discard the saved draft for it. A chat with no
                // composer (pending invite, membership ended) leaves the request pending until
                // one appears.
                .task(id: chat.id) {
                    if let accountId = workspace.activeAccountId {
                        await workspace.restoreComposerDraftIfNeeded(accountId: accountId, groupIdHex: chat.id)
                    }
                    guard !Task.isCancelled else { return }
                    // Keep keyboard focus in the sidebar list during arrow-key navigation (N03).
                    if !SettingsWindowIdentity.isKey,
                        ChatListRowClickPolicy.shouldFocusComposerOnChatOpen(
                            firstResponder: NSApp.keyWindow?.firstResponder
                        )
                    {
                        composerFocusRequester.request()
                    }
                }
                // Pressing Send scrolls to the live edge, off the send itself rather than off
                // the message it produces. Arrivals while following are pinned by the table, and
                // a new last row is not a send: a newer history page can end in an old message of
                // the reader's own. A window detached from the live edge is re-attached first,
                // the same path the jump-to-latest button takes. GIF and poll sends bypass
                // `sendDraft()` and call `jumpToNewest()` themselves.
                .onChange(of: workspace.outgoingSendScrollGeneration) { _, _ in
                    guard workspace.selectedChat?.id == chat.id else { return }
                    // The refused tiles belonged to the message that just went out. Cleared on
                    // the send rather than when the staged files leave the strip, which also
                    // happens when every file was refused and the failed tiles are all the user
                    // has. A batch still preparing keeps its claim: its result is about the next
                    // message.
                    if attachmentRejections?.chatId == chat.id {
                        attachmentRejections = nil
                    }
                    Task { await jumpToNewest() }
                }
                // Keyed on the window being presented too: a search can open a chat whose
                // projection has not delivered its first window, and the jump to the target
                // needs that window's revision. The task reruns once it is on screen.
                .task(
                    id: PendingNavigationKey(
                        requestId: workspace.pendingMessageNavigation?.requestId,
                        hasPresentedWindow: model.hasPresentedWindow
                    )
                ) {
                    guard model.hasPresentedWindow,
                        let target = workspace.pendingMessageNavigation,
                        target.groupId == chat.id
                    else { return }
                    mediaViewer?.dismiss()
                    imageGallery = nil
                    let outcome = await revealMessage(target.messageId)
                    guard !Task.isCancelled, workspace.pendingMessageNavigation == target else { return }
                    if !hasLanded {
                        if case .shown(let requestId) = outcome {
                            openingRequestId = requestId
                        } else {
                            // The jump could not bring the target into the window; the open
                            // stands where it is.
                            land()
                        }
                    }
                    if let query = target.searchQuery, case .shown = outcome {
                        openSearch(withQuery: query, anchorMessageId: target.messageId)
                    }
                    workspace.completePendingMessageNavigation(target)
                }
                // Find and message selection never stack. Find is
                // off while selecting, and entering selection puts an open Find bar away.
                .modifier(
                    ConversationSearchCommandModifier(
                        accountID: model.account.id,
                        chatID: chat.id,
                        model: model.search,
                        open: openSearch,
                        hasMessages: canOpenFind,
                        useSelectionForFind: { query in
                            openSearch(withQuery: query)
                        }
                    )
                )
                .onChange(of: workspace.isTimelineSelectionMode) { _, isSelecting in
                    if isSelecting, model.search.isActive { endSearch() }
                }
                .onChange(of: model.search.isActive ? model.search.currentMatchMessageId : nil) { _, messageId in
                    model.searchMatchDidChange(to: messageId)
                }
                .onChange(of: model.search.navigation) { _, navigation in
                    guard let navigation else { return }
                    revealSearchMatch(navigation)
                }
                .onChange(of: ConversationSearchHistoryKey(updatedAt: chat.updatedAt, preview: chat.preview)) {
                    guard model.search.isActive else { return }
                    if workspace.showsMessengerChrome {
                        coveredFindToRefresh = nil
                        model.search.historyDidChange()
                    } else {
                        // Keep only the identity of the Find whose history changed under Add Profile.
                        coveredFindToRefresh = ObjectIdentifier(model.search)
                    }
                }
                .onChange(of: workspace.showsMessengerChrome) { _, isVisible in
                    guard isVisible, let pending = coveredFindToRefresh else { return }
                    coveredFindToRefresh = nil
                    if pending == ObjectIdentifier(model.search) { model.search.historyDidChange() }
                }
                .onChange(of: model.search.isActive ? searchExclusions : nil) { _, exclusions in
                    if let exclusions { model.search.exclusions = exclusions }
                }
                .overlay(alignment: .top) {
                    // On earlier macOS the date floats over the unchanged transcript edge (T04, T12).
                    if !nativeScrollEdges {
                        TranscriptPinnedDateView(model: pinnedDate, now: timestampReferenceDate)
                            .frame(height: TranscriptPinnedDateView.bandHeight)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showsJumpToLatest {
                        Button {
                            Task { await jumpToNewest() }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: JumpToLatestLayout.size, height: JumpToLatestLayout.size)
                                .contentShape(Circle())
                                .wnFloatingGlass(in: Circle(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Jump to latest message"))
                        .padding(.trailing, JumpToLatestLayout.trailingInset(isSelecting: isSelecting))
                        .padding(
                            .bottom,
                            JumpToLatestLayout.bottomInset(
                                isSelecting: isSelecting, composerHeight: floatingComposerHeight)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .overlay(alignment: .bottom) {
                    // From macOS 26 the footer is in the transcript's bottom accessory instead.
                    if !nativeScrollEdges {
                        footer
                    }
                }

                transcript.modifier(
                    ConversationComposerOverlays(
                        workspace: workspace,
                        session: session,
                        chat: chat,
                        model: model,
                        avatarAssets: avatarAssets,
                        panels: composerPanels,
                        isBlockedDirectPeer: isBlockedDirectPeer,
                        floatingComposerHeight: floatingComposerHeight,
                        canShowEmojiPicker: canShowEmojiPicker,
                        canShowAttachmentMenu: canShowAttachmentMenu,
                        agentSlashCommands: agentSlashCommands,
                        openPreferences: openPreferences
                    )
                )
            }
            .overlay {
                if let imageGallery {
                    MessageImageGalleryOverlay(presentation: imageGallery) {
                        self.imageGallery = nil
                    }
                    .transition(.opacity)
                    .zIndex(2)
                }
            }
            .task(id: pendingBubbleMedia) {
                guard let gallery = pendingBubbleMedia else { return }
                await resolveBubbleMedia(gallery)
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: OutgoingMediaAttachmentPolicy.fileImporterAllowedTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await stageMediaAttachments { await workspace.addMediaAttachments(from: urls) } }
                case .failure(let error):
                    model.actionFailure = UserFacingError.message(for: error)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                // Refuse drops whenever the composer is hidden: accepted files would
                // accumulate invisibly behind the replacement notice and could never be
                // sent. `addMediaAttachments` re-checks via
                // the same composer gate as defense in depth. An edit can't take attachments
                // either (its + menu and paste refuse them too), so it neither highlights nor
                // accepts a drop.
                guard canAcceptFileDrop else { return false }
                Task { await stageMediaAttachments { await workspace.addMediaAttachments(from: urls) } }
                return !urls.isEmpty
            } isTargeted: { isTargeted in
                isFileDropTargeted = isTargeted && canAcceptFileDrop
            }
            .overlay {
                if isFileDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WNColor.borderPrimary, lineWidth: 2)
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        }
        .background {
            if mediaViewer?.content != nil || imageGallery != nil {
                SidebarSelectionViewerAnchor {
                    if mediaViewer?.content != nil {
                        mediaViewer?.dismiss()
                        return true
                    }
                    guard imageGallery != nil else { return false }
                    imageGallery = nil
                    return true
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        // The conversation's one translation session, here rather than on the reused rows.
        .background { MessageTranslationHost(translation: model.translation) }
        // The composer's, for drafts, into the language chosen for them.
        .background { ComposerTranslationHost(translation: model.composerTranslation) }
        .conversationToolbar(
            messenger: messengerContext,
            chat: chatWithHeaderAvatar,
            model: model,
            metadata: workspace.conversationMetadataByChat[chat.id],
            isCatchingUp: session.accountScope?.recoveryStatus.isCatchingUp(groupIdHex: chat.id) == true,
            isGroupDetailsPresented: workspace.isGroupDetailsPresented,
            isDetailsPanePresented: workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil,
            showsChatInfoClose: inspectorPresented.wrappedValue && isChatInfoSettledOpen,
            pushedChatInfoPage: ChatInfoPushedPage.current(
                in: workspace, sharedMedia: $isSharedMediaLibraryPresented, locale: locale),
            blockedUsersModel: blockedUsersModel,
            isGroupImagePickerPresented: $workspace.isGroupImagePickerPresented,
            onSearch: openSearch,
            onCloseSearch: closeSearch,
            // Find is off while selecting; the two never stack (see `searchCommand` above).
            canSearch: canOpenFind,
            pendingSelectionDeletion: $pendingSelectionDeletion,
            isDeletingSelection: $isDeletingMessageSelection
        )
        // Native trailing inspector beside the selected conversation (N06, #1042). Attached after
        // `.conversationToolbar` so the conversation toolbar stays cleanly scoped to the chat pane
        // and never triggers macOS toolbar overflow when the inspector animates open or closed.
        .onChange(of: wantsInspector, initial: true) { wasWanted, wants in
            inspectorPresentation.update(from: wasWanted, to: wants, in: ConversationWindowIdentity.window)
        }
        .inspector(isPresented: inspectorPresented) {
            // A member opened from chat info is pushed over it (N07), so Back returns to chat
            // info as it was left; a profile opened on its own is the root and closes instead.
            ChatInfoNavigationStack(
                contact: { workspace.contactDetailsTarget },
                showsChatInfo: workspace.isGroupDetailsPresented,
                chatInfoRestsAtTop: isSharedMediaLibraryPresented,
                chatInfo: {
                    GroupDetailsPane(
                        chat: chat,
                        conversationModel: model,
                        attachmentModel: attachmentModel,
                        safetyModel: safetyModel,
                        disbandModel: disbandModel,
                        accountDevicesModel: accountDevicesModel,
                        blockedUsersModel: blockedUsersModel,
                        isSharedMediaLibraryPresented: Binding(
                            get: { isSharedMediaLibraryPresented },
                            set: { isPresented in
                                if isPresented {
                                    pendingBubbleMedia = nil
                                    imageGallery = nil
                                }
                                isSharedMediaLibraryPresented = isPresented
                            }
                        ),
                        libraryEscapeAction: libraryEscapeAction,
                        viewerOrigin: mediaViewer?.content?.presentation.origin,
                        allowsEntryFocus: libraryAllowsEntryFocus,
                        sharedMediaCategory: $sharedMediaCategory,
                        onOpenSharedMediaViewer: { openSharedMediaViewer($0) }
                    )
                },
                contactDetails: { contact, isPushed in
                    ContactDetailsPane(
                        contact: contact,
                        blockedUsersModel: blockedUsersModel,
                        returnsToGroupInfo: isPushed
                    )
                }
            )
            // Chat Info's rows scroll under the toolbar and would take clicks on its empty space;
            // the band gives them back to the window, to drag it.
            .overlay { WindowDragBand().ignoresSafeArea() }
            .background(SplitColumnThicknessPin())
            .inspectorColumnWidth(MessagesLayout.chatInfoColumnWidth)
            .background {
                if inspectorPresented.wrappedValue && !isChatInfoSettledOpen {
                    ChatInfoSettledOpenProbe {
                        if inspectorPresented.wrappedValue { isChatInfoSettledOpen = true }
                    }
                }
            }
        }
        // The ✕ leaves with the first frame of closing, not the last.
        .onChange(of: inspectorPresented.wrappedValue) { _, isPresented in
            if !isPresented { isChatInfoSettledOpen = false }
        }
        .task(id: chat.id) {
            await workspace.refreshConversationMetadata(for: chat)
        }
        .modifier(voicePlaybackLifecycleModifier(messageIDs: messageIDs))
        // Chat Info opens again at its root, and the window's viewer never outlives this chat.
        .onChange(of: workspace.isGroupDetailsPresented) { _, isPresented in
            if !isPresented { isSharedMediaLibraryPresented = false }
        }
        .onDisappear {
            model.voicePlayback.stop()
            mediaViewer?.dismiss()
        }
        .sheet(
            item: Binding(
                get: { workspace.messageInfoTarget },
                set: { workspace.messageInfoTarget = $0 }
            )
        ) { message in
            MessageInfoSheet(message: message)
        }
        .sheet(item: $forwardModel, onDismiss: { workspace.cancelForwarding() }) { forwardModel in
            MessageForwardSheet(
                model: forwardModel,
                chats: chatListModel.chats(
                    view: .chats,
                    nicknames: workspace.activeContactNicknames,
                    useWindow: false
                ),
                onClose: { workspace.cancelForwarding() }
            )
        }
        .onChange(of: workspace.isForwardPickerPresented, initial: true) { _, isPresented in
            forwardModel?.cancel()
            forwardModel = isPresented ? MessageForwardViewModel.live(workspace: workspace) : nil
            // Nothing left to forward (the messages scrolled out of the window, or the account
            // went away): close the forward rather than leave it open with no sheet.
            if isPresented, forwardModel == nil { workspace.cancelForwarding() }
        }
        .sheet(isPresented: $isPollComposerPresented) {
            PollComposerSheet(
                onSend: { submission in
                    // An open reply goes out on the poll, and is spent by it as a text send would be.
                    let reply = workspace.replyDraftContext?.targetMessageId
                    try await model.createPoll(submission, replyingTo: reply)
                    if let reply, workspace.replyDraftContext?.targetMessageId == reply { workspace.cancelReply() }
                    isPollComposerPresented = false
                    // Not a `sendDraft()`, so the send signal never moves; scroll to it here.
                    Task { await jumpToNewest() }
                },
                onCancel: { isPollComposerPresented = false }
            )
            .environment(\.locale, locale)
        }
        // Switching conversations or accounts must not leave the previous chat's overlays or
        // editors targeting a stale conversation (P07, #1042).
        .onChange(of: model.agents.threadPath.last) { pinnedDate.reset() }
        .onChange(of: chat.id) { _, _ in
            invalidateConversationPresentation()
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            invalidateConversationPresentation()
        }
        // New Chat replaces the sidebar but leaves this conversation mounted. Its Escape (back in
        // the compose flow) would lose to the selection's cancel shortcut, so the selection ends
        // as the user moves to the sidebar, the way chat-list selection ends when the list goes.
        .onChange(of: workspace.isNewChatComposerVisible) { _, isVisible in
            if isVisible {
                composerPanels.dismissAttachmentMenu()
                composerPanels.isComposerEmojiPickerPresented = false
                workspace.cancelMessageSelection()
            }
        }

    }

    private var composerOwnsEscape: Bool {
        !model.search.isActive && !workspace.isNewChatComposerVisible
            && session.accountScope?.globalMessageSearch.isFieldFocused != true && imageGallery == nil
            && mediaViewer?.content == nil && !workspace.isTimelineSelectionMode
    }

    private var canShowAttachmentMenu: Bool {
        canShowEmojiPicker && workspace.editingMessageContext == nil
    }

    private var canShowEmojiPicker: Bool {
        imageGallery == nil && mediaViewer?.content == nil
            && !workspace.isTimelineSelectionMode && !workspace.isRecordingVoiceMessage && !model.isSendingRecordedTake
            && workspace.stagedVoiceMessage == nil
            && ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
    }

    private func voicePlaybackLifecycleModifier(messageIDs: [String]) -> some ViewModifier {
        ConversationVoicePlaybackLifecycleModifier(
            modelIdentifier: ObjectIdentifier(model),
            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy,
            isRecordingVoiceMessage: workspace.isRecordingVoiceMessage,
            isDictating: model.dictation.isActive,
            agentThreadPath: model.agents.threadPath,
            messageIDs: messageIDs,
            isImageGalleryPresented: imageGallery != nil,
            mediaViewerID: mediaViewer?.content?.id,
            configureVoicePlayback: configureVoicePlayback,
            stopVoicePlayback: { model.voicePlayback.stop() },
            reconcileVoicePlayback: { model.voicePlayback.reconcile(presentMessageIDs: $0) },
            markVisibleMessagesRead: markVisibleMessagesRead
        )
    }

    private func configureVoicePlayback() {
        let groupIdHex = model.groupIdHex
        let accountId = model.account.id
        let policy = mediaAutoDownloadPolicy
        model.voicePlayback.configure(
            entriesProvider: { [weak workspace, weak model] in
                guard let workspace, let model,
                    workspace.activeAccountId == accountId,
                    workspace.selectedChat?.id == groupIdHex
                else { return [] }
                let transcript = model.agents.transcript(
                    displayItems: workspace.selectedTimelineDisplayItems,
                    localAccountIdHex: model.account.accountIdHex
                )
                let messages: [MessageItem]
                if let openThreadId = model.agents.threadPath.last {
                    messages = transcript.threads[openThreadId] ?? []
                } else {
                    messages = transcript.mainItems.map(\.message)
                }
                let deletedSnapshotIDs = Set(
                    (model.snapshot?.messages ?? []).compactMap { $0.timeline.deleted ? $0.timeline.messageIdHex : nil }
                )
                return VoiceNoteAutoplayPolicy.entries(from: messages, deletedMessageIDs: deletedSnapshotIDs)
            },
            payloadLoader: { [weak workspace, weak model] itemID in
                let isDeletedInSnapshot: () -> Bool = {
                    model?.snapshot?.messages.contains(where: {
                        $0.timeline.messageIdHex == itemID.messageId && $0.timeline.deleted
                    }) ?? false
                }
                guard let workspace,
                    workspace.activeAccountId == accountId,
                    workspace.selectedChat?.id == groupIdHex,
                    !isDeletedInSnapshot(),
                    let message = workspace.messageTimelineStores[groupIdHex]?.lookup[itemID.messageId],
                    !message.isDeleted,
                    let attachment = message.contentMediaAttachments.first(where: { $0.id == itemID.attachmentId }),
                    attachment.kind == .audio,
                    attachment.rejectionMessage == nil
                else { return nil }

                let stateStore = workspace.mediaDownloadStateStore(for: message, attachment: attachment)
                return await VoiceNoteAutoplayPayloadLoader.resolve(
                    stateStore: stateStore,
                    allowsAutomaticDownload: !policy.requiresManualDownload(for: attachment, in: message),
                    isStillValid: { [weak workspace] in
                        guard let workspace else { return false }
                        return workspace.activeAccountId == accountId
                            && workspace.selectedChat?.id == groupIdHex
                            && !isDeletedInSnapshot()
                    },
                    startDownload: { [weak workspace] in
                        guard let workspace else { return }
                        await workspace.loadMediaAttachment(attachment, for: message)
                    }
                )
            }
        )
    }

    /// Photos open immediately, using library order when the clicked photo is already loaded.
    /// Video Full Screen keeps its own history lookup.
    private func openBubbleMedia(_ gallery: MessageImageGalleryPresentation) {
        let attachment = gallery.imageAttachments[gallery.initialIndex]
        if attachment.kind == .video {
            guard attachment.localTarget(in: gallery.message) != nil else { return }
            var request = gallery
            if case .loaded(let download) = workspace.mediaDownloadState(for: gallery.message, attachment: attachment) {
                request.transcriptVideo = download
            }
            pendingBubbleMedia = request
            return
        }

        pendingBubbleMedia = nil
        if let target = attachment.localTarget(in: gallery.message), mediaViewer != nil,
            var presentation = SharedMediaViewerPresentation.loaded(target, in: attachmentModel)
        {
            if case .loaded(let download) = workspace.mediaDownloadState(for: gallery.message, attachment: attachment) {
                presentation.initialDownload = download
            }
            openSharedMediaViewer(presentation, clickedIn: gallery.message)
        } else {
            openTranscriptGallery(gallery)
        }
    }

    private func resolveBubbleMedia(_ gallery: MessageImageGalleryPresentation) async {
        let attachment = gallery.imageAttachments[gallery.initialIndex]
        guard let target = attachment.localTarget(in: gallery.message) else { return }
        let presentation = await SharedMediaViewerPresentation.opening(target, in: attachmentModel)
        guard !Task.isCancelled, pendingBubbleMedia == gallery else { return }
        pendingBubbleMedia = nil
        if var presentation, mediaViewer != nil {
            presentation.initialDownload = gallery.transcriptVideo
            if let player = gallery.inlineVideoPlayer {
                let seconds = player.currentTime().seconds
                presentation.initialPlayback = .init(
                    seconds: seconds.isFinite ? max(0, seconds) : 0, isPaused: player.timeControlStatus == .paused)
                player.pause()
            }
            openSharedMediaViewer(presentation, clickedIn: gallery.message)
        } else {
            openTranscriptGallery(gallery)
        }
    }

    /// The fallback when the viewer can't open the item: the transcript's gallery, for photos
    /// only. A video it can't find stays playable in its bubble; the gallery shows no video.
    private func openTranscriptGallery(_ gallery: MessageImageGalleryPresentation) {
        guard gallery.imageAttachments[gallery.initialIndex].kind != .video else { return }
        imageGallery = gallery
    }

    /// Opens the viewer over the whole window, naming each item's sender as the transcript does
    /// for the chat's loaded messages (and the message a photo was clicked in), then from Chat
    /// Info's roster where that is loaded for this chat.
    private func openSharedMediaViewer(
        _ presentation: SharedMediaViewerPresentation,
        clickedIn message: MessageItem? = nil
    ) {
        pendingBubbleMedia = nil
        imageGallery = nil
        var senders: [String: SharedMediaViewerSender] = [:]
        func addSender(of message: MessageItem, replacing: Bool) {
            let key = message.senderAccountIdHex.lowercased()
            guard replacing || senders[key] == nil else { return }
            let pictureURL =
                message.isOutgoing
                ? workspace.activeAccount?.sanitizedPictureURL
                : RemoteImageURLPolicy.sanitizedURL(from: message.senderPictureURL)
            senders[key] = SharedMediaViewerSender(
                accountIdHex: message.senderAccountIdHex, displayName: message.senderName, pictureURL: pictureURL)
        }
        if workspace.selectedChat?.id == chat.id {
            for loaded in workspace.selectedMessages { addSender(of: loaded, replacing: false) }
        }
        if let message { addSender(of: message, replacing: true) }
        if let snapshot = workspace.groupDetailsSnapshot, snapshot.groupIdHex == chat.id {
            for member in snapshot.members {
                let pictureURL =
                    member.isSelf
                    ? workspace.activeAccount?.sanitizedPictureURL
                    : RemoteImageURLPolicy.sanitizedURL(
                        from: workspace.peerProfileFFICache[member.id]?.resolved.profilePicture)
                senders[member.id.lowercased()] = SharedMediaViewerSender(
                    accountIdHex: member.id, displayName: member.displayName,
                    pictureURL: pictureURL ?? senders[member.id.lowercased()]?.pictureURL)
            }
        }
        mediaViewer?.present(presentation, model: attachmentModel, senders: senders)
    }

    private func invalidateConversationPresentation() {
        composerPanels.reset(in: workspace, model: model)
        isPollComposerPresented = false
        imageGallery = nil
        pendingBubbleMedia = nil
        isSharedMediaLibraryPresented = false
        sharedMediaCategory = .media
        mediaViewer?.dismiss()
        workspace.cancelMessageSelection()
        workspace.cancelForwarding()
        workspace.messageInfoTarget = nil
        workspace.closeGroupImagePicker()
        workspace.closeContactDetails()
        if workspace.isGroupDetailsPresented {
            workspace.closeGroupDetails()
        }
    }

    /// `chat`, drawing the conversation header's retained MDK avatar when its chat-list row
    /// carried no local picture (a chat opened from search, or one outside the list window), so
    /// the toolbar does not fall back to fetching a URL MDK already holds bytes for.
    private var chatWithHeaderAvatar: ChatItem {
        guard chat.groupImagePayload == nil,
            let reference = model.snapshot?.header.avatarAsset?.reference,
            let payload = AvatarAssetReads.drawablePayload(avatarAssets.bytesByReference[reference])
        else { return chat }
        return chat.replacingGroupImagePayload(payload)
    }

    /// Runs one staging batch and keeps what it refused next to the composer it was meant for.
    private func stageMediaAttachments(_ stage: () async -> AttachmentStagingResult) async {
        let chatId = chat.id
        await model.attempt {
            let result = await stage()
            // `chat` is this view value's copy; the workspace knows which chat is on screen now. A
            // batch whose chat was switched away must not put its tiles over the new chat's.
            guard workspace.selectedChat?.id == chatId else { return nil }
            attachmentRejections = ComposerAttachmentRejections.merging(
                result, forChat: chatId, into: attachmentRejections)
            return result.failure
        }
    }

    /// What the transcript hides from this chat, which search must skip as well.
    private var searchExclusions: ConversationSearchExclusions {
        ConversationSearchExclusions(
            blockedSenders: blockedUsersModel.blockedAccountIDs,
            hiddenMessageIds: workspace.activeAccountId.map {
                workspace.hiddenMessageIds(accountId: $0, groupIdHex: chat.id)
            } ?? []
        )
    }

    /// Keep input in a foreground viewer, Find, the recipient picker or message selection.
    /// Sending and dictation can own Escape without leaving the covered composer focused.
    private var libraryAllowsEntryFocus: Bool {
        imageGallery == nil && !model.search.isActive && !workspace.isNewChatComposerVisible
            && !workspace.isTimelineSelectionMode && session.accountScope?.globalMessageSearch.isActive != true
    }

    private var libraryEscapeAction: (() -> Void)? {
        guard mediaViewer?.content == nil, libraryAllowsEntryFocus, !model.dictation.isActive else { return nil }

        // While the library has focus, the composer field cannot receive its editor commands.
        // One Escape handles one draft action before the sidebar selection or navigation.
        if workspace.editingMessageContext != nil {
            guard !workspace.isSending else { return nil }
            return { workspace.cancelEditingMessage() }
        }
        if workspace.replyDraftContext != nil {
            guard !workspace.isSending else { return nil }
            return { workspace.cancelReply() }
        }
        if workspace.isRecordingVoiceMessage {
            return { Task { await model.attempt { await workspace.finishVoiceRecording() } } }
        }
        guard session.accountScope?.chatListSelection.isActive != true else { return nil }
        return { isSharedMediaLibraryPresented = false }
    }

    private func openSearch() {
        guard !workspace.isTimelineSelectionMode else { return }
        model.search.exclusions = searchExclusions
        model.search.activate()
        openedSearch = model.search
    }

    private func openSearch(withQuery query: String, anchorMessageId: String? = nil) {
        guard !workspace.isTimelineSelectionMode else { return }
        model.search.exclusions = searchExclusions
        model.search.activate(withQuery: query, anchorMessageId: anchorMessageId)
        openedSearch = model.search
    }

    private func closeSearch() {
        endSearch()
        composerFocusRequester.request()
    }

    /// Puts Find away without returning focus to the composer, which selection mode hides.
    private func endSearch() {
        coveredFindToRefresh = nil
        searchRevealTask?.cancel()
        searchRevealTask = nil
        model.search.end()
        openedSearch = nil
    }

    private func revealSearchMatch(_ navigation: ConversationSearchNavigation) {
        let previous = searchRevealTask
        let search = model.search
        searchRevealTask = Task {
            await previous?.value
            // A later step superseded this one while the previous jump ran.
            guard !Task.isCancelled, search.navigation == navigation else { return }
            // Only a message that is gone drops the match. A failed jump (stale twice, storage
            // busy) or a chat switch mid-jump leaves it counted for the next step to retry.
            if await revealMessage(navigation.messageId) == .unavailable, !Task.isCancelled,
                search.navigation == navigation
            {
                search.matchUnavailable(navigation.messageId)
            }
        }
    }

    /// Scrolls to a message, jumping the window to it first when it is not loaded.
    @discardableResult
    private func revealMessage(_ messageId: String) async -> MessageRevealOutcome {
        if !workspace.selectedTimelineContainsMessage(messageId) {
            switch await model.jump(to: messageId) {
            case .landed: break
            case .notFound: return .unavailable
            case .failed: return .failed
            }
        }
        guard workspace.selectedChat?.id == chat.id else { return .failed }
        // The window holds the message but the transcript does not draw it (hidden, blocked).
        guard workspace.selectedTimelineContainsMessage(messageId) else { return .unavailable }
        // A message in a subagent's thread opens that thread (and the ones around it) at it; one in
        // the main chat closes any thread open in its place.
        let request = TranscriptScrollRequest(target: .center(id: messageId))
        model.agents.scroll(request, inThreads: agentTranscript().threadPath(to: messageId) ?? [])
        return .shown(requestId: request.id)
    }

    /// The conversation's agent rows, as the body reads them.
    private func agentTranscript() -> AgentTranscript {
        model.agents.transcript(
            displayItems: workspace.selectedTimelineDisplayItems,
            localAccountIdHex: model.account.accountIdHex
        )
    }

    private func slashCommands(in transcript: AgentTranscript) -> [AgentSlashCommandCandidate] {
        AgentSlashCommandQuery.candidates(
            from: transcript.agents,
            npubForAccountIdHex: { session.accountScope?.runtime.npub(accountIdHex: $0) }
        )
    }

    /// Re-attaches any window that does not follow the tail, not only one with newer history: an
    /// unread open can hold the newest row yet stop taking arrivals, so a GIF or poll sent from
    /// it (which inserts no pending row) would otherwise land below the old foot.
    private func jumpToNewest() async {
        if !model.isFollowingTail {
            await model.returnToLatest()
        }
        guard workspace.selectedChat?.id == chat.id else { return }
        model.agents.scroll(TranscriptScrollRequest(target: .bottom), inThreads: [])
    }

    private func resetForNewChat() {
        pinnedDate.reset()
        coveredFindToRefresh = nil
        searchRevealTask?.cancel()
        searchRevealTask = nil
        if let openedSearch, openedSearch !== model.search { openedSearch.end() }
        openedSearch = nil
        isPinnedToBottom = false
        isThreadAtBottom = false
        model.agents.leavePane()
        openingRequestId = nil
        hasLanded = false
        openedModel = nil
        isActivelyScrolling = false
        hoverSelectionCoordinator.reset()
        composerPanels.composerMentionContext = nil
        composerPanels.composerMentionInsertion = nil
    }

    /// Starts a newly presented window where this open should begin, once per model: at the
    /// unread divider (the first unread message's row draws it at its top), at a pending
    /// navigation target (the navigation task scrolls there), or at the newest message.
    private func applyOpeningPosition(_ key: TranscriptOpeningKey) {
        guard key.hasPresentedWindow, openedModel != key.model else { return }
        openedModel = key.model
        hasLanded = false
        if let navigation = workspace.pendingMessageNavigation, navigation.groupId == chat.id {
            return
        }
        let target: TranscriptScrollTarget
        if let divider = model.unreadDivider, workspace.selectedTimelineContainsMessage(divider.messageIdHex) {
            // A first unread message in a subagent's thread draws its divider on the thread's
            // outermost task row, which the main chat shows.
            target = .top(id: agentTranscript().mainChatRow(for: divider.messageIdHex), inset: 8)
        } else {
            target = .bottom
        }
        let request = TranscriptScrollRequest(target: target)
        openingRequestId = request.id
        // Every open starts in the main chat.
        model.agents.scroll(request, inThreads: [])
    }

    private func scrollRequestApplied(_ id: UUID) {
        guard id == openingRequestId else { return }
        land()
    }

    /// The open is where it should start: from here what is on screen counts.
    private func land() {
        openingRequestId = nil
        hasLanded = true
        readingPositionChanged()
    }

    /// The table's visible rows or foot changed.
    private func viewportChanged(_ viewport: TranscriptViewport) {
        let ids = Set(viewport.visibleRowIds)
        model.setVisibleMessageIds(
            ids.filter(workspace.selectedTimelineContainsMessage),
            isAtBottom: viewport.isAtBottom && !isShowingThread
        )
        if isShowingThread {
            isThreadAtBottom = viewport.isAtBottom
        } else {
            isPinnedToBottom = viewport.isAtBottom
        }
        guard hasLanded else { return }
        // A foot that re-attaches the window must not also start an older page in the same turn:
        // both would quote one revision, and the loser's retry could page the re-attached tail.
        let returnsToLatest = handleFoot()
        readingPositionChanged(pages: !returnsToLatest)
    }

    /// A subagent's thread fills the pane. Its rows are a gap-filled subset of the window, so the
    /// window's paging and foot never act on it, and its own rows and foot set what is read.
    private var isShowingThread: Bool { !model.agents.threadPath.isEmpty }

    /// The hidden margin kept below the toolbar's measured overlap before rows start to fade in,
    /// so no text reads right under the chat's subtitle. None under the Find or thread bar: the
    /// table starts below the bar, and rows fade in right below it.
    private var transcriptTopGap: CGFloat {
        model.search.isActive || isShowingThread ? 0 : TranscriptPinnedDateView.toolbarGap
    }

    /// The reader's position counts from here: page toward the edge they are near and mark what
    /// they have reached.
    private func readingPositionChanged(pages: Bool = true) {
        updateReadableMessages()
        if pages, !isShowingThread { requestPageIfNeeded() }
        if !isActivelyScrolling { markVisibleMessagesRead() }
    }

    private func updateReadableMessages() {
        guard hasLanded else {
            model.setReadableMessageIds([])
            return
        }
        // In a thread, the thread's own order and foot: its lowest visible row is read once the
        // reader reaches its bottom or a later row, as in the main chat.
        let threadMessageIds = model.agents.threadPath.last.map { agentTranscript().threads[$0]?.map(\.id) ?? [] }
        model.setReadableMessageIds(
            timelineReadableMessageIds(
                visibleMessageIds: model.visibleMessageIds,
                messageIDs: threadMessageIds ?? workspace.selectedMessageIDs,
                isAtBottom: threadMessageIds == nil ? isPinnedToBottom : isThreadAtBottom
            )
        )
    }

    /// Loads history toward the edge the visible messages are near (`timelinePageRequest`). The
    /// table keeps the reader's row in place as the page lands, so nothing is restored afterwards.
    /// A page that lands without moving the visible rows reports no viewport change, so the next
    /// page is checked here whenever the window actually grew.
    private func requestPageIfNeeded() {
        guard hasLanded, !model.isPaging, !isShowingThread else { return }
        let paging = workspace.selectedTimelinePaging
        let messageIDs = workspace.selectedMessageIDs
        guard
            let request = timelinePageRequest(
                visibleMessageIds: model.visibleMessageIds,
                // The rows the main chat shows: a run of subagent thread rows at the window's edge
                // is not drawn there, so the reader is at that edge sooner than the window says.
                messageIDs: agentTranscript().mainMessageIds,
                hasMoreBefore: paging.hasMoreBefore,
                hasMoreAfter: paging.hasMoreAfter
            )
        else { return }
        TimelineSignpost.scroll.emitEvent(request.direction == .older ? "loadOlderTriggered" : "loadNewerTriggered")
        let groupIdHex = model.groupIdHex
        let edgesBefore = [messageIDs.first, messageIDs.last]
        Task {
            await model.page(request.direction, visibleAnchorMessageIdHex: request.visibleAnchorMessageId)
            let messageIDs = workspace.selectedMessageIDs
            guard workspace.selectedChat?.id == groupIdHex,
                [messageIDs.first, messageIDs.last] != edgesBefore
            else { return }
            requestPageIfNeeded()
        }
    }

    /// At the foot of the window: load the next page, or re-attach a retained window to the tail
    /// (`timelineFootAction`). Returns whether it re-attached.
    @discardableResult
    private func handleFoot() -> Bool {
        guard hasLanded, !model.isPaging, !isShowingThread else { return false }
        switch timelineFootAction(
            isAtBottom: isPinnedToBottom,
            hasMoreAfter: workspace.selectedTimelinePaging.hasMoreAfter,
            isFollowingTail: model.isFollowingTail
        ) {
        case .none:
            return false
        case .loadNewer:
            requestPageIfNeeded()
            return false
        case .returnToLatest:
            Task { await model.returnToLatest() }
            return true
        }
    }

    /// Marks the newest reached activity row read, while the conversation is actually on screen.
    private func markVisibleMessagesRead() {
        let visible = model.readableMessageIds
        guard hasLanded, !visible.isEmpty, workspace.selectedConversationIsVisible(),
            let client = workspace.client, let account = workspace.activeAccount
        else { return }
        let groupIdHex = chat.id
        Task {
            await workspace.markLatestVisibleMessageRead(
                groupIdHex: groupIdHex,
                account: account,
                client: client,
                within: visible
            )
        }
    }
}

/// What the conversation footer shows and where, shared with the views that float beside it.
private enum ConversationFooterLayout {
    /// From the conversation's sides to the composer and the notices that replace it: the
    /// conversation's 16 pt side line, which the header's avatar and the transcript keep too.
    static let horizontalInset: CGFloat = 16
    /// From the window's bottom edge to the composer: the same as its sides, so it sits evenly in
    /// the conversation's bottom corners.
    static let bottomInset: CGFloat = horizontalInset
    /// The footer's coordinate space, for controls that place something relative to its edges.
    nonisolated static let coordinateSpace = "conversationFooter"

    /// Whether the footer holds the composer rather than a notice in its place. Mirrors the
    /// order of the footer's notices in `ConversationView.body`.
    static func showsComposer(for chat: ChatItem, isBlockedDirectPeer: Bool) -> Bool {
        chat.lifecycle.allowsMessaging && !chat.isNoLongerMember && !isBlockedDirectPeer
            && !chat.pendingConfirmation
            && !BlockedLeavePresentation.isBlocked(
                leaveRequestPending: chat.leaveRequestPending, leaveBlocked: chat.leaveBlocked)
    }
}

/// Owns the responder/selection revision token and `.focusedSceneValue(\.conversationSearch, ...)`
/// in its own modifier scope so caret moves and AppKit focus notifications re-validate Edit ▸ Find
/// menu items without invalidating `ConversationView.body` or rebuilding the transcript rows.
struct ConversationSearchCommandModifier: ViewModifier {
    let accountID: String
    let chatID: String
    let model: ConversationSearchViewModel
    let open: () -> Void
    var hasMessages: Bool = true
    let useSelectionForFind: (String) -> Void

    @State private var selectionRevision = 0

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(
                \.conversationSearch,
                ConversationSearchCommand(
                    accountID: accountID,
                    chatID: chatID,
                    model: model,
                    open: open,
                    hasMessages: hasMessages,
                    selectionRevision: selectionRevision,
                    selectedTextForFind: {
                        ConversationFindSelection.selectedQuery(from: NSApp.keyWindow?.firstResponder)
                    },
                    useSelectionForFind: useSelectionForFind
                )
            )
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in
                selectionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                selectionRevision &+= 1
            }
            .onChange(of: chatID) { _, _ in
                selectionRevision &+= 1
            }
            .onChange(of: accountID) { _, _ in
                selectionRevision &+= 1
            }
    }
}

/// Shared mutable state between `ConversationComposerControls` (inside the footer) and
/// `ConversationComposerOverlays` (floating over the transcript). Observed only by those two leaf
/// scopes so composer interactions never invalidate `ConversationView.body`.
@MainActor
@Observable
final class ComposerPanelState {
    var isComposerEmojiPickerPresented = false
    /// The words dictation has written into the field so far; nil while not dictating.
    var dictationInsertion: ComposerDictationInsertion? {
        didSet {
            // The last state of the run, kept for words that finish settling after the chat has
            // gone away; clearing the field's insertion leaves it as it was.
            if let dictationInsertion, dictationInsertion.attempt === dictationSettleTarget {
                dictationSettleTarget?.insertion = dictationInsertion
            }
        }
    }
    /// Where the current run's words land if the chat goes away while they settle.
    @ObservationIgnored private var dictationSettleTarget: ComposerDictationSettleTarget?
    var composerEmojiInsertion: ComposerEmojiInsertion?
    var composerMentionContext: ComposerMentionContext?
    /// The picker row Tab or Return would take. Back to the top whenever the "@query" changes.
    var mentionHighlightIndex = 0
    var composerMentionInsertion: ComposerMentionInsertion?
    var composerSlashContext: ComposerSlashCommandContext?
    /// The slash-command row Tab or Return would take. Resets whenever the "/query" changes.
    var slashHighlightIndex = 0
    /// Whether the emoji panel opened from the + menu's Custom Emoji, scrolled to them.
    var composerEmojiPickerStartsAtCustom = false
    var emojiButtonAnchor = ComposerControlAnchor()
    var attachmentButtonAnchor = ComposerControlAnchor()
    var isComposerExpanded = false
    var isHoveringComposerField = false
    /// The pointer over the draft's text, which SwiftUI's hover cannot see (an AppKit text view).
    var isHoveringComposerText = false
    /// The pointer is on the expand pill, which stands over the field's top edge: it keeps the
    /// pill up while the pointer moves from the field onto it.
    var isHoveringExpandPill = false
    /// The pill stays up a moment after the pointer leaves the field and the pill, so it survives
    /// the strip between the text and the field's top edge that neither hover sees.
    var isExpandPillShown = false
    /// The macOS 26 `+` menu's entries while it is open (nil when closed), drawn over the whole
    /// conversation because the footer that holds the `+` clips what grows out of it.
    var attachmentMenuOptions: [ComposerAttachmentOption]?
    var attachmentMenuHighlight: ComposerAttachmentOption?
    var attachmentMenuChoice: ComposerAttachmentOption?
    /// Measured height of the composer input row (excluding `AgentActivityBar` and upper notices),
    /// so completion pickers float directly above the text input.
    var composerFieldHeight: CGFloat = MessagesLayout.composerControlSize
    /// Where the field's caret is, read when dictation starts. Not observed: it changes with every
    /// caret move and nothing redraws from it.
    @ObservationIgnored let composerCaret = ComposerCaretTracker()
    let composerTextScroll = ComposerTextScroll()

    func dismissAttachmentMenu() {
        attachmentMenuOptions = nil
        attachmentMenuHighlight = nil
        attachmentMenuChoice = nil
    }

    func closeAttachmentMenu() {
        attachmentMenuHighlight = nil
        withAnimation(.snappy(duration: 0.24)) { attachmentMenuOptions = nil }
    }

    func openComposerEmojiPicker(atCustomEmoji: Bool, canShow: Bool) {
        guard canShow else { return }
        composerEmojiPickerStartsAtCustom = atCustomEmoji
        isComposerEmojiPickerPresented = true
    }

    func closeComposerEmojiPicker() {
        guard isComposerEmojiPickerPresented else { return }
        isComposerEmojiPickerPresented = false
        composerCaret.focusPreservingSelection()
    }

    func reset(in workspace: WorkspaceState, model: ConversationViewModel) {
        composerEmojiInsertion = nil
        cancelDictation(in: workspace, model: model, restoringDraft: false)
        isComposerEmojiPickerPresented = false
        isComposerExpanded = false
        composerCaret.reset()
        dismissAttachmentMenu()
        composerMentionContext = nil
        composerMentionInsertion = nil
        composerSlashContext = nil
        slashHighlightIndex = 0
    }

    func mentionCandidates(
        for context: ComposerMentionContext,
        in workspace: WorkspaceState,
        model: ConversationViewModel,
        avatarAssets: AvatarAssetStore
    ) -> [ComposerMentionCandidate] {
        workspace.mentionCandidates(
            matching: context.query,
            projectedIdentities: model.snapshot?.identities ?? [],
            avatarBytesByReference: avatarAssets.bytesByReference
        )
    }

    func highlightedMentionIndex(in candidates: [ComposerMentionCandidate]) -> Int {
        min(mentionHighlightIndex, max(candidates.count - 1, 0))
    }

    func highlightedSlashIndex(in candidates: [AgentSlashCommandCandidate]) -> Int {
        min(slashHighlightIndex, max(candidates.count - 1, 0))
    }

    @discardableResult
    func insertSlashCommand(
        _ candidate: AgentSlashCommandCandidate,
        for context: ComposerSlashCommandContext,
        isDirectChat: Bool,
        in workspace: WorkspaceState
    ) -> Bool {
        guard workspace.selectedComposerDraftKey != nil else { return false }
        let payload = candidate.insertion(
            isDirectChat: isDirectChat,
            followedByWhitespace: context.followedByWhitespace,
            existingMentions: workspace.composerMentionSelections,
            existingDraft: workspace.draftText
        )
        var insertion = makeInsertion(
            emoji: payload.text,
            range: context.tokenRange,
            in: workspace
        )
        insertion.requestsFocus = true
        insertion.addedMention = payload.mention
        composerEmojiInsertion = insertion
        composerSlashContext = nil
        return true
    }

    @discardableResult
    func prependSlashCommand(
        commandName: String,
        agentAccountIdHex: String,
        candidates: [AgentSlashCommandCandidate],
        isDirectChat: Bool,
        in workspace: WorkspaceState
    ) -> Bool {
        guard workspace.selectedComposerDraftKey != nil else { return false }
        let agentKey = agentAccountIdHex.lowercased()
        let candidate =
            candidates.first {
                $0.agentAccountIdHex == agentKey
                    && $0.command.name.caseInsensitiveCompare(commandName) == .orderedSame
            }
            ?? AgentSlashCommandCandidate(
                id: "\(agentKey)|\(commandName.lowercased())",
                command: AgentCommand(name: commandName),
                agentAccountIdHex: agentKey,
                agentDisplayName: "",
                agentNpub: nil,
                agentName: nil
            )
        let payload = candidate.insertion(
            isDirectChat: isDirectChat,
            followedByWhitespace: false,
            existingMentions: workspace.composerMentionSelections,
            existingDraft: workspace.draftText
        )
        var insertion = makeInsertion(
            emoji: payload.text,
            range: NSRange(location: 0, length: 0),
            in: workspace
        )
        insertion.requestsFocus = true
        insertion.addedMention = payload.mention
        composerEmojiInsertion = insertion
        composerSlashContext = nil
        return true
    }

    @discardableResult
    func insertMention(
        _ candidate: ComposerMentionCandidate,
        for context: ComposerMentionContext,
        in workspace: WorkspaceState
    ) -> Bool {
        guard let draftKey = workspace.selectedComposerDraftKey else { return false }
        composerMentionInsertion = ComposerMentionInsertion(
            scope: draftKey,
            context: context,
            candidate: candidate
        )
        composerMentionContext = nil
        return true
    }

    func makeInsertion(
        emoji: String,
        range: NSRange? = nil,
        in workspace: WorkspaceState
    ) -> ComposerEmojiInsertion {
        ComposerEmojiInsertion(
            emoji: emoji, range: range, draftKey: workspace.selectedComposerDraftKey,
            editedMessageID: workspace.editingMessageContext?.targetMessageId,
            expectedText: ComposerEditorText(workspace.draftText), requestsFocus: range == nil
        )
    }

    func validateInsertion(
        _ insertion: ComposerEmojiInsertion,
        editorText: String,
        in workspace: WorkspaceState,
        model: ConversationViewModel
    ) -> Bool {
        guard composerEmojiInsertion?.id == insertion.id else { return false }
        guard let key = insertion.draftKey, key == workspace.selectedComposerDraftKey,
            insertion.editedMessageID == workspace.editingMessageContext?.targetMessageId,
            insertion.expectedText == ComposerEditorText(workspace.draftText),
            insertion.expectedText == ComposerEditorText(editorText)
        else {
            composerEmojiInsertion = nil
            cancelDictation(in: workspace, model: model, restoringDraft: false)
            return false
        }
        return true
    }

    func startDictation(in workspace: WorkspaceState, model: ConversationViewModel) {
        guard let draftKey = workspace.selectedComposerDraftKey else { return }
        composerCaret.focusPreservingSelection()
        let base = workspace.draftText
        let target = ComposerDictationSettleTarget()
        dictationSettleTarget = target
        dictationInsertion = ComposerDictationInsertion(
            draftKey: draftKey, base: base, range: composerCaret.selection(in: base),
            originalMentions: workspace.composerMentionSelections,
            editedMessageID: workspace.editingMessageContext?.targetMessageId, attempt: target)
        let settleAway: (DictationResult) -> Void = { [weak workspace] result in
            guard let workspace, let insertion = target.insertion else { return }
            ComposerDictationSettleTarget.settle(result.text, insertion: insertion, in: workspace)
        }
        model.dictation.begin(
            localeIdentifiers: DictationLanguages.candidates,
            restoreDraft: { [weak self, weak workspace, weak model] in
                guard let self, let workspace, let model else { return }
                self.cancelDictation(in: workspace, model: model, restoringDraft: true)
            },
            settleAway: settleAway,
            onFinish: { [weak self, weak workspace, weak model] result in
                guard let workspace else { return }
                // The field may already have moved to another chat, its insertion gone with it,
                // before this chat's model was released: the words still belong to this draft.
                guard let self, let model, let insertion = self.dictationInsertion, insertion.attempt === target,
                    insertion.draftKey == workspace.selectedComposerDraftKey
                else {
                    settleAway(result)
                    return
                }
                self.writeDictation(result.text, isFinal: true, in: workspace, model: model)
            })
    }

    func writeDictation(
        _ text: String,
        isFinal: Bool = false,
        in workspace: WorkspaceState,
        model: ConversationViewModel
    ) {
        guard var insertion = dictationInsertion else { return }
        guard isFinal || (model.dictation.isActive && !insertion.isFinishing) else { return }
        if isFinal { insertion.isFinishing = true }
        guard insertion.pendingID == nil else {
            insertion.waitingText = text
            dictationInsertion = insertion
            return
        }
        guard workspace.selectedComposerDraftKey == insertion.draftKey else {
            // Another chat is selected: words the person already stopped keep settling into
            // their own draft.
            dictationInsertion = nil
            model.dictation.leave()
            return
        }
        guard ComposerEditorText(workspace.draftText) == insertion.expectedDraft else {
            dictationInsertion = nil
            model.dictation.cancel()
            return
        }
        let dictated = DictationTextMerge.insertion(of: text, into: insertion.base, replacing: insertion.range)
        let words = dictated ?? (insertion.base as NSString).substring(with: insertion.range)
        var write = makeInsertion(
            emoji: words,
            range: NSRange(location: insertion.range.location, length: insertion.writtenLength),
            in: workspace
        )
        if dictated == nil { write.restoredMentions = insertion.originalMentions }
        insertion.pendingID = write.id
        insertion.pendingLength = (words as NSString).length
        dictationInsertion = insertion
        composerEmojiInsertion = write
    }

    func dictationInsertionApplied(_ id: UUID, in workspace: WorkspaceState, model: ConversationViewModel) {
        guard var insertion = dictationInsertion, insertion.pendingID == id else { return }
        insertion.pendingID = nil
        insertion.writtenLength = insertion.pendingLength
        insertion.expectedDraft = ComposerEditorText(workspace.draftText)
        let waiting = insertion.waitingText
        insertion.waitingText = nil
        dictationInsertion = insertion
        if let waiting {
            writeDictation(waiting, isFinal: insertion.isFinishing, in: workspace, model: model)
        } else if insertion.isFinishing {
            dictationInsertion = nil
        }
    }

    func cancelDictation(in workspace: WorkspaceState, model: ConversationViewModel, restoringDraft: Bool) {
        guard var insertion = dictationInsertion else {
            if model.dictation.isActive { model.dictation.cancel() }
            return
        }
        dictationInsertion = nil
        if !restoringDraft, workspace.selectedComposerDraftKey != insertion.draftKey {
            // The chat changed: a run already stopped settles into its own draft.
            model.dictation.leave()
        } else {
            model.dictation.cancel()
        }
        if let pendingID = insertion.pendingID, composerEmojiInsertion?.id == pendingID {
            composerEmojiInsertion = nil
        }
        guard restoringDraft,
            workspace.selectedComposerDraftKey == insertion.draftKey,
            ComposerEditorText(workspace.draftText) == insertion.expectedDraft,
            insertion.expectedDraft != ComposerEditorText(insertion.base)
                || workspace.composerMentionSelections != insertion.originalMentions
        else { return }
        insertion.pendingID = nil
        insertion.waitingText = nil
        dictationInsertion = insertion
        writeDictation("", isFinal: true, in: workspace, model: model)
    }

    /// The field is going away with the chat still selected (a window closing, the conversation
    /// unmounting). A run already stopped settles into its draft; one still listening is cancelled.
    func leaveDictation(in workspace: WorkspaceState, model: ConversationViewModel) {
        dictationInsertion = nil
        model.dictation.leave()
    }

    func isFinishingDictation(in model: ConversationViewModel) -> Bool {
        model.dictation.state == .finishing || dictationInsertion?.isFinishing == true
    }
}

/// Hosts the floating composer overlays (mention picker, expand pill, `+` menu, emoji panel) in
/// their own modifier scope so composer panel state changes never invalidate `ConversationView.body`.
private struct ConversationComposerOverlays: ViewModifier {
    let workspace: WorkspaceState
    let session: SessionState
    let chat: ChatItem
    let model: ConversationViewModel
    let avatarAssets: AvatarAssetStore
    let panels: ComposerPanelState
    let isBlockedDirectPeer: Bool
    let floatingComposerHeight: CGFloat
    let canShowEmojiPicker: Bool
    let canShowAttachmentMenu: Bool
    let agentSlashCommands: [AgentSlashCommandCandidate]
    let openPreferences: () -> Void

    func body(content: Content) -> some View {
        @Bindable var panels = panels

        let canShowCompletion =
            !workspace.isTimelineSelectionMode
            && !workspace.isRecordingVoiceMessage
            && workspace.stagedVoiceMessage == nil
            && ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
        let mentionCandidates: [ComposerMentionCandidate] =
            canShowCompletion
            ? (panels.composerMentionContext.map {
                panels.mentionCandidates(for: $0, in: workspace, model: model, avatarAssets: avatarAssets)
            } ?? [])
            : []
        let slashCandidates: [AgentSlashCommandCandidate] =
            canShowCompletion && mentionCandidates.isEmpty && !agentSlashCommands.isEmpty
            ? (panels.composerSlashContext.map {
                AgentSlashCommandQuery.filter(agentSlashCommands, matching: $0.query)
            } ?? [])
            : []
        let pickerLeadingInset =
            ConversationFooterLayout.horizontalInset + ComposerFieldLayout.textColumn
            + (workspace.editingMessageContext == nil
                ? ComposerFieldLayout.fieldLeadingWithAttachmentButton : 0)
        let inputPickerBottomInset =
            ConversationFooterLayout.bottomInset + panels.composerFieldHeight + 6

        content
            .overlay(alignment: .bottomLeading) {
                // Floats directly above the composer input rather than inside the footer, so
                // opening it never changes the footer's measured height and the transcript stays
                // put. It sits on the field's text column, where the "@" or "/" was typed; the
                // caret stays in the field, which keeps the arrows, Tab, Return and Escape.
                if let context = panels.composerMentionContext, !mentionCandidates.isEmpty {
                    ComposerMentionPicker(
                        candidates: mentionCandidates,
                        highlightedIndex: panels.highlightedMentionIndex(in: mentionCandidates),
                        onHighlight: { panels.mentionHighlightIndex = $0 }
                    ) { candidate in
                        panels.insertMention(candidate, for: context, in: workspace)
                    }
                    .padding(.leading, pickerLeadingInset)
                    .padding(.trailing, ConversationFooterLayout.horizontalInset)
                    .padding(.bottom, inputPickerBottomInset)
                } else if let context = panels.composerSlashContext, !slashCandidates.isEmpty {
                    ComposerSlashCommandPicker(
                        candidates: slashCandidates,
                        highlightedIndex: panels.highlightedSlashIndex(in: slashCandidates),
                        onHighlight: { panels.slashHighlightIndex = $0 }
                    ) { candidate in
                        panels.insertSlashCommand(
                            candidate, for: context, isDirectChat: chat.isDirect, in: workspace)
                    }
                    .padding(.leading, pickerLeadingInset)
                    .padding(.trailing, ConversationFooterLayout.horizontalInset)
                    .padding(.bottom, inputPickerBottomInset)
                }
            }
            .overlay(alignment: .bottom) {
                // An overflowing draft shows an expand pill on hover (T08, M-184, M-190).
                // The same hover control folds it back while there are still extra lines.
                // Drawn here, over the conversation, because the footer clips what reaches past
                // its top edge; centred on the field, which starts after the `+`. Its click area
                // reaches down to the field, so the pointer never crosses a gap to reach it.
                if panels.isExpandPillShown, panels.composerTextScroll.exceedsCollapsedHeight,
                    mentionCandidates.isEmpty,
                    slashCandidates.isEmpty,
                    panels.attachmentMenuOptions == nil,
                    canShowCompletion
                {
                    ComposerExpandPill(
                        isExpanded: panels.isComposerExpanded,
                        onHoverChange: { panels.isHoveringExpandPill = $0 }
                    ) {
                        withAnimation(.snappy(duration: 0.22)) { panels.isComposerExpanded.toggle() }
                    }
                    .offset(
                        x: workspace.editingMessageContext == nil
                            ? ComposerFieldLayout.fieldLeadingWithAttachmentButton / 2 : 0
                    )
                    // Clear of the field: its drawn edge sits `fieldGap` above the field's top.
                    .padding(
                        .bottom,
                        floatingComposerHeight + ComposerExpandPill.fieldGap - ComposerExpandPill.hitPadding
                    )
                    .transition(.opacity)
                }
            }
            .onChange(of: panels.composerTextScroll.exceedsCollapsedHeight) { _, exceedsHeight in
                if !exceedsHeight { panels.isComposerExpanded = false }
            }
            // Shown at once on hover; hidden only once the pointer has stayed away a moment.
            // `task(id:)` cancels the pending hide when the pointer comes back.
            .task(id: panels.isHoveringComposerField || panels.isHoveringComposerText || panels.isHoveringExpandPill) {
                if panels.isHoveringComposerField || panels.isHoveringComposerText || panels.isHoveringExpandPill {
                    withAnimation(.easeOut(duration: 0.15)) { panels.isExpandPillShown = true }
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { panels.isExpandPillShown = false }
            }
            .overlay(alignment: .bottomLeading) {
                // The `+` menu (M-179, M-191): a panel of its own above the `+` circle, its
                // leading edge on the circle's, clear of the circle by a small gap.
                if let options = panels.attachmentMenuOptions, canShowAttachmentMenu {
                    ComposerAttachmentPanel(
                        options: options,
                        highlighted: $panels.attachmentMenuHighlight,
                        onSelect: { option in
                            panels.closeAttachmentMenu()
                            panels.attachmentMenuChoice = option
                        },
                        onClose: panels.closeAttachmentMenu, opener: panels.attachmentButtonAnchor
                    )
                    .padding(.leading, ConversationFooterLayout.horizontalInset)
                    .padding(
                        .bottom,
                        ConversationFooterLayout.bottomInset + MessagesLayout.composerControlSize
                            + ComposerAttachmentPanelMetrics.circleGap
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // The emoji panel stands over the transcript above the field's trailing end,
                // with no tail (M-178), in a glass window of its own; like the mention
                // picker it never changes the footer's height. An edit is saved as plain text,
                // so it offers only the standard emoji: custom emoji go out with their images,
                // which only a new message carries.
                ComposerGlassWindow(
                    isPresented: panels.isComposerEmojiPickerPresented && canShowEmojiPicker,
                    pageOpacity: 0.9, opener: panels.emojiButtonAnchor,
                    onOutsideClick: { panels.isComposerEmojiPickerPresented = false }
                ) {
                    ChatEmojiPicker(
                        custom: workspace.editingMessageContext == nil
                            ? CustomEmojiPickerContent.conversation(model) : nil,
                        quickReactions: workspace.quickReactions,
                        onEditQuickReactions: {
                            panels.isComposerEmojiPickerPresented = false
                            openPreferences()
                        },
                        startsAtCustomEmoji: panels.composerEmojiPickerStartsAtCustom,
                        defaults: workspace.preferences.defaults,
                        onDismiss: panels.closeComposerEmojiPicker
                    ) { emoji in
                        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                        panels.composerEmojiInsertion = panels.makeInsertion(emoji: emoji, in: workspace)
                        panels.isComposerEmojiPickerPresented = false
                    }
                }
                .frame(width: 0, height: 0)
                .padding(.trailing, ConversationFooterLayout.horizontalInset)
                .padding(.bottom, floatingComposerHeight + 6)
            }
            .animation(.snappy(duration: 0.2), value: panels.isComposerEmojiPickerPresented)
            .onChange(of: canShowEmojiPicker) { _, canShow in
                if !canShow { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: model.search.isActive) { _, opened in
                if opened { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: session.accountScope?.globalMessageSearch.isActive) { _, opened in
                if opened == true { panels.isComposerEmojiPickerPresented = false }
            }
            .onChange(of: canShowAttachmentMenu) { _, canShow in
                if !canShow { panels.dismissAttachmentMenu() }
            }
    }
}

/// Standalone composer view so high-frequency draft edits, mention/emoji pickers, dictation
/// updates, and voice-recording meter ticks invalidate only the composer instead of
/// `ConversationView.body` and the transcript table.
struct ConversationComposerControls: View {
    let workspace: WorkspaceState
    let chat: ChatItem
    let model: ConversationViewModel
    let avatarAssets: AvatarAssetStore
    let canUseComposer: Bool
    let isBlockedDirectPeer: Bool
    let composerFocusRequester: ComposerFocusRequester
    @Binding var attachmentRejections: ComposerAttachmentRejections?
    let onAttachFiles: () -> Void
    let onCreatePoll: () -> Void
    let onStageMediaAttachments: (@escaping () async -> AttachmentStagingResult) async -> Void
    let onJumpToNewest: () async -> Void
    var panels: ComposerPanelState = ComposerPanelState()
    var blockedUsersModel: BlockedUsersViewModel? = nil
    var composerOwnsEscape: Bool = true
    var canShowEmojiPicker: Bool = true
    var agentSlashCommands: [AgentSlashCommandCandidate] = []

    var body: some View {
        @Bindable var workspace = workspace
        @Bindable var panels = panels

        if let message = model.customEmojiSender.errorMessage {
            ComposerNotice(message: message, onDismiss: model.customEmojiSender.dismissError)
        }

        if let notice = model.dictation.notice {
            DictationNoticeView(notice: notice, controller: model.dictation)
        }

        if let notice = model.voiceRecordingNotice {
            VoiceRecordingNoticeView(notice: notice, onDismiss: model.dismissVoiceRecordingNotice)
        }

        // The draft's translation, above the field it would replace the text of.
        ComposerTranslationCard(
            model: model.composerTranslation,
            currentDraft: translationDraft,
            // As the `+` menu's Translate: not while dictation still writes into the draft.
            canUse: !model.dictation.isActive && !isFinishingDictation,
            onUse: { application in useTranslation(application, panels: panels) }
        )

        // Reply, edit and attachments sit inside the field, above the text. A recording bar takes
        // the field's place, so there they stay stacked above it. Dictation keeps the field: its
        // words arrive at the caret as they are heard.
        let showsTextField =
            !model.isSendingRecordedTake && !workspace.isRecordingVoiceMessage
            && workspace.stagedVoiceMessage == nil
        let showsDraftContext = workspace.editingMessageContext != nil || workspace.replyDraftContext != nil
        let draftContext = ComposerDraftContextView(
            editing: workspace.editingMessageContext,
            reply: workspace.replyDraftContext,
            isEmbedded: showsTextField,
            replyClaimsEscape: workspace.isRecordingVoiceMessage && composerOwnsEscape,
            onCancelReply: { workspace.cancelReply() }
        )

        // A staged recording is presented by the voice-draft bar below, not as a thumbnail.
        // Refused files sit in the same strip as failed tiles, so a selection where every file
        // was refused still shows the strip.
        let rejectedItems = attachmentRejections.flatMap { $0.chatId == chat.id ? $0.items : nil } ?? []
        let showsAttachmentStrip =
            (!workspace.pendingMediaAttachments.isEmpty || !rejectedItems.isEmpty)
            && workspace.stagedVoiceMessage == nil
        let attachmentStrip = PendingMediaDraftStrip(
            attachments: workspace.pendingMediaAttachments,
            isSending: workspace.isSending,
            onRemove: workspace.removePendingMediaAttachment,
            rejections: rejectedItems,
            onDismissRejection: { id in
                attachmentRejections?.remove(id)
                if attachmentRejections?.items.isEmpty == true {
                    attachmentRejections = nil
                }
            }
        )
        // `+` is a glass circle of its own beside the field, as on iOS (M-179). An edit can't
        // attach, so it gives way and the field takes its room.
        let showsAttachmentButton = showsTextField && workspace.editingMessageContext == nil

        if showsTextField || showsDraftContext || showsAttachmentStrip {
            HStack(alignment: .bottom, spacing: ComposerFieldLayout.attachmentButtonSpacing) {
                if showsAttachmentButton {
                    // A GIF goes out as its GIPHY text envelope, through the same durable text
                    // send the conversation model uses, so it needs no composer state of its own.
                    ComposerAttachmentMenu(
                        giphyAPIKey: canUseComposer ? GiphyBuildConfig.current().apiKey : nil,
                        isDisabled: workspace.isSending,
                        onAttachFiles: onAttachFiles,
                        // Not a `sendDraft()`, so the send signal never moves; scroll to it here.
                        sendGIF: { media in
                            try await model.sendText(media.wireText)
                            Task { await onJumpToNewest() }
                        },
                        stickers: canUseComposer && !isBlockedDirectPeer && workspace.editingMessageContext == nil
                            ? model.stickers : nil,
                        sendSticker: { sticker in
                            let reply = workspace.replyDraftContext?.targetMessageId
                            try await model.stickers?.send(sticker, groupIdHex: model.groupIdHex, replyingTo: reply)
                            if let reply, workspace.replyDraftContext?.targetMessageId == reply {
                                workspace.cancelReply()
                            }
                            Task { await onJumpToNewest() }
                        },
                        // Opens the field's emoji picker at the custom emoji (an edit, saved
                        // as plain text, has no + at all).
                        onCustomEmoji: canUseComposer
                            ? { panels.openComposerEmojiPicker(atCustomEmoji: true, canShow: canShowEmojiPicker) }
                            : nil,
                        onCreatePoll: ComposerAttachmentOption.pollsAvailable(
                            in: chat,
                            isPeerBlocked: isBlockedDirectPeer,
                            isEditing: workspace.editingMessageContext != nil
                        ) ? onCreatePoll : nil,
                        // Rare enough to live in the menu rather than the field. Choosing it again
                        // while the card is open translates the draft as it is now.
                        onTranslate: offersTranslation
                            ? { model.composerTranslation.translate(translationDraft) }
                            : nil,
                        menuRequest: $panels.attachmentMenuOptions,
                        chosenOption: $panels.attachmentMenuChoice, closeMenu: panels.closeAttachmentMenu,
                        anchor: panels.attachmentButtonAnchor
                    )
                    .id(workspace.selectedComposerDraftKey)
                }

                // One container, so the strip keeps its identity and scroll position while a
                // dictation or recording bar comes and goes; only its layout and surface change.
                VStack(alignment: .leading, spacing: showsTextField ? 0 : 8) {
                    draftContext
                    if showsAttachmentStrip {
                        attachmentStrip
                            // 4 pt from the field's top and sides, like the Send disc and the
                            // reply card (M-188): the strip's own 2-pt side and 4-pt top inset
                            // count toward it, and below a card its 4-pt top is the gap between them.
                            .padding(.horizontal, showsTextField ? ComposerFieldLayout.innerInset - 2 : 0)
                    }
                    if showsTextField {
                        HStack(alignment: .bottom, spacing: ComposerFieldLayout.columnSpacing) {
                            ComposerMessageInputView(
                                text: $workspace.draftText,
                                // One placeholder: the edit line above already says "Editing message"
                                // (M-28). While dictation starts or listens in an empty field, it
                                // says so where the words will appear.
                                placeholder: model.dictation.state == .starting
                                    ? L10n.string("Getting dictation ready")
                                    : model.dictation.isActive ? L10n.string("Listening…") : L10n.string("Message"),
                                emojiInsertion: panels.composerEmojiInsertion,
                                validateInsertion: { insertion, editorText in
                                    panels.validateInsertion(
                                        insertion, editorText: editorText, in: workspace, model: model)
                                },
                                onEmojiInsertionConsumed: { insertionID in
                                    guard panels.composerEmojiInsertion?.id == insertionID else { return }
                                    panels.composerEmojiInsertion = nil
                                    panels.dictationInsertionApplied(insertionID, in: workspace, model: model)
                                },
                                mentionInsertion: panels.composerMentionInsertion,
                                onMentionInsertionConsumed: { insertionID in
                                    guard panels.composerMentionInsertion?.id == insertionID else { return }
                                    panels.composerMentionInsertion = nil
                                },
                                mentionSelections: $workspace.composerMentionSelections,
                                mentionContextScope: workspace.selectedComposerDraftKey,
                                onMentionContextChange: { context in
                                    if context != panels.composerMentionContext {
                                        panels.mentionHighlightIndex = 0
                                    }
                                    panels.composerMentionContext = context
                                    if context != nil {
                                        workspace.ensureMentionRosterLoaded()
                                    }
                                },
                                onMentionCommand: { command in
                                    guard let context = panels.composerMentionContext else { return false }
                                    let candidates = panels.mentionCandidates(
                                        for: context, in: workspace, model: model, avatarAssets: avatarAssets)
                                    guard !candidates.isEmpty else { return false }
                                    let index = panels.highlightedMentionIndex(in: candidates)
                                    switch command {
                                    case .accept:
                                        return panels.insertMention(candidates[index], for: context, in: workspace)
                                    case .dismiss:
                                        // Closed until the "@query" changes: the text view only reports
                                        // a different one, so the same token doesn't reopen it.
                                        panels.composerMentionContext = nil
                                        return true
                                    case .moveUp, .moveDown:
                                        break
                                    }
                                    // The arrows stay consumed at either end, so the caret never jumps
                                    // while the picker is showing.
                                    panels.mentionHighlightIndex = command.movingHighlight(
                                        index, among: candidates.count)
                                    return true
                                },
                                onSlashContextChange: { context in
                                    if context != panels.composerSlashContext {
                                        panels.slashHighlightIndex = 0
                                    }
                                    panels.composerSlashContext = context
                                },
                                onSlashCommand: { command in
                                    guard !agentSlashCommands.isEmpty,
                                        let context = panels.composerSlashContext
                                    else { return false }
                                    let candidates = AgentSlashCommandQuery.filter(
                                        agentSlashCommands, matching: context.query)
                                    guard !candidates.isEmpty else { return false }
                                    let index = panels.highlightedSlashIndex(in: candidates)
                                    switch command {
                                    case .accept:
                                        return panels.insertSlashCommand(
                                            candidates[index], for: context, isDirectChat: chat.isDirect, in: workspace)
                                    case .dismiss:
                                        panels.composerSlashContext = nil
                                        return true
                                    case .moveUp, .moveDown:
                                        break
                                    }
                                    panels.slashHighlightIndex = command.movingHighlight(
                                        index, among: candidates.count)
                                    return true
                                },
                                onEditCommand: { command in
                                    guard !workspace.isSending else { return false }
                                    switch command {
                                    case .editLastMessage:
                                        guard workspace.editingMessageContext == nil,
                                            let target = ComposerLastMessageEdit.target(
                                                in: workspace.selectedMessages,
                                                paging: workspace.selectedTimelinePaging
                                            )
                                        else { return false }
                                        workspace.startEditingMessage(target)
                                        // Puts the caret at the end of the loaded text, as the Edit action does.
                                        composerFocusRequester.request()
                                        return true
                                    case .cancelEdit:
                                        // Escape first takes back what dictation wrote and stops it.
                                        if model.dictation.isActive {
                                            panels.cancelDictation(in: workspace, model: model, restoringDraft: true)
                                            return true
                                        }
                                        // Escape ends the edit, or else the reply; the typed text stays.
                                        // (An edit holds any reply aside, so only one is ever showing.)
                                        if workspace.editingMessageContext != nil {
                                            workspace.cancelEditingMessage()
                                            return true
                                        }
                                        guard workspace.replyDraftContext != nil else { return false }
                                        workspace.cancelReply()
                                        return true
                                    }
                                },
                                onPasteMedia: { attachments in
                                    guard workspace.editingMessageContext == nil else { return }
                                    Task {
                                        await onStageMediaAttachments {
                                            await workspace.addPastedMediaAttachments(attachments)
                                        }
                                    }
                                },
                                onSend: {
                                    if model.dictation.isActive {
                                        model.dictation.stop()
                                    } else {
                                        sendComposer()
                                    }
                                },
                                focusRequestID: composerFocusRequester.requestID,
                                onFocusRequestConsumed: composerFocusRequester.consume,
                                caret: panels.composerCaret,
                                scroll: panels.composerTextScroll,
                                isExpanded: panels.isComposerExpanded
                            )
                            // AppKit's tracking, not `onHover`, which loses the pointer over the
                            // text view. Behind the text alone: over the trailing controls it
                            // would take their own hover washes away.
                            .background {
                                ComposerHoverTracker { hovering in
                                    // Set without `withAnimation`: the flag only restarts the
                                    // expand pill's `.task(id:)`, which animates on its own.
                                    panels.isHoveringComposerText = hovering
                                }
                            }
                            // Centred on the controls while it is one line; grows upward past them
                            // with the same clearance from the field's edge.
                            .padding(.vertical, ComposerFieldLayout.textVerticalInset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: MessagesLayout.composerInlineControlSize)

                            ComposerTrailingControls(
                                isSending: workspace.isSending,
                                isEmojiPickerOpen: panels.isComposerEmojiPickerPresented,
                                showsVoiceMessage: workspace.canRecordVoiceMessage && !workspace.isSending
                                    && !model.dictation.isActive,
                                isVoiceMessageEnabled: !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording,
                                showsDictation: DictationSupport.isSupportedOS
                                    && workspace.preferences.dictation.isEnabled,
                                isDictationEnabled: !workspace.isSending && !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording && !isFinishingDictation,
                                isDictating: model.dictation.isActive,
                                // `canRecordVoiceMessage` is exactly "nothing to send and not editing",
                                // the complement of the content `canSend` needs, so Send and Voice
                                // trade places (M-180). An edit shows Save only once it changed.
                                showsSend: !workspace.canRecordVoiceMessage || workspace.isSending,
                                isEditing: workspace.editingMessageContext != nil,
                                canSend: workspace.canSend && !isFinishingDictation && editHasChanges(),
                                emojiAnchor: panels.emojiButtonAnchor,
                                onEmoji: {
                                    if panels.isComposerEmojiPickerPresented {
                                        panels.closeComposerEmojiPicker()
                                    } else {
                                        panels.openComposerEmojiPicker(
                                            atCustomEmoji: false, canShow: canShowEmojiPicker)
                                    }
                                },
                                onVoiceMessage: {
                                    Task {
                                        // The microphone would take the spoken passage into the take.
                                        // Paused as the recording starts, so nothing resumes it in between.
                                        model.readAloud.pause()
                                        model.showVoiceRecordingNotice(await workspace.startVoiceRecording())
                                    }
                                },
                                onDictate: {
                                    if model.dictation.isActive {
                                        model.dictation.stop()
                                    } else {
                                        // Dictation would transcribe the spoken passage.
                                        model.readAloud.pause()
                                        panels.startDictation(in: workspace, model: model)
                                    }
                                },
                                onSend: sendComposer,
                                onCancelDictation: model.dictation.isActive
                                    ? { panels.cancelDictation(in: workspace, model: model, restoringDraft: true) }
                                    : nil,
                                onCancelEdit: { workspace.cancelEditingMessage() }
                            )
                        }
                        .padding(.leading, ComposerFieldLayout.textColumn)
                        .padding(.trailing, ComposerFieldLayout.edgeInset)
                        .padding(.vertical, ComposerFieldLayout.textLineInset)
                        .frame(minHeight: MessagesLayout.composerControlSize)
                        // A draft taller than the field: a thin knob on the field's far edge, 4 pt
                        // in from it, from where the field's top corner meets its straight edge
                        // (or 4 pt below what stands above the text) to 4 pt above Send.
                        .overlay(alignment: .topTrailing) {
                            if panels.composerTextScroll.overflows {
                                ComposerScrollKnob(
                                    position: panels.composerTextScroll.position,
                                    proportion: panels.composerTextScroll.proportion,
                                    onScroll: panels.composerTextScroll.scroll(to:)
                                )
                                .padding(
                                    .top,
                                    showsDraftContext || showsAttachmentStrip
                                        ? ComposerFieldLayout.innerInset : MessagesLayout.composerFieldCornerRadius
                                )
                                .padding(.trailing, ComposerFieldLayout.innerInset - 2)
                                .padding(
                                    .bottom,
                                    4 + MessagesLayout.composerInlineControlSize + ComposerFieldLayout.innerInset)
                            }
                        }
                        .accessibilityIdentifier("composer.message")
                    }
                }
                .background {
                    if showsTextField {
                        MessagesComposerFieldBackground()
                    }
                }
                // The field's margins and controls; the text view inside reports its own hover.
                // Set without `withAnimation`: the flag only restarts the expand pill's `.task(id:)`,
                // which animates on its own, and animating here triggers reentrant footer layout.
                .onHover { hovering in
                    panels.isHoveringComposerField = hovering
                }
                // Dictated words reach the field as they are heard.
                .onChange(of: model.dictation.transcript) { _, transcript in
                    panels.writeDictation(transcript.text, in: workspace, model: model)
                }
                .onChange(of: panels.dictationInsertion.map { _ in ComposerEditorText(workspace.draftText) }) {
                    _, draft in
                    // The editor acknowledges each dictation write before this update. A different
                    // draft came from another edit, even if the recognizer has gone quiet.
                    if let insertion = panels.dictationInsertion, draft != insertion.expectedDraft {
                        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                    }
                }
                // Words spoken for one draft never land in another: starting or ending an edit
                // swaps the draft, and a notice replacing the composer (a block, a removal,
                // selection mode) takes the field away with the dictation still running.
                .onChange(of: showsTextField) { _, visible in
                    if !visible { panels.cancelDictation(in: workspace, model: model, restoringDraft: false) }
                }
                .onChange(of: workspace.editingMessageContext?.targetMessageId) { _, _ in
                    panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                }
                .onChange(of: workspace.selectedComposerDraftKey) { _, _ in
                    panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
                }
                // A translation belongs to the exact draft it was made from: an edit to the text or
                // its mentions, dictated words, another chat or another edited message retire it.
                .onChange(of: translationDraft, initial: true) { _, draft in
                    model.composerTranslation.draftDidChange(draft)
                }
                .onDisappear {
                    panels.composerEmojiInsertion = nil
                    panels.leaveDictation(in: workspace, model: model)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { newHeight in
                guard newHeight > 0, abs(newHeight - panels.composerFieldHeight) > 1 else { return }
                panels.composerFieldHeight = newHeight
            }
        }

        if model.isSendingRecordedTake {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Sending…"))
            }
            .accessibilityElement(children: .combine)
            .modifier(VoiceComposerFieldSurface())
        } else if workspace.isRecordingVoiceMessage {
            VoiceRecordingComposerView(
                samples: workspace.voiceRecordingSamples,
                durationSeconds: workspace.voiceRecordingDurationSeconds,
                // As dictation does: Escape stops the take unless the search strip's field binds it,
                // or a reply above still takes it first.
                claimsEscape: composerOwnsEscape && workspace.replyDraftContext == nil,
                onStop: {
                    Task { await model.attempt { await workspace.finishVoiceRecording() } }
                },
                onCancel: workspace.cancelVoiceRecording,
                onSend: sendVoiceRecording
            )
        } else if let stagedVoiceMessage = workspace.stagedVoiceMessage {
            VoiceMessageDraftComposerView(
                attachment: stagedVoiceMessage,
                isSending: workspace.isSending,
                canSend: workspace.canSend,
                sendHelp: L10n.string("Send"),
                onDiscard: workspace.discardStagedVoiceMessage,
                onSend: {
                    Task { await model.attempt { await workspace.sendDraft() } }
                }
            )
        }
    }

    /// Compare the outgoing edit with the exact text the composer loaded at edit start, even if
    /// that message has left the window or the user has visited a different chat.
    private func editHasChanges() -> Bool {
        guard let edit = workspace.editingMessageContext else { return true }
        let originalText = edit.originalWireBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = workspace.draftText
        let selections = workspace.composerMentionSelections
        if selections.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines) == originalText { return false }
        return workspace.canonicalizeMentions(in: text, selections: selections)
            .trimmingCharacters(in: .whitespacesAndNewlines) != originalText
    }

    private var isFinishingDictation: Bool {
        panels.isFinishingDictation(in: model)
    }

    /// The draft as the composer holds it now, which a translation is tied to.
    private var translationDraft: ComposerTranslationDraft? {
        guard let key = workspace.selectedComposerDraftKey, key.chatId == chat.id else { return nil }
        return ComposerTranslationDraft(
            accountId: key.accountId,
            chatId: key.chatId,
            editedMessageID: workspace.editingMessageContext?.targetMessageId,
            text: workspace.draftText,
            mentions: workspace.composerMentionSelections
        )
    }

    /// The `+` menu offers Translate while the field holds words, Apple Translation exists here,
    /// and no dictation is still writing into the draft.
    private var offersTranslation: Bool {
        guard model.composerTranslation.isAvailable, !model.dictation.isActive, !isFinishingDictation else {
            return false
        }
        return !workspace.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Puts the reviewed translation in the field in place of the draft it was made from, as one
    /// edit the field can undo. The field checks the draft is still that one before writing, so a
    /// translation never lands in another chat's draft or over newer words.
    private func useTranslation(_ application: ComposerTranslationApplication, panels: ComposerPanelState) {
        guard !model.dictation.isActive, !isFinishingDictation,
            let draft = translationDraft, draft == application.draft
        else { return }
        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
        var insertion = panels.makeInsertion(
            emoji: application.text,
            range: NSRange(location: 0, length: (workspace.draftText as NSString).length),
            in: workspace
        )
        insertion.restoredMentions = application.mentions
        insertion.requestsFocus = true
        panels.composerEmojiInsertion = insertion
    }

    /// Sends the composer: a draft using custom emoji goes out with their images, anything else
    /// through the ordinary send.
    private func sendComposer() {
        guard !isFinishingDictation, editHasChanges() else { return }
        panels.cancelDictation(in: workspace, model: model, restoringDraft: false)
        // Sending the draft as it is chooses it over any translation still showing.
        model.composerTranslation.dismiss()
        withAnimation(.snappy(duration: 0.22)) { panels.isComposerExpanded = false }
        Task {
            switch await CustomEmojiComposerSend.send(workspace: workspace, conversation: model) {
            case .notCustom: await model.attempt { await workspace.sendDraft() }
            case .sent: await onJumpToNewest()
            case .kept: break
            }
        }
    }

    /// Send on the recording bar (M-185): stops the take and sends exactly that take, once. The
    /// stop stages it the way Stop always has, and only refuses to when something else reached the
    /// composer meanwhile (a recording goes out on its own); then nothing is sent and whatever
    /// arrived stays, as before. Otherwise the staged take is the whole draft, and it is sent only
    /// while it is still the one this stop staged, in the same chat.
    private func sendVoiceRecording() {
        guard !model.isSendingRecordedTake, let draftKey = workspace.selectedComposerDraftKey,
            let recordingURL = workspace.voiceRecordingURL
        else { return }
        let replyID = workspace.replyDraftContext?.targetMessageId
        model.isSendingRecordedTake = true
        Task {
            defer { model.isSendingRecordedTake = false }
            guard workspace.selectedComposerDraftKey == draftKey, workspace.voiceRecordingURL == recordingURL else {
                return
            }
            await model.attempt { await workspace.finishVoiceRecording() }
            guard let liveChat = workspace.selectedChat,
                ConversationFooterLayout.showsComposer(
                    for: liveChat,
                    isBlockedDirectPeer: liveChat.directPeerAccountIdHex.map {
                        blockedUsersModel?.isBlocked(accountID: $0) ?? false
                    } ?? false),
                workspace.selectedComposerDraftKey == draftKey,
                workspace.stagedVoiceMessage?.fileName == recordingURL.lastPathComponent,
                workspace.replyDraftContext?.targetMessageId == replyID,
                workspace.pendingMediaAttachments.count == 1,
                workspace.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                workspace.editingMessageContext == nil
            else { return }
            await workspace.sendDraft()
        }
    }
}

private struct StartupView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 28) {
            // The window's splash. It showed a spinner over an empty pane before — the app's own
            // mark was on disk as a baked dark tile that could not be drawn on a light surface,
            // so the first thing a launch showed was nothing in particular. `WhiteNoiseMarkView`
            // is ink rather than a tile, so it can stand here.
            WhiteNoiseMarkView(width: OnboardingLayout.markWidth)

            VStack(spacing: 12) {
                ProgressView()
                Text(L10n.string("Starting Marmot", locale: locale))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

private struct GroupDetailsPane: View {
    let chat: ChatItem
    let conversationModel: ConversationViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    let blockedUsersModel: BlockedUsersViewModel
    /// Shared Media is pushed over Chat Info inside the inspector; the toolbar's back chevron and
    /// the page's Escape return here.
    @Binding var isSharedMediaLibraryPresented: Bool
    let libraryEscapeAction: (() -> Void)?
    let viewerOrigin: SharedMediaViewerPresentation.Origin?
    let allowsEntryFocus: Bool
    @Binding var sharedMediaCategory: SharedMediaLibraryCategory
    let onOpenSharedMediaViewer: (SharedMediaViewerPresentation) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isPushed = isSharedMediaLibraryPresented
        ZStack {
            // Kept mounted under the page so its scroll position survives the round trip; out of
            // sight, hit testing and the key loop meanwhile.
            GroupDetailsSheet(
                chat: chat,
                conversationModel: conversationModel,
                attachmentModel: attachmentModel,
                safetyModel: safetyModel,
                disbandModel: disbandModel,
                accountDevicesModel: accountDevicesModel,
                blockedUsersModel: blockedUsersModel,
                onOpenSharedMediaLibrary: { isSharedMediaLibraryPresented = true },
                onOpenSharedMediaViewer: onOpenSharedMediaViewer
            )
            .opacity(isPushed ? 0 : 1)
            .allowsHitTesting(!isPushed)
            .accessibilityHidden(isPushed)
            .disabled(isPushed)

            if isPushed {
                SharedMediaLibraryView(
                    model: attachmentModel,
                    category: $sharedMediaCategory,
                    onEscape: libraryEscapeAction,
                    viewerOrigin: viewerOrigin,
                    allowsEntryFocus: allowsEntryFocus,
                    onOpenMedia: onOpenSharedMediaViewer
                )
                .disabled(viewerOrigin != nil)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clips the sliding page to the column's sides, not the band under the toolbar.
        .mask { Rectangle().ignoresSafeArea() }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: isPushed)
        .accessibilityIdentifier("group.details.pane")
    }
}

private struct ContactDetailsPane: View {
    let contact: NewChatRecipient
    let blockedUsersModel: BlockedUsersViewModel
    let returnsToGroupInfo: Bool

    var body: some View {
        ContactDetailsView(
            contact: contact,
            blockedUsersModel: blockedUsersModel,
            returnsToGroupInfo: returnsToGroupInfo
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("contact.details.pane")
    }
}

private struct FailureView: View {
    @Environment(\.locale) private var locale
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(L10n.string("Startup failed", locale: locale), systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
                .foregroundStyle(WNColor.intentionErrorContent)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("startup.failure")
    }
}

struct EmptyDrawerState: View {
    @Environment(\.locale) private var locale

    let allChatsAreInArchive: Bool

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No Chats", locale: locale),
            description: L10n.string(
                allChatsAreInArchive ? "Your chats are in the Archived filter." : "Start a new chat to send a message.",
                locale: locale
            ),
            systemImage: "bubble.left.and.bubble.right"
        )
        .padding()
    }
}

/// Whether the conversation uses the system's bottom scroll edge (macOS 26 and later). Then the
/// footer is hosted in the transcript's bottom split-item accessory, so AppKit draws its scroll
/// edge behind it (M-3, M-17). Before 26 the footer floats over the transcript as it always has.
private enum ConversationScrollEdges {
    static var areNative: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }
}

/// The conversation footer: the "receiving earlier messages" notice, then the composer or the
/// notice that replaces it. Reports its height, which the transcript's foot row reserves so the
/// newest message rests above it on every system.
private struct ConversationFooter<Composer: View>: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let chat: ChatItem
    let model: ConversationViewModel
    let deviceLinking: DeviceLinkingViewModel
    let blockedUsersModel: BlockedUsersViewModel
    let moderationReporter: ModerationReporter?
    let isSelectionMode: Bool
    let isBlockedDirectPeer: Bool
    /// Declines this chat's invitation where the footer offers it without the invite prompt (a
    /// direct chat whose inviter was blocked).
    let declineInvite: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
    /// That decline is waiting on the core.
    let isDecliningInvite: Bool
    /// An invitation is being accepted, which holds every decline until it finishes.
    let isAcceptingInvite: Bool
    @Binding var measuredHeight: CGFloat
    /// Message selection's bar, which takes the composer's place and margins while selecting (M-20).
    let selectionBar: ConversationSelectionBar?
    let composer: Composer

    init(
        chat: ChatItem,
        model: ConversationViewModel,
        deviceLinking: DeviceLinkingViewModel,
        blockedUsersModel: BlockedUsersViewModel,
        moderationReporter: ModerationReporter?,
        isSelectionMode: Bool,
        isBlockedDirectPeer: Bool,
        declineInvite: @escaping (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void,
        isDecliningInvite: Bool,
        isAcceptingInvite: Bool,
        measuredHeight: Binding<CGFloat>,
        selectionBar: ConversationSelectionBar? = nil,
        @ViewBuilder composer: () -> Composer
    ) {
        self.chat = chat
        self.model = model
        self.deviceLinking = deviceLinking
        self.blockedUsersModel = blockedUsersModel
        self.moderationReporter = moderationReporter
        self.isSelectionMode = isSelectionMode
        self.isBlockedDirectPeer = isBlockedDirectPeer
        self.declineInvite = declineInvite
        self.isDecliningInvite = isDecliningInvite
        self.isAcceptingInvite = isAcceptingInvite
        self._measuredHeight = measuredHeight
        self.selectionBar = selectionBar
        // Built by the caller's body, so the state the composer reads is that view's dependency
        // wherever the footer is hosted.
        self.composer = composer()
    }

    var body: some View {
        VStack(spacing: 6) {
            if let alertsModel = session.accountScope?.peerPqKeyAlerts {
                let memberIds = Set(
                    (workspace.groupMemberDetailsCache[chat.id]?.map(\.memberIdHex) ?? [])
                        + (chat.directPeerAccountIdHex.map { [$0] } ?? [])
                )
                let chatAlerts = alertsModel.alerts(forGroupIdHex: chat.id, memberAccountIds: memberIds)
                    .filter { !(chat.pendingConfirmation && $0.source == .welcome) }
                if !chatAlerts.isEmpty {
                    PeerPqKeyAlertsBanner(
                        alerts: chatAlerts,
                        model: alertsModel,
                        displayName: { accountIdHex in
                            alertsModel.displayName(forAccountIdHex: accountIdHex)
                        }
                    )
                    .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                }
            }

            ChatHistoryReceivingNotice(model: deviceLinking, groupIdHex: chat.id)
                .padding(.horizontal, ConversationFooterLayout.horizontalInset)

            if isSelectionMode, let selectionBar {
                // Selecting hides the composer, not the voice: the passage stays reachable to
                // pause or stop it.
                ReadAloudFooterItems(model: model.readAloud)
                    .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                selectionBar
                    .padding(.horizontal, 16)
                    // Align the bar with the composer's bottom inset.
                    .padding(.bottom, 16)
            } else if !isSelectionMode {
                VStack(spacing: 8) {
                    // Above the composer and above whatever notice replaces it: a message in a
                    // chat that can no longer be written to can still be read aloud, and the
                    // passage has to stay reachable to pause or stop it.
                    ReadAloudFooterItems(model: model.readAloud)
                    if let failure = model.actionFailure {
                        ComposerNotice(message: failure, onDismiss: { model.actionFailure = nil })
                    }
                    // The core rejects sends to a group the local account left or was
                    // removed from (`invalid_transition`), so the whole composer —
                    // reply/media drafts included — gives way to an explanatory notice.
                    if !chat.lifecycle.allowsMessaging {
                        // A disband or ReInit ends messaging on this group id for everyone,
                        // members included, so it outranks where this account stood in it.
                        GroupLifecycleComposerNotice(
                            lifecycle: chat.lifecycle,
                            reinitSuccessorStatus: model.reinitSuccessorStatus,
                            isDismissingReinitNotice: model.isDismissingReinitNotice,
                            dismissReinitNoticeFailure: model.dismissReinitNoticeFailure,
                            onDismissReinitNotice: { Task { await model.dismissReinitSuccessorNotice() } }
                        )
                    } else if chat.isNoLongerMember {
                        MembershipEndedComposerNotice(membership: chat.selfMembership)
                    } else if isBlockedDirectPeer {
                        BlockedConversationComposerNotice()
                        // The invitation is answered here (M-6); blocking its sender must not
                        // leave it without a way to decline.
                        if chat.pendingConfirmation {
                            BlockedPendingInviteDecline(
                                decline: declineInvite, isDeclining: isDecliningInvite, isAccepting: isAcceptingInvite)
                        }
                    } else if chat.pendingConfirmation {
                        PendingGroupInviteComposerNotice(chat: chat, conversation: model)
                    } else if BlockedLeavePresentation.isBlocked(
                        leaveRequestPending: chat.leaveRequestPending, leaveBlocked: chat.leaveBlocked)
                    {
                        BlockedLeaveNotice(
                            canCancel: model.canCancelBlockedLeave,
                            isCancelling: model.isCancellingLeave,
                            failure: model.cancelLeaveFailure,
                            onCancel: { Task { await model.cancelBlockedLeave() } }
                        )
                    } else {
                        composer
                    }
                }
                .padding(.horizontal, ConversationFooterLayout.horizontalInset)
                .padding(.bottom, ConversationFooterLayout.bottomInset)
                // M-17: the centered invite prompt (and the ended-membership, ended-group and
                // blocked footers beside it) has no field or card of its own, so the footer's
                // standard surface runs to the conversation's sides and bottom and keeps scrolled
                // messages out from under its text. Inside the measured footer, so the reserved
                // height still covers it.
                .background {
                    if PendingGroupInviteComposerNotice.isShown(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
                        || !chat.lifecycle.allowsMessaging || chat.isNoLongerMember || isBlockedDirectPeer
                    {
                        MessagesComposerBarBackground()
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
            }
        }
        .coordinateSpace(.named(ConversationFooterLayout.coordinateSpace))
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { newHeight in
            guard abs(newHeight - measuredHeight) > 1 else { return }
            measuredHeight = newHeight
        }
    }
}

/// What an open chat shows before it has messages: why it could not be opened, its first page
/// loading, or nothing yet.
private struct ConversationPlaceholder: View {
    @Environment(\.locale) private var locale
    /// There is no button to try again: the chat is opened again and again until it does.
    var failure: String? = nil
    let isLoading: Bool
    /// An invitation not yet answered has no history to show, and the footer already says what it
    /// is and how to answer it, so the pane stays empty rather than saying "No Messages" above it.
    var isAwaitingInvitation = false

    var body: some View {
        VStack {
            if let failure {
                ContentUnavailableView {
                    Label(
                        L10n.string("Couldn't load conversation", locale: locale),
                        systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                }
            } else if isLoading {
                TimelineInitialLoadingView()
            } else if !isAwaitingInvitation {
                EmptyConversationView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EmptyConversationView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        ContentUnavailableView {
            Text(L10n.string("No Messages", locale: locale))
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

/// The detail pane with no conversation in it.
///
/// Which of the three things it has to say is decided here rather than in the rail,
/// because the rail cannot say the useful one: an account with no chats at all has
/// nothing to select, so "No Chat Selected" would be pointing at an empty list. In that
/// case the invitation to start one takes this pane — the widest, most legible space
/// in the window — and `ChatListDrawerView` leaves its own copy of the notice off so
/// the window carries the message once instead of twice. While the list has not been read, the rail
/// says so and this pane claims nothing about it.
private struct EmptyDetailView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    let chatListModel: ChatListViewModel?
    var deviceLinking: DeviceLinkingViewModel? = nil
    var onOpenDevicesSettings: () -> Void = {}

    var body: some View {
        Group {
            // "No Chat Selected" stays text only, as Mail's "No Message Selected" (M-25). Only an
            // account with nothing to select gets the full empty state and its one action.
            if workspace.accounts.isEmpty {
                ContentUnavailableView {
                    Text(L10n.string("No Profiles", locale: locale))
                }
            } else if chatListModel?.hasNoChats == true, let linkedEmptyState = deviceLinking?.linkedEmptyState {
                let progress =
                    linkedEmptyState == .syncingOrWaiting ? deviceLinking?.newDeviceChatProgress : nil
                ContentUnavailableView {
                    Label(
                        linkedEmptyState == .addToAllChatsDisabled
                            ? L10n.string("No chats on this Mac yet", locale: locale)
                            : progress.map {
                                $0.remaining > 0
                                    ? L10n.string("Syncing chats…", locale: locale)
                                    : ($0.closed > 0
                                        ? DeviceLinkPresentation.newDeviceProgressSummary(for: $0, locale: locale)
                                        : L10n.string("No synced chats yet", locale: locale))
                            } ?? L10n.string("No synced chats yet", locale: locale),
                        systemImage: "laptopcomputer.and.iphone"
                    )
                } description: {
                    Text(
                        linkedEmptyState == .addToAllChatsDisabled
                            ? L10n.string(
                                "“Add to all my chats” is turned off for this Mac. Turn it on in Devices settings to bring over eligible chats, or start a new chat here.",
                                locale: locale
                            )
                            : progress.map {
                                DeviceLinkPresentation.postLinkNoticeMessage(for: $0, locale: locale)
                            }
                                ?? L10n.string(
                                    "Chats that support linked devices arrive here from your other devices while automatic syncing is on. Older chats turn on automatically once everyone in them updates White Noise.",
                                    locale: locale
                                )
                    )
                } actions: {
                    HStack(spacing: 8) {
                        Button(L10n.string("Open Devices Settings", locale: locale), action: onOpenDevicesSettings)
                            .wnSecondaryButtonStyle()
                        Button {
                            workspace.showNewChat()
                        } label: {
                            Label(L10n.string("New chat", locale: locale), systemImage: "square.and.pencil")
                        }
                        .wnPrimaryButtonStyle()
                        .disabled(workspace.isNewChatComposerVisible)
                    }
                }
            } else if chatListModel?.hasNoChats == true {
                NoChatsDetailState(offersNewChat: !workspace.isNewChatComposerVisible) {
                    workspace.showNewChat()
                }
            } else {
                ContentUnavailableView {
                    Text(L10n.string("No Chat Selected", locale: locale))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

}

/// The detail pane for an account with no chats at all: the full Apple empty state, with a
/// large prominent New Chat pill when the pane is allowed to offer it.
private struct NoChatsDetailState: View {
    @Environment(\.locale) private var locale
    let offersNewChat: Bool
    let onNewChat: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(L10n.string("No Chats", locale: locale), systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text(L10n.string("Start a new chat to send a message.", locale: locale))
        } actions: {
            if offersNewChat {
                NewChatPillButton(action: onNewChat)
            }
        }
    }
}

/// The empty state's one action: the largest prominent capsule the platform draws, in the app's
/// monochrome ink. Liquid Glass on macOS 26; the existing prominent capsule on macOS 15.6.
///
/// In a window that is not key it draws as neutral glass with the primary label, the way Apple's
/// default button stops being filled in an inactive window; tinted ink glass would otherwise fade
/// to a light grey capsule under the forced light label.
private struct NewChatPillButton: View {
    @Environment(\.locale) private var locale
    @Environment(\.appearsActive) private var appearsActive
    let action: () -> Void

    var body: some View {
        let title = L10n.string("New Chat", locale: locale)

        // `.extraLarge` resolves to `.large` on the Mac, so `.large` is the largest pill. The
        // size and shape wrap the style so the tier's own environment reads see them.
        Group {
            if #available(macOS 26, *) {
                if appearsActive {
                    Button(action: action) {
                        // Named, as the sent bubble's text is: the ink glass is `fillPrimary`, so
                        // its content is the `fill` family's pairing token in both appearances.
                        Label(title, systemImage: "plus.bubble")
                            .foregroundStyle(WNColor.fillContentPrimary)
                    }
                    .buttonBorderShape(.capsule)
                    .tint(WNColor.fillPrimary)
                    .buttonStyle(.glassProminent)
                } else {
                    Button(action: action) {
                        // M-103: an inactive window's default button is neutral with dark text,
                        // as Apple's are; the glass style alone dims the label to grey.
                        Label(title, systemImage: "plus.bubble")
                            .foregroundStyle(.primary)
                    }
                    .buttonBorderShape(.capsule)
                    .buttonStyle(.glass)
                }
            } else {
                Button(action: action) {
                    Label(title, systemImage: "plus.bubble")
                }
                .wnPrimaryButtonStyle()
            }
        }
        .controlSize(.large)
        .wnButtonShape(.capsule)
    }
}

#Preview("Conversation placeholder — loading") {
    ConversationPlaceholder(isLoading: true)
        .frame(width: 480, height: 360)
}

#Preview("Conversation placeholder — failed") {
    ConversationPlaceholder(failure: "This chat took too long to load. Please try again.", isLoading: true)
        .frame(width: 480, height: 360)
}

#Preview("Conversation placeholder — empty") {
    ConversationPlaceholder(isLoading: false)
        .frame(width: 480, height: 360)
}

#if DEBUG
    #Preview("Conversation footer") {
        @Previewable @State var height: CGFloat = 0
        let runtime = FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
        let chat = ChatItem.samples[0]
        ConversationFooter(
            chat: chat,
            model: ConversationViewModel(account: AccountItem.samples[0], groupIdHex: chat.id, runtime: runtime),
            deviceLinking: .preview(),
            blockedUsersModel: BlockedUsersViewModel(accountRef: "preview", runtime: runtime),
            moderationReporter: nil,
            isSelectionMode: false,
            isBlockedDirectPeer: false,
            declineInvite: { _ in },
            isDecliningInvite: false,
            isAcceptingInvite: false,
            measuredHeight: $height
        ) {
            Text(verbatim: "Composer")
                .frame(maxWidth: .infinity, minHeight: 36)
                .background { MessagesComposerFieldBackground() }
        }
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .frame(width: 480)
    }
#endif

#Preview("Startup") {
    StartupView()
        .frame(width: 480, height: 360)
}

#Preview("Startup failure") {
    FailureView(message: "Couldn’t open local storage on this Mac.")
        .frame(width: 480, height: 360)
}

#Preview("Empty detail") {
    EmptyDetailView(chatListModel: nil)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .frame(width: 480, height: 360)
}

#Preview("No chats, New Chat offered") {
    NoChatsDetailState(offersNewChat: true) {}
        .frame(width: 480, height: 360)
}

#Preview("No chats, sidebar busy") {
    NoChatsDetailState(offersNewChat: false) {}
        .frame(width: 480, height: 360)
}

#Preview("New Chat pill") {
    NewChatPillButton {}
        .padding()
}

extension ConversationView {
    /// Where the emoji panel's Quick Reactions **Edit…** goes: Settings → Preferences.
    func onOpenPreferences(_ action: @escaping () -> Void) -> ConversationView {
        var view = self
        view.openPreferences = action
        return view
    }
}

/// The words dictation has written into one draft (M-194): where they go, how much of the field
/// they cover now, and the draft as it stood after the last write, so a change made by anyone else
/// is noticed.
struct ComposerDictationInsertion {
    let draftKey: WorkspaceState.ComposerDraftKey
    /// The draft when dictation started.
    let base: String
    /// The caret or selection the words replace, in `base`.
    let range: NSRange
    /// How much of the field, from `range.location`, holds dictation's words (the selection, until
    /// the first write).
    var writtenLength: Int
    var expectedDraft: ComposerEditorText
    var pendingID: UUID?
    var pendingLength = 0
    var waitingText: String?
    /// The final words are on their way; the write that lands them ends the insertion.
    var isFinishing = false

    let originalMentions: [ComposerMentionSelection]
    /// The message being edited when dictation started, or nil for a new message.
    let editedMessageID: String?
    /// The run these words belong to. Weak: the run's target keeps this insertion as its last
    /// state, so a strong reference back would keep every run's target, text and mentions alive.
    /// The panel and the run's result callbacks hold the target until delivery ends.
    weak var attempt: ComposerDictationSettleTarget?

    init(
        draftKey: WorkspaceState.ComposerDraftKey, base: String, range: NSRange,
        originalMentions: [ComposerMentionSelection], editedMessageID: String? = nil,
        attempt: ComposerDictationSettleTarget? = nil
    ) {
        self.originalMentions = originalMentions
        self.editedMessageID = editedMessageID
        self.attempt = attempt
        self.draftKey = draftKey
        self.base = base
        self.range = range
        writtenLength = range.length
        expectedDraft = ComposerEditorText(base)
    }
}

/// One dictation run's last insertion, kept apart from the field: when the person stops in one
/// chat and moves to another before recognition finishes, the final words still land in the draft
/// they were spoken into, with its reply or edit, never in the editor on screen.
@MainActor
final class ComposerDictationSettleTarget {
    var insertion: ComposerDictationInsertion?

    /// Puts `transcript` in place of what the run last wrote into its draft. A draft that changed
    /// since, an edit that ended or moved to another message, or an account that is no longer
    /// active leaves the draft as it is, for the person to review; nothing is ever sent.
    static func settle(_ transcript: String, insertion: ComposerDictationInsertion, in workspace: WorkspaceState) {
        let key = insertion.draftKey
        guard workspace.activeAccountId == key.accountId,
            workspace.editingMessageContextByConversation[key]?.targetMessageId == insertion.editedMessageID,
            let outcome = DictationDraftSettlement.settle(
                transcript,
                base: insertion.base,
                range: insertion.range,
                writtenLength: insertion.writtenLength,
                expectedDraft: insertion.expectedDraft.string,
                storedDraft: workspace.draftTextByConversation[key] ?? "",
                mentions: workspace.composerMentionSelectionsByConversation[key] ?? [],
                originalMentions: insertion.originalMentions
            )
        else { return }
        workspace.draftTextByConversation[key] = outcome.text.isEmpty ? nil : outcome.text
        workspace.composerMentionSelectionsByConversation[key] =
            outcome.text.isEmpty || outcome.mentions.isEmpty ? nil : outcome.mentions
        workspace.composerDraftDidChange(for: key)
    }
}

private struct ConversationVoicePlaybackLifecycleModifier<MediaViewerID: Equatable>: ViewModifier {
    let modelIdentifier: ObjectIdentifier
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy
    let isRecordingVoiceMessage: Bool
    let isDictating: Bool
    let agentThreadPath: [String]
    let messageIDs: [String]
    let isImageGalleryPresented: Bool
    let mediaViewerID: MediaViewerID?
    let configureVoicePlayback: () -> Void
    let stopVoicePlayback: () -> Void
    let reconcileVoicePlayback: (Set<String>) -> Void
    let markVisibleMessagesRead: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: modelIdentifier, initial: true) { _, _ in
                configureVoicePlayback()
            }
            .onChange(of: mediaAutoDownloadPolicy) { _, _ in
                configureVoicePlayback()
            }
            .onChange(of: isRecordingVoiceMessage) { _, isRecording in
                if isRecording { stopVoicePlayback() }
            }
            .onChange(of: isDictating) { _, isDictating in
                if isDictating { stopVoicePlayback() }
            }
            .onChange(of: agentThreadPath) { _, _ in
                stopVoicePlayback()
            }
            .onChange(of: messageIDs) { _, ids in
                reconcileVoicePlayback(Set(ids))
            }
            .onChange(of: isImageGalleryPresented) { _, isPresented in
                if isPresented { stopVoicePlayback() }
            }
            .onChange(of: mediaViewerID) { _, viewerID in
                if viewerID != nil {
                    stopVoicePlayback()
                } else {
                    markVisibleMessagesRead()
                }
            }
    }
}

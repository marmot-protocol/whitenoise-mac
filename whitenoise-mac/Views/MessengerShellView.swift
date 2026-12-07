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

    let settings: SettingsWindowCoordinator
    /// True while a confirmed bulk message delete runs. Owned here, above the Settings/chat branch,
    /// because opening Settings replaces the conversation and its toolbar, and the flag must outlive
    /// them so Delete stays disabled until the batch finishes.
    @State private var isDeletingMessageSelection = false

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { workspace.isChatListVisible ? .all : .detailOnly },
            set: { workspace.isChatListVisible = $0 != .detailOnly }
        )
    }

    private var isShowingSettings: Bool {
        settings.isPresented(in: session.accountScope)
    }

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
        Group {
            if workspace.showsMessengerChrome {
                NavigationSplitView(columnVisibility: sidebarVisibility) {
                    Group {
                        if isShowingSettings,
                            let scope = session.accountScope,
                            let activeAccount = workspace.activeAccount
                        {
                            SettingsSidebarView(
                                coordinator: settings,
                                account: activeAccount,
                                devicesAvailable: scope.deviceLinking.isAvailable,
                                isAccountMutationInProgress: workspace.isAccountMutationInProgress,
                                preferredLocale: workspace.preferredLocale,
                                onBackToChats: { settings.close() }
                            )
                        } else {
                            ChatListDrawerView(
                                model: session.accountScope?.chatListModel,
                                historyNotices: session.accountScope?.historyNotices,
                                recoveryStatus: session.accountScope?.recoveryStatus,
                                selection: session.accountScope?.chatListSelection,
                                search: session.accountScope?.chatListSearch,
                                globalSearch: session.accountScope?.globalMessageSearch,
                                attentionModel: session.accountScope?.attentionModel,
                                deviceLinking: session.accountScope?.deviceLinking,
                                onOpenSettings: { settings.open() },
                                onOpenDevicesSettings: { settings.open(at: .devices) },
                                onOpenGlobalSearchResult: { result, query in
                                    session.accountScope?.globalMessageSearch.openResult(result, query: query) {
                                        result, searchQuery in
                                        await workspace.openGlobalMessageSearchResult(
                                            result, searchQuery: searchQuery)
                                    }
                                }
                            )
                        }
                    }
                    .navigationSplitViewColumnWidth(
                        min: ChatListWidthPolicy.minimumExpandedWidth,
                        ideal: max(workspace.chatListWidth, ChatListWidthPolicy.minimumExpandedWidth),
                        max: ChatListWidthPolicy.maximumWidth
                    )
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width.rounded()
                    } action: { newWidth in
                        guard workspace.isChatListVisible,
                            let resolved = ChatListWidthPolicy.adoptedNativeSidebarWidth(
                                proposedWidth: newWidth,
                                storedWidth: workspace.chatListWidth
                            )
                        else { return }
                        workspace.resizeChatListDrawer(toProposedWidth: resolved)
                    }
                } detail: {
                    Group {
                        if isShowingSettings, let scope = session.accountScope {
                            SettingsDetailRouter(
                                settings: settings,
                                model: scope.settingsModel,
                                deviceLinking: scope.deviceLinking
                            )
                            .id(scope.account.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            DetailPaneView(settings: settings, isDeletingMessageSelection: $isDeletingMessageSelection)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if workspace.isOffline {
                            OfflineNoticeBand()
                                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        }
                    }
                }
            } else {
                DetailPaneView(settings: settings, isDeletingMessageSelection: $isDeletingMessageSelection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if workspace.isOffline {
                            OfflineNoticeBand()
                                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .background {
                        MessagesWindowBackground()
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
        // A dismissible, transient failure keeps floating over the content instead of
        // shifting the transcript down and back up for a few seconds.
        .overlay(alignment: .top) {
            BackgroundStatusBanner()
        }
        .environment(\.hasWindowTopNoticeBand, true)
        .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: workspace.isOffline)
        // Above the conversation pane rather than inside it: the image gallery is an overlay on
        // the transcript, and a download started from the gallery has to confirm itself over the
        // gallery, not underneath it.
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
                ModerationReportToast(reporter: session.accountScope?.moderationReporter)
                RefusedIntentToast(model: session.accountScope?.refusedIntents)
                MediaDownloadFeedbackToast()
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
                    isMessengerWindowTarget: {
                        mediaViewer.content == nil && !settings.isPresented
                            && MessengerCommandContext.acceptsCommandsInKeyWindow()
                    }
                )
            }
        )
        .onChange(of: settings.isPresented) { _, presented in
            if presented {
                workspace.isChatListVisible = true
            }
        }
        .onChange(of: workspace.showsMessengerChrome) { _, shows in
            if !shows { session.accountScope?.globalMessageSearch.dismiss() }
        }
        .onChange(of: Set(workspace.activeChats.map(\.id))) { oldIds, newIds in
            guard oldIds != newIds else { return }
            session.accountScope?.globalMessageSearch.handleVisibleChatsChanged(visibleGroupIds: newIds)
        }
        .task(id: productScreen) {
            guard let productScreen else { return }
            session.accountScope?.productAnalytics.record(.screen(productScreen))
        }
    }

    private func openSidebarGlobalSearch() {
        SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: session.accountScope?.globalMessageSearch)
    }
}

/// Observes `settings.page` inside a leaf detail view so switching Settings categories never
/// invalidates `MessengerShellView` or rebuilds the enclosing `NavigationSplitView`.
private struct SettingsDetailRouter: View {
    let settings: SettingsWindowCoordinator
    let model: SettingsViewModel
    let deviceLinking: DeviceLinkingViewModel

    var body: some View {
        SettingsPanelView(
            model: model,
            deviceLinking: deviceLinking,
            page: settings.page
        )
    }
}

private struct DetailPaneView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let settings: SettingsWindowCoordinator
    @Binding var isDeletingMessageSelection: Bool

    var body: some View {
        Group {
            switch workspace.phase {
            case .bootstrapping:
                StartupView()
            case .onboarding:
                OnboardingView(model: session.accountScope?.onboarding)
            case .failed(let message):
                FailureView(message: message)
            case .ready:
                if !workspace.showsMessengerChrome, !workspace.signedInAccounts.isEmpty {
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
                        onAddProfile: { workspace.showAccountOnboarding() }
                    )
                } else if !workspace.showsMessengerChrome {
                    // Nothing is signed in, so there is nothing to show but the way in. This used
                    // to be a `SignedOutAccountsView` listing the deactivated identities on this
                    // Mac, each one a single click from being reactivated — a sign-in that asked
                    // for no key. Getting into an identity is Sign In or Sign Up now, both of
                    // which `OnboardingView` already owns, and the core reactivates a matching
                    // signed-out account on login rather than creating a second one, so the
                    // stored chats come back with it.
                    //
                    // Defensive: the state paths that empty the signed-in list — `bootstrap()`,
                    // `signOutAccount`, `removeAccount` — all move to `.onboarding` themselves,
                    // so with no signed-in identity left this branch should be unreachable. It renders the same surface as that
                    // phase rather than a blank pane if one is ever missed.
                    OnboardingView(model: session.accountScope?.onboarding)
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
                            } else {
                                ConversationSwitchingPlaceholderView(
                                    chat: chat,
                                    metadata: workspace.conversationMetadataByChat[chat.id]
                                )
                            }
                        } else {
                            EmptyDetailView(
                                deviceLinking: session.accountScope?.deviceLinking,
                                onOpenDevicesSettings: { settings.open(at: .devices) }
                            )
                        }
                    case .settings, nil:
                        EmptyDetailView(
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
        let positions = MessageClusterProjection.positions(for: rows.map(\.clusterEntry))
        return zip(rows, positions).map { $0.placed(in: $1) }
    }

    /// What this row groups as, or nil when it breaks a run of messages.
    private var clusterEntry: MessageClusterProjection.Entry? {
        switch self {
        case .message(let item, let showsUnreadDivider, _, _, let importedAbove, _, _):
            MessageClusterProjection.Entry(
                message: item.message,
                followsBoundary: showsUnreadDivider || importedAbove != nil
            )
        case .pending(let row, _):
            MessageClusterProjection.Entry(author: .me, sentAt: row.createdAt)
        case .loadingOlder, .loadingNewer, .footer:
            nil
        }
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

    /// Room above and below the row's content. Rows in one run sit close together and a run keeps
    /// a wider gap from whatever comes next, as on iOS; every other row keeps the standard gap.
    var verticalInsets: (top: CGFloat, bottom: CGFloat) {
        let cluster: MessageClusterPosition
        switch self {
        case .message(_, _, _, _, _, let position, _), .pending(_, let position):
            cluster = position
        case .loadingOlder, .loadingNewer, .footer:
            return (Self.standardInset, Self.standardInset)
        }
        return (
            cluster.startsCluster ? Self.clusterEdgeInset : Self.withinClusterInset,
            cluster.endsCluster ? Self.clusterEdgeInset : Self.withinClusterInset
        )
    }

    /// Half the gap between two rows of one run (3pt in all) and between two runs (16pt in all),
    /// iOS's standard-density spacing.
    static let withinClusterInset: CGFloat = 1.5
    static let clusterEdgeInset: CGFloat = 8
    static let standardInset: CGFloat = 6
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
    let locale: Locale
    let timestampReferenceDate: Date
    let openURL: OpenURLAction
    let hoverSelectionCoordinator: ConversationHoverSelectionCoordinator
    let composerFocusRequester: ComposerFocusRequester
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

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
                        canVoteInPolls: context.canVoteInPolls,
                        showsDebugMetadata: context.showsDebugMetadata,
                        timestampReferenceDate: timestampReferenceDate,
                        timestampLocale: locale,
                        cluster: cluster,
                        isBodyExpanded: isBodyExpanded,
                        onOpenImageGallery: onOpenImageGallery,
                        onNavigateToMessage: onNavigateToMessage
                    )
                    .environment(\.messageSearchHighlight, searchHighlight)
                }
            case .pending(.text(let message), _):
                PendingOutgoingTextBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale
                )
            case .pending(.media(let message), _):
                PendingOutgoingMessageBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale
                )
            case .footer(let height):
                Color.clear.frame(height: height)
            }
        }
        .padding(.horizontal, 28)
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
    /// The open's starting scroll (the unread divider, the newest message, or a search target).
    /// The open has landed once the table confirms it applied this request; until then neither
    /// paging nor read marking acts on what is on screen.
    @State private var openingRequestId: UUID?
    @State private var hasLanded = false
    /// The model whose opening position has been applied; a new open gets its own.
    @State private var openedModel: ObjectIdentifier?
    @State private var isFileImporterPresented = false
    @State private var isPollComposerPresented = false
    /// The open "Forward To" sheet's model, built when the workspace opens a forward and dropped
    /// when it closes one.
    @State private var forwardModel: MessageForwardViewModel?
    @State private var isFileDropTargeted = false
    /// The files the last staging batch could not attach, shown as failed tiles in the staging
    /// strip. Replaced by the next batch, so a selection that fully succeeds clears the tiles
    /// for the files the user just fixed.
    @State private var attachmentRejections: ComposerAttachmentRejections?
    /// The staging batch allowed to set or clear `attachmentRejections`: the most recent one.
    /// Batches overlap (a second drop while the first is still preparing) and finish in any
    /// order. Cancelling the earlier batch instead would throw away files the user picked, so
    /// it runs to completion and only loses the right to touch the notice.
    @State private var latestAttachmentStagingBatch: UUID?
    @State private var isComposerEmojiPickerPresented = false
    @State private var composerEmojiInsertion: ComposerEmojiInsertion?
    @State private var composerMentionContext: ComposerMentionContext?
    /// The picker row Tab or Return would take. Back to the top whenever the "@query" changes.
    @State private var mentionHighlightIndex = 0
    @State private var composerMentionInsertion: ComposerMentionInsertion?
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
    @State private var findSelectionRevision = 0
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
    /// The window's one media viewer, drawn over the whole window (M-155); none outside it.
    @Environment(SharedMediaViewerHost.self) private var mediaViewer: SharedMediaViewerHost?

    /// Chat Info is asked for: the window's minimum makes room for it from this moment.
    private var wantsInspector: Bool {
        !workspace.isTimelineSelectionMode
            && (workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil)
    }

    /// Owned by `MessengerShellView` so it survives Settings replacing this view.
    @Binding var isDeletingMessageSelection: Bool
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

    private var isBlockedDirectPeer: Bool {
        chat.directPeerAccountIdHex.map {
            blockedUsersModel.isBlocked(accountID: $0)
        } ?? false
    }

    private var canUseComposer: Bool {
        chat.canUseComposer && !isBlockedDirectPeer
    }

    private var messengerContext: MessengerCommandContext {
        MessengerCommandContext(
            workspace: workspace,
            accountID: workspace.activeAccountId ?? "",
            selectedConversation: { model },
            isMessengerWindowTarget: { true }
        )
    }

    /// Escape ends message selection unless the sidebar's chat selection is the one Escape ends.
    private var escapeEndsMessageSelection: Bool {
        session.accountScope?.chatListSelection.isActive != true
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
        let agentActions = model.agents.actions(
            memberCount: model.snapshot?.header.memberCount, isDirect: chat.isDirect,
            copyText: { workspace.copyText($0) })
        let messageIDs = workspace.selectedMessageIDs
        let paging = workspace.selectedTimelinePaging
        let isLoadingInitialPage = workspace.selectedTimelineIsLoadingInitialPage
        let pendingOutgoingRows = workspace.selectedPendingOutgoingMessageRows
        let hasTranscriptMessages = !messageIDs.isEmpty || !pendingOutgoingRows.isEmpty
        let canOpenFind = hasTranscriptMessages && !workspace.isTimelineSelectionMode
        let rowContext = TranscriptRowContext(
            canVoteInPolls: canUseComposer,
            showsDebugMetadata: workspace.streamingDebugEnabled,
            isSelectionMode: workspace.isTimelineSelectionMode,
            localeIdentifier: locale.identifier,
            referenceDay: Calendar.current.ordinality(of: .day, in: .era, for: timestampReferenceDate) ?? 0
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
            footerHeight: max(28, floatingComposerHeight + 10)
        )
        let threadRows = openThreadId.map { id in
            TranscriptRow.threadRows(
                agentTranscript.threads[id] ?? [],
                searchMatchMessageId: searchMatchMessageId,
                searchHighlight: searchHighlight,
                context: rowContext,
                expandedBodies: model.expandedBodies,
                footerHeight: max(28, floatingComposerHeight + 10)
            )
        }
        // On macOS 26 the footer renders in its own `NSHostingView`, which sees this view's state
        // only through the new root view each run of this body hands it. The composer is built here
        // so its state is read here; the emoji picker's flag is otherwise read only through its
        // binding inside that host, so it is read here too, or opening the picker would not run
        // this body.
        let _ = isComposerEmojiPickerPresented
        let footer = ConversationFooter(
            chat: chat,
            model: model,
            deviceLinking: deviceLinking,
            blockedUsersModel: blockedUsersModel,
            moderationReporter: session.accountScope?.moderationReporter,
            isSelectionMode: workspace.isTimelineSelectionMode,
            isBlockedDirectPeer: isBlockedDirectPeer,
            declineInvite: { [workspace, chat, advisory = session.accountScope?.groupChangeAdvisory] confirm in
                await workspace.declineGroupInvite(for: chat, confirmAdminStepDown: confirm, advisory: advisory)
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
                if agentTranscript.hasAgentActivity || model.agents.failure != nil {
                    AgentActivityBar(
                        runningTurn: agentTranscript.runningTurn,
                        session: agentTranscript.session,
                        waitingCount: agentTranscript.waiting.count,
                        failure: model.agents.failure,
                        actions: agentActions,
                        onDismissFailure: model.agents.dismissFailure
                    )
                }
                composerControls
            }
        )

        ZStack {
            VStack(spacing: 0) {
                if model.search.isActive {
                    ConversationSearchBar(model: model.search, onClose: closeSearch)
                    Divider()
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

                Group {
                    // From macOS 26 the table also stands behind an empty or loading chat: it
                    // hosts the composer, which has to be there before the first message is.
                    if hasTranscriptMessages || nativeScrollEdges {
                        ZStack {
                            // Behind the (then empty, transparent) table, so the footer and its
                            // pickers draw over it, and centred in the space above the footer.
                            if !hasTranscriptMessages {
                                ConversationPlaceholder(
                                    isLoading: isLoadingInitialPage, isAwaitingInvitation: chat.pendingConfirmation
                                )
                                .padding(.bottom, nativeScrollEdges ? floatingComposerHeight : 0)
                                .allowsHitTesting(false)
                            }

                            // From macOS 26 the table runs under the toolbar, so messages scroll
                            // beneath its glass and scroll edge effect (M-20, M-38). The reader
                            // measures how far the toolbar reaches over it; the table keeps that
                            // band out of what it reports as visible and lands below it. Under the
                            // Find or thread bar the table starts below them and the band is zero.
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
                                        if !isScrolling { markVisibleMessagesRead() }
                                    },
                                    onScrollRequestApplied: scrollRequestApplied,
                                    bottomBar: nativeScrollEdges ? AnyView(footer) : nil,
                                    topObscuredHeight: nativeScrollEdges ? proxy.safeAreaInsets.top : 0,
                                    // Chat Info's slide re-wraps the bubbles once, at the width
                                    // they end at, rather than on every step (M-148).
                                    trailingPaneWidth: inspectorPresented.wrappedValue
                                        ? MessagesLayout.chatInfoColumnWidth : 0,
                                    // The main chat and each thread get a table of their own, so
                                    // going into a thread and back starts each from its own scroll
                                    // request.
                                    contentID: openThreadId.map { "\(chat.id)/\($0)" } ?? chat.id,
                                    anchorsPosition: \.anchorsPosition,
                                    holdsTop: TranscriptRow.holdsTop(from:to:),
                                    cell: { row in
                                        TranscriptRowCell(
                                            row: row,
                                            workspace: workspace,
                                            session: session,
                                            safetyModel: safetyModel,
                                            conversationModel: model,
                                            locale: locale,
                                            timestampReferenceDate: timestampReferenceDate,
                                            openURL: openURL,
                                            hoverSelectionCoordinator: hoverSelectionCoordinator,
                                            composerFocusRequester: composerFocusRequester
                                        ) { gallery in
                                            openBubbleMedia(gallery)
                                        } onNavigateToMessage: { targetMessageId in
                                            Task { await revealMessage(targetMessageId) }
                                        }
                                    }
                                )
                                // Before macOS 26 the same, by identity: a fresh table per thread.
                                .id(nativeScrollEdges ? nil : openThreadId ?? "")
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
                            isLoading: isLoadingInitialPage, isAwaitingInvitation: chat.pendingConfirmation)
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
                    if ChatListRowClickPolicy.shouldFocusComposerOnChatOpen(
                        firstResponder: NSApp.keyWindow?.firstResponder
                    ) {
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
                .focusedSceneValue(
                    \.conversationSearch,
                    searchCommand(hasMessages: canOpenFind)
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
                    model.search.historyDidChange()
                }
                .onChange(of: model.search.isActive ? searchExclusions : nil) { _, exclusions in
                    if let exclusions { model.search.exclusions = exclusions }
                }
                .overlay(alignment: .bottomTrailing) {
                    if hasLanded && !isPinnedToBottom && !isShowingThread {
                        Button {
                            Task { await jumpToNewest() }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 36)
                                .contentShape(Circle())
                                .wnFloatingGlass(in: Circle(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Jump to latest message"))
                        .padding(.trailing, 18)
                        .padding(.bottom, floatingComposerHeight + 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .overlay(alignment: .bottom) {
                    // From macOS 26 the footer is in the transcript's bottom accessory instead.
                    if !nativeScrollEdges {
                        footer
                    }
                }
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
                    workspace.reportUserActionError(UserFacingError.message(for: error))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                // Refuse drops whenever the composer is hidden: accepted files would
                // accumulate invisibly behind the replacement notice and could never be
                // sent. `addMediaAttachments` re-checks via
                // the same composer gate as defense in depth.
                guard canUseComposer else { return false }
                Task { await stageMediaAttachments { await workspace.addMediaAttachments(from: urls) } }
                return !urls.isEmpty
            } isTargeted: { isTargeted in
                isFileDropTargeted = isTargeted && canUseComposer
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
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
            findSelectionRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in
            findSelectionRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in
            findSelectionRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            findSelectionRevision &+= 1
        }
        .task(id: chat.id) {
            await workspace.refreshConversationMetadata(for: chat)
        }
        // Chat Info opens again at its root, and the window's viewer never outlives this chat.
        .onChange(of: workspace.isGroupDetailsPresented) { _, isPresented in
            if !isPresented { isSharedMediaLibraryPresented = false }
        }
        .onDisappear { mediaViewer?.dismiss() }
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
            if isVisible { workspace.cancelMessageSelection() }
        }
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
            gallery.inlineVideoPlayer?.pause()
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
        isPollComposerPresented = false
        imageGallery = nil
        pendingBubbleMedia = nil
        isSharedMediaLibraryPresented = false
        sharedMediaCategory = .media
        mediaViewer?.dismiss()
        findSelectionRevision &+= 1
        composerMentionContext = nil
        composerMentionInsertion = nil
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

    private func mentionCandidates(for context: ComposerMentionContext) -> [ComposerMentionCandidate] {
        workspace.mentionCandidates(
            matching: context.query,
            projectedIdentities: model.snapshot?.identities ?? [],
            avatarBytesByReference: avatarAssets.bytesByReference
        )
    }

    /// The highlight, clamped to `candidates` — a roster that loads under an unchanged query can
    /// shrink the list beneath it.
    private func highlightedMentionIndex(in candidates: [ComposerMentionCandidate]) -> Int {
        min(mentionHighlightIndex, max(candidates.count - 1, 0))
    }

    /// Replaces the open "@query" with `candidate`, whether it was clicked in the picker or taken
    /// with Tab or Return. Returns false when there is no draft to insert into.
    @discardableResult
    private func insertMention(_ candidate: ComposerMentionCandidate, for context: ComposerMentionContext) -> Bool {
        guard let draftKey = workspace.selectedComposerDraftKey else { return false }
        composerMentionInsertion = ComposerMentionInsertion(
            scope: draftKey,
            context: context,
            candidate: candidate
        )
        composerMentionContext = nil
        return true
    }

    /// Runs one staging batch and keeps what it refused next to the composer it was meant for.
    private func stageMediaAttachments(_ stage: () async -> [AttachmentRejection]) async {
        let chatId = chat.id
        let batch = UUID()
        latestAttachmentStagingBatch = batch
        let rejections = await stage()
        // `chat` is this view value's copy; the workspace knows which chat is on screen now. A
        // batch whose chat was switched away returns nothing and must not clear the new chat's
        // failed tiles, and an older batch must not replace a newer one's.
        guard latestAttachmentStagingBatch == batch, workspace.selectedChat?.id == chatId else { return }
        attachmentRejections =
            rejections.isEmpty ? nil : ComposerAttachmentRejections(chatId: chatId, rejections: rejections)
    }

    @ViewBuilder
    private var composerControls: some View {
        @Bindable var workspace = workspace

        if let message = model.customEmojiSender.errorMessage {
            ComposerNotice(message: message, onDismiss: model.customEmojiSender.dismissError)
        }

        if let notice = model.dictation.notice {
            DictationNoticeView(notice: notice, controller: model.dictation)
        }

        if let notice = model.voiceRecordingNotice {
            VoiceRecordingNoticeView(notice: notice, onDismiss: model.dismissVoiceRecordingNotice)
        }

        if let editingMessageContext = workspace.editingMessageContext {
            EditComposerContextView(context: editingMessageContext)
        } else if let replyDraftContext = workspace.replyDraftContext {
            ReplyComposerContextView(context: replyDraftContext) {
                workspace.cancelReply()
            }
        }

        // A staged recording is presented by the voice-draft bar below, not as a thumbnail.
        // Refused files sit in the same strip as failed tiles, so a selection where every file
        // was refused still shows the strip.
        let rejectedItems = attachmentRejections.flatMap { $0.chatId == chat.id ? $0.items : nil } ?? []
        if !workspace.pendingMediaAttachments.isEmpty || !rejectedItems.isEmpty,
            workspace.stagedVoiceMessage == nil
        {
            PendingMediaDraftStrip(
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
        }

        if let context = composerMentionContext {
            let candidates = mentionCandidates(for: context)
            if !candidates.isEmpty {
                ComposerMentionPicker(
                    candidates: candidates,
                    highlightedIndex: highlightedMentionIndex(in: candidates),
                    onHighlight: { mentionHighlightIndex = $0 }
                ) { candidate in
                    insertMention(candidate, for: context)
                }
                .padding(.bottom, 6)
            }
        }

        if model.dictation.isActive {
            DictationComposerView(
                state: model.dictation.state,
                transcript: model.dictation.transcript,
                // The search strip's field binds Return (next match) and Escape (close).
                claimsReturnAndEscape: !model.search.isActive,
                onCancel: model.dictation.cancel,
                onFinish: model.dictation.stop
            )
            // Words spoken for one draft never land in another: starting or ending an edit swaps
            // the draft, and a notice replacing the composer (a block, a removal, selection mode)
            // takes the bar away with the dictation still running.
            .onChange(of: workspace.editingMessageContext?.targetMessageId) { _, _ in
                model.dictation.cancel()
            }
            .onChange(of: workspace.selectedComposerDraftKey) { _, _ in
                model.dictation.cancel()
            }
            .onDisappear {
                model.dictation.cancel()
            }
        } else if workspace.isRecordingVoiceMessage {
            VoiceRecordingComposerView(
                samples: workspace.voiceRecordingSamples,
                durationSeconds: workspace.voiceRecordingDurationSeconds,
                onStop: {
                    Task { await workspace.finishVoiceRecording() }
                }
            )
        } else if let stagedVoiceMessage = workspace.stagedVoiceMessage {
            VoiceMessageDraftComposerView(
                attachment: stagedVoiceMessage,
                isSending: workspace.isSending,
                canSend: workspace.canSend,
                sendHelp: L10n.string("Send"),
                onDiscard: workspace.discardStagedVoiceMessage,
                onSend: {
                    Task { await workspace.sendDraft() }
                }
            )
        } else {
            HStack(alignment: .bottom, spacing: 8) {
                if workspace.editingMessageContext == nil {
                    // A GIF goes out as its GIPHY text envelope, through the same durable text
                    // send the conversation model uses, so it needs no composer state of its own.
                    ComposerAttachmentMenu(
                        giphyAPIKey: canUseComposer ? GiphyBuildConfig.current().apiKey : nil,
                        isDisabled: workspace.isSending,
                        onAttachFiles: { isFileImporterPresented = true },
                        // Not a `sendDraft()`, so the send signal never moves; scroll to it here.
                        sendGIF: { media in
                            try await model.sendText(media.wireText)
                            Task { await jumpToNewest() }
                        },
                        stickers: canUseComposer && !isBlockedDirectPeer && workspace.editingMessageContext == nil
                            ? model.stickers : nil,
                        sendSticker: { sticker in
                            let reply = workspace.replyDraftContext?.targetMessageId
                            try await model.stickers?.send(sticker, groupIdHex: model.groupIdHex, replyingTo: reply)
                            if let reply, workspace.replyDraftContext?.targetMessageId == reply {
                                workspace.cancelReply()
                            }
                            Task { await jumpToNewest() }
                        },
                        onCreatePoll: ComposerAttachmentOption.pollsAvailable(
                            in: chat,
                            isPeerBlocked: isBlockedDirectPeer,
                            isEditing: workspace.editingMessageContext != nil
                        ) ? { isPollComposerPresented = true } : nil
                    )
                }

                HStack(alignment: .bottom, spacing: 6) {
                    ComposerMessageInputView(
                        text: $workspace.draftText,
                        placeholder: workspace.editingMessageContext == nil
                            ? L10n.string("Message") : L10n.string("Edit message"),
                        emojiInsertion: composerEmojiInsertion,
                        onEmojiInsertionConsumed: { insertionID in
                            guard composerEmojiInsertion?.id == insertionID else { return }
                            composerEmojiInsertion = nil
                        },
                        mentionInsertion: composerMentionInsertion,
                        onMentionInsertionConsumed: { insertionID in
                            guard composerMentionInsertion?.id == insertionID else { return }
                            composerMentionInsertion = nil
                        },
                        mentionSelections: $workspace.composerMentionSelections,
                        mentionContextScope: workspace.selectedComposerDraftKey,
                        onMentionContextChange: { context in
                            if context != composerMentionContext {
                                mentionHighlightIndex = 0
                            }
                            composerMentionContext = context
                            if context != nil {
                                workspace.ensureMentionRosterLoaded()
                            }
                        },
                        onMentionCommand: { command in
                            guard let context = composerMentionContext else { return false }
                            let candidates = mentionCandidates(for: context)
                            guard !candidates.isEmpty else { return false }
                            let index = highlightedMentionIndex(in: candidates)
                            if command == .accept {
                                return insertMention(candidates[index], for: context)
                            }
                            // The arrows stay consumed at either end, so the caret never jumps
                            // while the picker is showing.
                            mentionHighlightIndex = command.movingHighlight(index, among: candidates.count)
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
                                guard workspace.editingMessageContext != nil else { return false }
                                workspace.cancelEditingMessage()
                                return true
                            }
                        },
                        onPasteMedia: { attachments in
                            guard workspace.editingMessageContext == nil else { return }
                            Task {
                                await stageMediaAttachments {
                                    await workspace.addPastedMediaAttachments(attachments)
                                }
                            }
                        },
                        onSend: sendComposer,
                        focusRequestID: composerFocusRequester.requestID,
                        onFocusRequestConsumed: composerFocusRequester.consume
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if workspace.editingMessageContext == nil {
                        Button {
                            isComposerEmojiPickerPresented.toggle()
                        } label: {
                            Label(L10n.string("Emoji"), systemImage: "face.smiling")
                                .labelStyle(.iconOnly)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.isSending)
                        .help(L10n.string("Emoji"))
                        .accessibilityLabel(L10n.string("Emoji"))
                        .popover(isPresented: $isComposerEmojiPickerPresented, arrowEdge: .bottom) {
                            ChatEmojiPicker(custom: .conversation(model)) { emoji in
                                composerEmojiInsertion = ComposerEmojiInsertion(emoji: emoji)
                                isComposerEmojiPickerPresented = false
                            }
                        }
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .frame(minHeight: 36)
                .background {
                    MessagesComposerFieldBackground()
                }
                .accessibilityIdentifier("composer.message")

                if workspace.editingMessageContext != nil {
                    HStack(spacing: 0) {
                        if DictationSupport.isSupportedOS, DictationPreference.shared.isEnabled {
                            ComposerDictationButton(
                                isDisabled: workspace.isSending || workspace.isRecordingVoiceMessage
                                    || workspace.isPreparingVoiceRecording,
                                action: startDictation
                            )
                        }

                        Button {
                            workspace.cancelEditingMessage()
                        } label: {
                            Label(L10n.string("Cancel edit"), systemImage: "xmark")
                                .labelStyle(.iconOnly)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.isSending)
                        .help(L10n.string("Cancel edit"))
                        .accessibilityLabel(L10n.string("Cancel edit"))
                    }
                    .padding(.horizontal, 2)
                    .wnFloatingGlass(in: Capsule(), interactive: true)
                } else {
                    HStack(spacing: 0) {
                        if DictationSupport.isSupportedOS, DictationPreference.shared.isEnabled {
                            ComposerDictationButton(
                                isDisabled: workspace.isSending || workspace.isRecordingVoiceMessage
                                    || workspace.isPreparingVoiceRecording,
                                action: startDictation
                            )
                        }

                        Button {
                            Task { model.showVoiceRecordingNotice(await workspace.toggleVoiceRecording()) }
                        } label: {
                            Label(voiceRecordingButtonHelp, systemImage: "mic")
                                .labelStyle(.iconOnly)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.isSending || !workspace.canRecordVoiceMessage)
                        .help(voiceRecordingButtonHelp)
                        .accessibilityLabel(voiceRecordingButtonHelp)
                    }
                    .padding(.horizontal, 2)
                    .wnFloatingGlass(in: Capsule(), interactive: true)
                }

                let sendTitle =
                    workspace.editingMessageContext == nil
                    ? L10n.string("Send") : L10n.string("Save edit")
                Button(action: sendComposer) {
                    Group {
                        if workspace.isSending {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.72)
                        } else {
                            Label(
                                sendTitle,
                                systemImage: workspace.editingMessageContext == nil ? "arrow.up" : "checkmark"
                            )
                            .labelStyle(.iconOnly)
                            .font(.body.weight(.semibold))
                        }
                    }
                    .foregroundStyle(workspace.canSend ? WNColor.fillContentPrimary : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background {
                        if workspace.canSend {
                            Circle().fill(WNColor.fillPrimary)
                        } else {
                            Color.clear.wnFloatingGlass(in: Circle())
                        }
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!workspace.canSend)
                .help(sendTitle)
                .accessibilityLabel(sendTitle)
            }
        }
    }

    /// Listens into this chat's composer. The words join whatever draft is in the field when
    /// dictation finishes — the same draft it started on, since switching chats or edits cancels
    /// it — and the field takes focus so the person can read them and send.
    private func startDictation() {
        let draftKey = workspace.selectedComposerDraftKey
        model.dictation.begin(localeIdentifiers: DictationLanguages.candidates) { result in
            guard workspace.selectedComposerDraftKey == draftKey else { return }
            workspace.draftText = DictationTextMerge.merged(draft: workspace.draftText, transcript: result.text)
            composerFocusRequester.request()
        }
    }

    /// Explains a mic button that is off because the composer already holds something. A
    /// recording is sent on its own, so it can only start from an empty composer — saying so on
    /// hover is friendlier than letting the tap silently discard the draft.
    private var voiceRecordingButtonHelp: String {
        workspace.canRecordVoiceMessage
            ? L10n.string("Voice message") : L10n.string("A voice message is sent on its own")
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
            return { Task { await workspace.finishVoiceRecording() } }
        }
        guard session.accountScope?.chatListSelection.isActive != true else { return nil }
        return { isSharedMediaLibraryPresented = false }
    }

    /// Search within this chat, offered by the header button and Edit ▸ Find in Conversation.
    /// Offered for an invite not yet accepted too: its transcript is on screen and global search
    /// already finds its messages, so in-chat search must not be the one place they are hidden.
    /// `hasMessages` follows the header button's rule, so the command is disabled where it is.
    private func searchCommand(hasMessages: Bool) -> ConversationSearchCommand {
        ConversationSearchCommand(
            accountID: model.account.id,
            chatID: chat.id,
            model: model.search,
            open: openSearch,
            hasMessages: hasMessages,
            selectionRevision: findSelectionRevision,
            selectedTextForFind: {
                ConversationFindSelection.selectedQuery(from: NSApp.keyWindow?.firstResponder)
            },
            useSelectionForFind: { query in
                openSearch(withQuery: query)
            }
        )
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

    /// Sends the composer: a draft using custom emoji goes out with their images, anything else
    /// through the ordinary send.
    private func sendComposer() {
        Task {
            switch await CustomEmojiComposerSend.send(workspace: workspace, conversation: model) {
            case .notCustom: await workspace.sendDraft()
            case .sent: await jumpToNewest()
            case .kept: break
            }
        }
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
        composerMentionContext = nil
        composerMentionInsertion = nil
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
        model.setVisibleMessageIds(ids.filter(workspace.selectedTimelineContainsMessage))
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

private struct StartupView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 28) {
            // The window's splash. It showed a spinner over an empty pane before — the app's own
            // mark was on disk as a baked dark tile that could not be drawn on a light surface,
            // so the first thing a launch showed was nothing in particular. `WhiteNoiseMarkView`
            // is ink rather than a tile, so it can stand here.
            WhiteNoiseMarkView(width: OnboardingLayout.minimumMarkWidth)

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

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No chats", locale: locale),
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
            ChatHistoryReceivingNotice(model: deviceLinking, groupIdHex: chat.id)
                .padding(.horizontal, 16)

            if isSelectionMode, let selectionBar {
                selectionBar
                    .padding(.horizontal, 16)
                    // Align the bar with the composer's bottom inset.
                    .padding(.bottom, 16)
            } else if !isSelectionMode {
                VStack(spacing: 8) {
                    // The core rejects sends to a group the local account left or was
                    // removed from (`invalid_transition`), so the whole composer —
                    // reply/media drafts included — gives way to an explanatory notice.
                    if !chat.lifecycle.allowsMessaging {
                        // A disband ends the group for everyone, members included, so it
                        // outranks where this account stood in it.
                        GroupLifecycleComposerNotice(lifecycle: chat.lifecycle)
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
                        PendingGroupInviteComposerNotice(chat: chat)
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
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                // The native bottom accessory supplies the scroll edge. Earlier systems need
                // a surface behind the invitation actions to keep scrolled messages out.
                .background {
                    if !ConversationScrollEdges.areNative, chat.pendingConfirmation,
                        chat.lifecycle.allowsMessaging, !chat.isNoLongerMember
                    {
                        MessagesComposerBarBackground()
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { newHeight in
            guard newHeight > 0, abs(newHeight - measuredHeight) > 1 else { return }
            measuredHeight = newHeight
        }
    }
}

/// What an open chat shows before it has messages: its first page loading, or nothing yet.
private struct ConversationPlaceholder: View {
    let isLoading: Bool
    /// An invitation not yet answered has no history to show, and the footer already says what it
    /// is and how to answer it, so the pane stays empty rather than saying "No Messages" above it.
    var isAwaitingInvitation = false

    var body: some View {
        VStack {
            if isLoading {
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
        ContentUnavailableView(
            L10n.string("No messages", locale: locale),
            systemImage: "text.bubble"
        )
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

/// The detail pane with no conversation in it.
///
/// Which of the three things it has to say is decided here rather than in the rail,
/// because the rail cannot say the useful one: an account with no chats at all has
/// nothing to select, so "Select a chat" would be pointing at an empty list. In that
/// case the invitation to start one takes this pane — the widest, most legible space
/// in the window — and `ChatListDrawerView` leaves its own copy of the notice off so
/// the window carries the message once instead of twice.
private struct EmptyDetailView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    var deviceLinking: DeviceLinkingViewModel? = nil
    var onOpenDevicesSettings: () -> Void = {}

    var body: some View {
        Group {
            if workspace.accounts.isEmpty {
                ContentUnavailableView(
                    L10n.string("No accounts", locale: locale),
                    systemImage: "person.crop.circle.badge.questionmark"
                )
            } else if workspace.hasNoChats, let linkedEmptyState = deviceLinking?.linkedEmptyState {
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
            } else if workspace.hasNoChats {
                ContentUnavailableView {
                    Label(
                        L10n.string("No chats yet", locale: locale),
                        systemImage: "bubble.left.and.bubble.right"
                    )
                } description: {
                    Text(L10n.string("Start a conversation", locale: locale))
                } actions: {
                    Button {
                        workspace.showNewChat()
                    } label: {
                        Label(L10n.string("New chat", locale: locale), systemImage: "square.and.pencil")
                    }
                    .wnPrimaryButtonStyle()
                    .disabled(workspace.isNewChatComposerVisible)
                }
            } else {
                ContentUnavailableView(
                    L10n.string("Select a chat", locale: locale),
                    systemImage: "bubble.left.and.bubble.right"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

#Preview("Conversation placeholder — loading") {
    ConversationPlaceholder(isLoading: true)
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
    EmptyDetailView()
        .environment(WorkspaceState.preview())
        .frame(width: 480, height: 360)
}

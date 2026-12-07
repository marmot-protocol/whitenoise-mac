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

    let settings: SettingsWindowCoordinator

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { workspace.isChatListVisible ? .all : .detailOnly },
            set: { workspace.isChatListVisible = $0 != .detailOnly }
        )
    }

    private var isShowingSettings: Bool {
        settings.isPresented
            && workspace.showsMessengerChrome
            && session.accountScope?.account.id == workspace.activeAccount?.id
            && session.accountScope?.account.id == settings.accountID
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
                            DetailPaneView(settings: settings)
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
                DetailPaneView(settings: settings)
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
            workspace.activeAccountId.map {
                MessengerCommandContext(
                    workspace: workspace,
                    accountID: $0,
                    selectedConversation: { session.accountScope?.selectedConversationModel },
                    onSearchAllMessages: openSidebarGlobalSearch,
                    isMessengerWindowTarget: {
                        !settings.isPresented && MessengerCommandContext.acceptsCommandsInKeyWindow()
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
                                    openPreferences: { settings.open(at: .preferences) }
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
                    timestampLocale: locale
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
    /// The words dictation has written into the field so far; nil while not dictating.
    @State private var dictationInsertion: ComposerDictationInsertion?
    @State private var composerEmojiInsertion: ComposerEmojiInsertion?
    @State private var composerMentionContext: ComposerMentionContext?
    /// The picker row Tab or Return would take. Back to the top whenever the "@query" changes.
    @State private var mentionHighlightIndex = 0
    @State private var composerMentionInsertion: ComposerMentionInsertion?
    @State private var imageGallery: MessageImageGalleryPresentation?
    @State private var isSharedMediaLibraryPresented = false
    @State private var sharedMediaCategory: SharedMediaLibraryCategory = .media
    @State private var sharedMediaViewer: SharedMediaViewerPresentation?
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
    /// How far the window's toolbar reaches over the top of the transcript, measured against the
    /// window (`WindowToolbarOverlapReader`); nil until first measured. macOS 26 and later only.
    @State private var transcriptToolbarOverlap: CGFloat?
    /// Whether the emoji panel opened from the + menu's Custom Emoji, scrolled to them.
    @State private var composerEmojiPickerStartsAtCustom = false
    @State private var emojiButtonAnchor = ComposerControlAnchor()
    @State private var attachmentButtonAnchor = ComposerControlAnchor()
    @State private var isComposerExpanded = false
    @State private var isHoveringComposerField = false
    /// The pointer over the draft's text, which SwiftUI's hover cannot see (an AppKit text view).
    @State private var isHoveringComposerText = false
    /// The pointer is on the expand pill, which stands over the field's top edge: it keeps the
    /// pill up while the pointer moves from the field onto it.
    @State private var isHoveringExpandPill = false
    /// The pill stays up a moment after the pointer leaves the field and the pill, so it survives
    /// the strip between the text and the field's top edge that neither hover sees.
    @State private var isExpandPillShown = false
    /// The macOS 26 `+` menu's entries while it is open (nil when closed), drawn over the whole
    /// conversation because the footer that holds the `+` clips what grows out of it.
    @State private var attachmentMenuOptions: [ComposerAttachmentOption]?
    @State private var attachmentMenuHighlight: ComposerAttachmentOption?
    @State private var attachmentMenuChoice: ComposerAttachmentOption?
    /// Where the field's caret is, read when dictation starts. Not observed: it changes with every
    /// caret move and nothing redraws from it.
    @State private var composerCaret = ComposerCaretTracker()
    @State private var composerTextScroll = ComposerTextScroll()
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
    /// Opens Settings → Preferences, where the Quick Reactions the emoji panel offers are edited.
    let openPreferences: () -> Void

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: {
                !workspace.isTimelineSelectionMode
                    && (workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil)
            },
            set: { presented in
                if presented {
                    guard !workspace.isTimelineSelectionMode else { return }
                    guard !workspace.isGroupDetailsPresented, workspace.contactDetailsTarget == nil else { return }
                    Task { await workspace.showGroupDetails(for: chat) }
                } else if workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil {
                    workspace.closeGroupDetails()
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

    /// Whether a file dropped on the conversation would join the draft: never behind a notice
    /// that replaces the composer, and never into an edit, which keeps the message's media.
    private var canAcceptFileDrop: Bool {
        canUseComposer && !model.isSendingRecordedTake && workspace.editingMessageContext == nil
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
        let rowContext = TranscriptRowContext(
            canVoteInPolls: canUseComposer,
            showsDebugMetadata: workspace.streamingDebugEnabled,
            isSelectionMode: workspace.isTimelineSelectionMode,
            localeIdentifier: locale.identifier,
            referenceDay: Calendar.current.ordinality(of: .day, in: .era, for: timestampReferenceDate) ?? 0
        )
        let searchMatchMessageId = model.search.isActive ? model.search.currentMatchMessageId : nil
        let searchHighlight = model.search.isActive ? MessageSearchHighlight(query: model.search.query) : nil
        let hasTranscriptMessages = !messageIDs.isEmpty || !pendingOutgoingRows.isEmpty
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
            measuredHeight: $floatingComposerHeight
        ) {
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
                                    isLoading: isLoadingInitialPage, isAwaitingInvitation: chat.pendingConfirmation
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
                                    // The main chat and each thread get a table of their own, so
                                    // going into a thread and back starts each from its own scroll
                                    // request.
                                    contentID: openThreadId.map { "\(chat.id)/\($0)" } ?? chat.id,
                                    anchorsPosition: \.anchorsPosition,
                                    onTopRowChanged: { row, startsAbove in
                                        pinnedDate.day = row?.pinnedDay(startsAboveViewport: startsAbove)
                                    },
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
                                            imageGallery = gallery
                                        } onNavigateToMessage: { targetMessageId in
                                            Task { await revealMessage(targetMessageId) }
                                        }
                                    }
                                )
                                // Before macOS 26 the same, by identity: a fresh table per thread.
                                .id(nativeScrollEdges ? nil : openThreadId ?? "")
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
                .focusedSceneValue(\.conversationSearch, searchCommand)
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

                transcript.overlay(alignment: .bottomLeading) {
                    // Floats just above the footer rather than inside it, so opening it never
                    // changes the footer's measured height and the transcript stays put. It sits
                    // on the field's text column, where the "@" was typed; the caret stays in the
                    // field, which keeps the arrows, Tab, Return and Escape.
                    if let context = composerMentionContext, !workspace.isTimelineSelectionMode,
                        !workspace.isRecordingVoiceMessage,
                        workspace.stagedVoiceMessage == nil,
                        ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
                    {
                        let candidates = mentionCandidates(for: context)
                        if !candidates.isEmpty {
                            ComposerMentionPicker(
                                candidates: candidates,
                                highlightedIndex: highlightedMentionIndex(in: candidates),
                                onHighlight: { mentionHighlightIndex = $0 }
                            ) { candidate in
                                insertMention(candidate, for: context)
                            }
                            .padding(
                                .leading,
                                ConversationFooterLayout.horizontalInset + ComposerFieldLayout.textColumn
                                    + (workspace.editingMessageContext == nil
                                        ? ComposerFieldLayout.fieldLeadingWithAttachmentButton : 0)
                            )
                            .padding(.trailing, ConversationFooterLayout.horizontalInset)
                            .padding(.bottom, floatingComposerHeight + 6)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    // An overflowing draft shows an expand pill on hover (T08, M-184, M-190).
                    // The same hover control folds it back while there are still extra lines.
                    // Drawn here, over the conversation, because the footer clips what reaches past
                    // its top edge; centred on the field, which starts after the `+`. Its click area
                    // reaches down to the field, so the pointer never crosses a gap to reach it.
                    if isExpandPillShown, composerTextScroll.exceedsCollapsedHeight,
                        composerMentionContext.map({ mentionCandidates(for: $0).isEmpty }) ?? true,
                        attachmentMenuOptions == nil,
                        !workspace.isTimelineSelectionMode,
                        !workspace.isRecordingVoiceMessage, workspace.stagedVoiceMessage == nil,
                        ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
                    {
                        ComposerExpandPill(
                            isExpanded: isComposerExpanded,
                            onHoverChange: { isHoveringExpandPill = $0 }
                        ) {
                            withAnimation(.snappy(duration: 0.22)) { isComposerExpanded.toggle() }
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
                .onChange(of: composerTextScroll.exceedsCollapsedHeight) { _, exceedsHeight in
                    if !exceedsHeight { isComposerExpanded = false }
                }
                // Shown at once on hover; hidden only once the pointer has stayed away a moment.
                // `task(id:)` cancels the pending hide when the pointer comes back.
                .task(id: isHoveringComposerField || isHoveringComposerText || isHoveringExpandPill) {
                    if isHoveringComposerField || isHoveringComposerText || isHoveringExpandPill {
                        withAnimation(.easeOut(duration: 0.15)) { isExpandPillShown = true }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.15)) { isExpandPillShown = false }
                }
                .overlay(alignment: .bottomLeading) {
                    // The `+` menu (M-179, M-191): a panel of its own above the `+` circle, its
                    // leading edge on the circle's, clear of the circle by a small gap.
                    if let options = attachmentMenuOptions, canShowAttachmentMenu {
                        ComposerAttachmentPanel(
                            options: options,
                            highlighted: $attachmentMenuHighlight,
                            onSelect: { option in
                                closeAttachmentMenu()
                                attachmentMenuChoice = option
                            },
                            onClose: closeAttachmentMenu, opener: attachmentButtonAnchor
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
                        isPresented: isComposerEmojiPickerPresented && canShowEmojiPicker,
                        pageOpacity: 0.9, opener: emojiButtonAnchor,
                        onOutsideClick: { isComposerEmojiPickerPresented = false }
                    ) {
                        ChatEmojiPicker(
                            custom: workspace.editingMessageContext == nil
                                ? CustomEmojiPickerContent.conversation(model) : nil,
                            quickReactions: workspace.quickReactions,
                            onEditQuickReactions: {
                                isComposerEmojiPickerPresented = false
                                openPreferences()
                            },
                            startsAtCustomEmoji: composerEmojiPickerStartsAtCustom,
                            onDismiss: closeComposerEmojiPicker
                        ) { emoji in
                            cancelDictation(restoringDraft: false)
                            composerEmojiInsertion = makeInsertion(emoji: emoji)
                            isComposerEmojiPickerPresented = false
                        }
                    }
                    .frame(width: 0, height: 0)
                    .padding(.trailing, ConversationFooterLayout.horizontalInset)
                    .padding(.bottom, floatingComposerHeight + 6)
                }
                .animation(.snappy(duration: 0.2), value: isComposerEmojiPickerPresented)
                .onChange(of: canShowEmojiPicker) { _, canShow in
                    if !canShow { isComposerEmojiPickerPresented = false }
                }
                .onChange(of: model.search.isActive) { _, opened in
                    if opened { isComposerEmojiPickerPresented = false }
                }
                .onChange(of: session.accountScope?.globalMessageSearch.isActive) { _, opened in
                    if opened == true { isComposerEmojiPickerPresented = false }
                }
                .onChange(of: canShowAttachmentMenu) { _, canShow in
                    if !canShow { dismissAttachmentMenu() }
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

            // Large shared-media library renders in the spacious conversation content area while
            // keeping the transcript mounted underneath (preserving scroll position and draft) and
            // keeping the trailing inspector intact (D04, #1044).
            if isSharedMediaLibraryPresented {
                SharedMediaLibraryView(
                    model: attachmentModel,
                    category: $sharedMediaCategory,
                    onBack: { isSharedMediaLibraryPresented = false },
                    onOpenMedia: { sharedMediaViewer = $0 }
                )
                .background { MessagesTranscriptBackground() }
                .zIndex(3)
            }

            if let sharedMediaViewer {
                SharedMediaViewerOverlay(presentation: sharedMediaViewer, model: attachmentModel) {
                    self.sharedMediaViewer = nil
                }
                .id(sharedMediaViewer.id)
                .transition(.opacity)
                .zIndex(4)
            }
        }
        .animation(.smooth(duration: 0.18), value: sharedMediaViewer?.id)
        .conversationToolbar(
            messenger: MessengerCommandContext(
                workspace: workspace,
                accountID: workspace.activeAccountId ?? "",
                selectedConversation: { model },
                isMessengerWindowTarget: { true }
            ),
            chat: chat,
            model: model,
            metadata: workspace.conversationMetadataByChat[chat.id],
            isCatchingUp: session.accountScope?.recoveryStatus.isCatchingUp(groupIdHex: chat.id) == true,
            isGroupDetailsPresented: workspace.isGroupDetailsPresented,
            isDetailsPanePresented: workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil,
            blockedUsersModel: blockedUsersModel,
            isGroupImagePickerPresented: $workspace.isGroupImagePickerPresented,
            onSearch: searchCommand.open,
            escapeEndsMessageSelection: session.accountScope?.chatListSelection.isActive != true
        )
        // Native trailing inspector beside the selected conversation (N06, #1042). Attached after
        // `.conversationToolbar` so the conversation toolbar stays cleanly scoped to the chat pane
        // and never triggers macOS toolbar overflow when the inspector animates open or closed.
        .inspector(isPresented: inspectorPresented) {
            Group {
                if let contact = workspace.contactDetailsTarget {
                    ContactDetailsPane(
                        contact: contact,
                        blockedUsersModel: blockedUsersModel,
                        returnsToGroupInfo: workspace.isGroupDetailsPresented
                    )
                } else {
                    GroupDetailsPane(
                        chat: chat,
                        conversationModel: model,
                        attachmentModel: attachmentModel,
                        safetyModel: safetyModel,
                        disbandModel: disbandModel,
                        accountDevicesModel: accountDevicesModel,
                        blockedUsersModel: blockedUsersModel,
                        onSearchInChat: openSearch,
                        onOpenSharedMediaLibrary: { isSharedMediaLibraryPresented = true },
                        onOpenSharedMediaViewer: { sharedMediaViewer = $0 }
                    )
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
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
                dismissAttachmentMenu()
                isComposerEmojiPickerPresented = false
                workspace.cancelMessageSelection()
            }
        }

    }

    private var composerOwnsEscape: Bool {
        !model.search.isActive && !workspace.isNewChatComposerVisible
            && session.accountScope?.globalMessageSearch.isActive != true && imageGallery == nil
            && !isSharedMediaLibraryPresented && sharedMediaViewer == nil && !workspace.isTimelineSelectionMode
    }

    private var canShowAttachmentMenu: Bool {
        canShowEmojiPicker && workspace.editingMessageContext == nil
    }

    private var canShowEmojiPicker: Bool {
        imageGallery == nil && !isSharedMediaLibraryPresented && sharedMediaViewer == nil
            && !workspace.isTimelineSelectionMode && !workspace.isRecordingVoiceMessage && !model.isSendingRecordedTake
            && workspace.stagedVoiceMessage == nil
            && ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
    }

    private func dismissAttachmentMenu() {
        attachmentMenuOptions = nil
        attachmentMenuHighlight = nil
        attachmentMenuChoice = nil
    }

    private func invalidateConversationPresentation() {
        composerEmojiInsertion = nil
        cancelDictation(restoringDraft: false)
        isComposerEmojiPickerPresented = false
        isComposerExpanded = false
        composerCaret.reset()
        dismissAttachmentMenu()
        isPollComposerPresented = false
        imageGallery = nil
        isSharedMediaLibraryPresented = false
        sharedMediaCategory = .media
        sharedMediaViewer = nil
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
                        // Opens the field's emoji picker at the custom emoji (an edit, saved
                        // as plain text, has no + at all).
                        onCustomEmoji: canUseComposer ? { openComposerEmojiPicker(atCustomEmoji: true) } : nil,
                        onCreatePoll: ComposerAttachmentOption.pollsAvailable(
                            in: chat,
                            isPeerBlocked: isBlockedDirectPeer,
                            isEditing: workspace.editingMessageContext != nil
                        ) ? { isPollComposerPresented = true } : nil,
                        menuRequest: $attachmentMenuOptions,
                        chosenOption: $attachmentMenuChoice, closeMenu: closeAttachmentMenu,
                        anchor: attachmentButtonAnchor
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
                                emojiInsertion: composerEmojiInsertion,
                                validateInsertion: validateInsertion,
                                onEmojiInsertionConsumed: { insertionID in
                                    guard composerEmojiInsertion?.id == insertionID else { return }
                                    composerEmojiInsertion = nil
                                    dictationInsertionApplied(insertionID)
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
                                    switch command {
                                    case .accept:
                                        return insertMention(candidates[index], for: context)
                                    case .dismiss:
                                        // Closed until the "@query" changes: the text view only reports
                                        // a different one, so the same token doesn't reopen it.
                                        composerMentionContext = nil
                                        return true
                                    case .moveUp, .moveDown:
                                        break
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
                                        // Escape first takes back what dictation wrote and stops it.
                                        if model.dictation.isActive {
                                            cancelDictation(restoringDraft: true)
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
                                        await stageMediaAttachments {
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
                                caret: composerCaret,
                                scroll: composerTextScroll,
                                isExpanded: isComposerExpanded,
                            )
                            // AppKit's tracking, not `onHover`, which loses the pointer over the
                            // text view. Behind the text alone: over the trailing controls it
                            // would take their own hover washes away.
                            .background {
                                ComposerHoverTracker { hovering in
                                    withAnimation(.easeOut(duration: 0.15)) { isHoveringComposerText = hovering }
                                }
                            }
                            // Centred on the controls while it is one line; grows upward past them
                            // with the same clearance from the field's edge.
                            .padding(.vertical, ComposerFieldLayout.textVerticalInset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: MessagesLayout.composerInlineControlSize)

                            ComposerTrailingControls(
                                isSending: workspace.isSending,
                                isEmojiPickerOpen: isComposerEmojiPickerPresented,
                                showsVoiceMessage: workspace.canRecordVoiceMessage && !workspace.isSending
                                    && !model.dictation.isActive,
                                isVoiceMessageEnabled: !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording,
                                showsDictation: DictationSupport.isSupportedOS && DictationPreference.shared.isEnabled,
                                isDictationEnabled: !workspace.isSending && !workspace.isRecordingVoiceMessage
                                    && !workspace.isPreparingVoiceRecording && model.dictation.state != .finishing
                                    && dictationInsertion?.isFinishing != true,
                                isDictating: model.dictation.isActive,
                                // `canRecordVoiceMessage` is exactly "nothing to send and not editing",
                                // the complement of the content `canSend` needs, so Send and Voice
                                // trade places (M-180). An edit shows Save only once it changed.
                                showsSend: !workspace.canRecordVoiceMessage || workspace.isSending,
                                isEditing: workspace.editingMessageContext != nil,
                                canSend: workspace.canSend && dictationInsertion?.isFinishing != true
                                    && editHasChanges(),
                                emojiAnchor: emojiButtonAnchor,
                                onEmoji: {
                                    if isComposerEmojiPickerPresented {
                                        closeComposerEmojiPicker()
                                    } else {
                                        openComposerEmojiPicker(atCustomEmoji: false)
                                    }
                                },
                                onVoiceMessage: {
                                    Task { model.showVoiceRecordingNotice(await workspace.toggleVoiceRecording()) }
                                },
                                onDictate: {
                                    if model.dictation.isActive {
                                        model.dictation.stop()
                                    } else {
                                        startDictation()
                                    }
                                },
                                onSend: sendComposer,
                                onCancelDictation: model.dictation.isActive
                                    ? { cancelDictation(restoringDraft: true) } : nil,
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
                            if composerTextScroll.overflows {
                                ComposerScrollKnob(
                                    position: composerTextScroll.position,
                                    proportion: composerTextScroll.proportion,
                                    onScroll: composerTextScroll.scroll(to:)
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
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.15)) { isHoveringComposerField = hovering }
                }
                // Dictated words reach the field as they are heard.
                .onChange(of: model.dictation.transcript) { _, transcript in
                    writeDictation(transcript.text)
                }
                .onChange(of: dictationInsertion.map { _ in ComposerEditorText(workspace.draftText) }) { _, draft in
                    // The editor acknowledges each dictation write before this update. A different
                    // draft came from another edit, even if the recognizer has gone quiet.
                    if let insertion = dictationInsertion, draft != insertion.expectedDraft {
                        cancelDictation(restoringDraft: false)
                    }
                }
                // Words spoken for one draft never land in another: starting or ending an edit
                // swaps the draft, and a notice replacing the composer (a block, a removal,
                // selection mode) takes the field away with the dictation still running.
                .onChange(of: showsTextField) { _, visible in
                    if !visible { cancelDictation(restoringDraft: false) }
                }
                .onChange(of: workspace.editingMessageContext?.targetMessageId) { _, _ in
                    cancelDictation(restoringDraft: false)
                }
                .onChange(of: workspace.selectedComposerDraftKey) { _, _ in
                    cancelDictation(restoringDraft: false)
                }
                .onDisappear {
                    composerEmojiInsertion = nil
                    cancelDictation(restoringDraft: false)
                }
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
                    Task { await workspace.finishVoiceRecording() }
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
                    Task { await workspace.sendDraft() }
                }
            )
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
            await workspace.finishVoiceRecording()
            guard let liveChat = workspace.selectedChat,
                ConversationFooterLayout.showsComposer(
                    for: liveChat,
                    isBlockedDirectPeer: liveChat.directPeerAccountIdHex.map {
                        blockedUsersModel.isBlocked(accountID: $0)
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

    /// Opens the field's emoji panel above the composer, at the custom emoji when the + menu asked.
    private func openComposerEmojiPicker(atCustomEmoji: Bool) {
        guard canShowEmojiPicker else { return }
        composerEmojiPickerStartsAtCustom = atCustomEmoji
        isComposerEmojiPickerPresented = true
    }

    /// Closes the emoji panel and hands the keyboard back to the field.
    private func closeAttachmentMenu() {
        attachmentMenuHighlight = nil
        withAnimation(.snappy(duration: 0.24)) { attachmentMenuOptions = nil }
    }

    private func closeComposerEmojiPicker() {
        guard isComposerEmojiPickerPresented else { return }
        isComposerEmojiPickerPresented = false
        composerCaret.focusPreservingSelection()
    }

    private func makeInsertion(emoji: String, range: NSRange? = nil) -> ComposerEmojiInsertion {
        ComposerEmojiInsertion(
            emoji: emoji, range: range, draftKey: workspace.selectedComposerDraftKey,
            editedMessageID: workspace.editingMessageContext?.targetMessageId,
            expectedText: ComposerEditorText(workspace.draftText), requestsFocus: range == nil
        )
    }

    /// AppKit defers the write until the next main-queue turn. Recheck the live draft and the
    /// editor at delivery so switching chats, sending, typing or cancelling can supersede it.
    private func validateInsertion(_ insertion: ComposerEmojiInsertion, editorText: String) -> Bool {
        guard composerEmojiInsertion?.id == insertion.id else { return false }
        guard let key = insertion.draftKey, key == workspace.selectedComposerDraftKey,
            insertion.editedMessageID == workspace.editingMessageContext?.targetMessageId,
            insertion.expectedText == ComposerEditorText(workspace.draftText),
            insertion.expectedText == ComposerEditorText(editorText)
        else {
            composerEmojiInsertion = nil
            cancelDictation(restoringDraft: false)
            return false
        }
        return true
    }

    /// Listens into this chat's composer. The field stays as it is and the words go in at the caret
    /// as they are heard (M-180), replacing a selection, so the next part of a sentence can
    /// be dictated into the middle of a draft. Typing, sending or picking an emoji meanwhile keeps
    /// what was heard so far and stops listening; Escape takes the words back. Switching chats or
    /// edits cancels it.
    private func startDictation() {
        guard let draftKey = workspace.selectedComposerDraftKey else { return }
        composerCaret.focusPreservingSelection()
        let base = workspace.draftText
        dictationInsertion = ComposerDictationInsertion(
            draftKey: draftKey, base: base, range: composerCaret.selection(in: base),
            originalMentions: workspace.composerMentionSelections)
        model.dictation.begin(localeIdentifiers: DictationLanguages.candidates) { result in
            writeDictation(result.text, isFinal: true)
        }
    }

    /// Puts `text` in place of what dictation wrote so far. One write at a time: the field applies a
    /// write on its next pass, so a newer one waits for it and then goes in with the latest words.
    private func writeDictation(_ text: String, isFinal: Bool = false) {
        guard var insertion = dictationInsertion else { return }
        // The controller clears its transcript as it hands over the final words; that, and any
        // update after a cancel, is not something heard.
        guard isFinal || (model.dictation.isActive && !insertion.isFinishing) else { return }
        if isFinal { insertion.isFinishing = true }
        guard insertion.pendingID == nil else {
            insertion.waitingText = text
            dictationInsertion = insertion
            return
        }
        // Someone else changed the draft (typing, Send, an emoji): what is there stays, and
        // listening stops.
        guard workspace.selectedComposerDraftKey == insertion.draftKey,
            ComposerEditorText(workspace.draftText) == insertion.expectedDraft
        else {
            dictationInsertion = nil
            model.dictation.cancel()
            return
        }
        let dictated = DictationTextMerge.insertion(of: text, into: insertion.base, replacing: insertion.range)
        let words = dictated ?? (insertion.base as NSString).substring(with: insertion.range)
        var write = makeInsertion(
            emoji: words, range: NSRange(location: insertion.range.location, length: insertion.writtenLength))
        if dictated == nil { write.restoredMentions = insertion.originalMentions }
        insertion.pendingID = write.id
        insertion.pendingLength = (words as NSString).length
        dictationInsertion = insertion
        composerEmojiInsertion = write
    }

    /// The field applied a dictation write.
    private func dictationInsertionApplied(_ id: UUID) {
        guard var insertion = dictationInsertion, insertion.pendingID == id else { return }
        insertion.pendingID = nil
        insertion.writtenLength = insertion.pendingLength
        insertion.expectedDraft = ComposerEditorText(workspace.draftText)
        let waiting = insertion.waitingText
        insertion.waitingText = nil
        dictationInsertion = insertion
        if let waiting {
            writeDictation(waiting, isFinal: insertion.isFinishing)
        } else if insertion.isFinishing {
            dictationInsertion = nil
        }
    }

    /// Stops dictation. `restoringDraft` puts back what was under the caret when it started,
    /// unless the draft has changed since.
    private func cancelDictation(restoringDraft: Bool) {
        guard var insertion = dictationInsertion else {
            if model.dictation.isActive { model.dictation.cancel() }
            return
        }
        dictationInsertion = nil
        model.dictation.cancel()
        if let pendingID = insertion.pendingID, composerEmojiInsertion?.id == pendingID {
            composerEmojiInsertion = nil
        }
        guard restoringDraft,
            workspace.selectedComposerDraftKey == insertion.draftKey,
            ComposerEditorText(workspace.draftText) == insertion.expectedDraft,
            insertion.writtenLength > 0 || insertion.range.length > 0
        else { return }
        // An empty final transcript puts back the original text and mention identities. Wait for
        // the field to acknowledge it just as we do for the final words after Stop.
        insertion.pendingID = nil
        insertion.waitingText = nil
        dictationInsertion = insertion
        writeDictation("", isFinal: true)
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

    /// Search within this chat, offered by the header button and Edit ▸ Find in Conversation.
    /// Offered for an invite not yet accepted too: its transcript is on screen and global search
    /// already finds its messages, so in-chat search must not be the one place they are hidden.
    private var searchCommand: ConversationSearchCommand {
        ConversationSearchCommand(
            accountID: model.account.id,
            chatID: chat.id,
            model: model.search,
            open: openSearch,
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
        isSharedMediaLibraryPresented = false
        model.search.exclusions = searchExclusions
        model.search.activate()
        openedSearch = model.search
    }

    private func openSearch(withQuery query: String, anchorMessageId: String? = nil) {
        isSharedMediaLibraryPresented = false
        model.search.exclusions = searchExclusions
        model.search.activate(withQuery: query, anchorMessageId: anchorMessageId)
        openedSearch = model.search
    }

    private func closeSearch() {
        searchRevealTask?.cancel()
        searchRevealTask = nil
        model.search.end()
        openedSearch = nil
        composerFocusRequester.request()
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

    /// Sends the composer: a draft using custom emoji goes out with their images, anything else
    /// through the ordinary send.
    private func sendComposer() {
        // AppKit applies the final words (or the Escape restore) on the next main-queue turn.
        // Until then even a rapid second Return must leave the draft in the editor.
        guard dictationInsertion?.isFinishing != true, editHasChanges() else { return }
        cancelDictation(restoringDraft: false)
        withAnimation(.snappy(duration: 0.22)) { isComposerExpanded = false }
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
        pinnedDate.reset()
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
    let onSearchInChat: () -> Void
    let onOpenSharedMediaLibrary: () -> Void
    let onOpenSharedMediaViewer: (SharedMediaViewerPresentation) -> Void

    var body: some View {
        GroupDetailsSheet(
            chat: chat,
            conversationModel: conversationModel,
            attachmentModel: attachmentModel,
            safetyModel: safetyModel,
            disbandModel: disbandModel,
            accountDevicesModel: accountDevicesModel,
            isBlocked: { blockedUsersModel.isBlocked(accountID: $0) },
            onSearchInChat: onSearchInChat,
            onOpenSharedMediaLibrary: onOpenSharedMediaLibrary,
            onOpenSharedMediaViewer: onOpenSharedMediaViewer
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @Binding var measuredHeight: CGFloat
    let composer: Composer

    init(
        chat: ChatItem,
        model: ConversationViewModel,
        deviceLinking: DeviceLinkingViewModel,
        blockedUsersModel: BlockedUsersViewModel,
        moderationReporter: ModerationReporter?,
        isSelectionMode: Bool,
        isBlockedDirectPeer: Bool,
        measuredHeight: Binding<CGFloat>,
        @ViewBuilder composer: () -> Composer
    ) {
        self.chat = chat
        self.model = model
        self.deviceLinking = deviceLinking
        self.blockedUsersModel = blockedUsersModel
        self.moderationReporter = moderationReporter
        self.isSelectionMode = isSelectionMode
        self.isBlockedDirectPeer = isBlockedDirectPeer
        self._measuredHeight = measuredHeight
        // Built by the caller's body, so the state the composer reads is that view's dependency
        // wherever the footer is hosted.
        self.composer = composer()
    }

    var body: some View {
        VStack(spacing: 6) {
            ChatHistoryReceivingNotice(model: deviceLinking, groupIdHex: chat.id)
                .padding(.horizontal, ConversationFooterLayout.horizontalInset)

            if !isSelectionMode {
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
                    } else if chat.pendingConfirmation {
                        PendingGroupInviteComposerNotice(
                            chat: chat,
                            blockedUsersModel: blockedUsersModel,
                            moderationReporter: moderationReporter
                        )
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
                // The ended-membership, ended-group and blocked footers have no field or card of
                // their own, so the footer's standard surface runs to the conversation's sides and
                // bottom and keeps scrolled messages out from under their text.
                .background {
                    if !chat.lifecycle.allowsMessaging || chat.isNoLongerMember || isBlockedDirectPeer {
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

/// The words dictation has written into one draft: where they go, how much of the field
/// they cover now, and the draft as it stood after the last write, so a change made by anyone else
/// is noticed.
private struct ComposerDictationInsertion {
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

    init(
        draftKey: WorkspaceState.ComposerDraftKey, base: String, range: NSRange,
        originalMentions: [ComposerMentionSelection]
    ) {
        self.originalMentions = originalMentions
        self.draftKey = draftKey
        self.base = base
        self.range = range
        writtenLength = range.length
        expectedDraft = ComposerEditorText(base)
    }
}

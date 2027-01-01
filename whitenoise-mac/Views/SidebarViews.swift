//
//  SidebarViews.swift
//  whitenoise-mac
//
//  Left-hand navigation: the chat-list sidebar, its one native search for chats and
//  messages, the filter control, chat rows, and pending-invite badges.
//

import AppKit
import MarmotKit
import SwiftUI

/// The unread signal: a prominent `WNBadge` with the count, capped at "99+", or a bare dot when
/// the chat was marked unread by hand and there is nothing to count (M-24). A muted chat's count
/// is the same badge; the bell-slash beside the title says it is muted (M-120).
struct UnreadCountBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            WNBadge(count: count)
        } else {
            WNBadge(content: .dot)
                .accessibilityLabel(L10n.string("Marked unread"))
        }
    }
}

/// Only the list that actually displays the chosen chats offers the window's Escape fallback.
struct VisibleSidebarSelectionKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ChatListDrawerView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    /// Where focus goes back to when the sidebar search closes.
    @FocusState private var isChatListFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: ChatListViewModel?
    let historyNotices: HistoryNoticesViewModel?
    let recoveryStatus: AccountRecoveryStatusViewModel?
    let selection: ChatListSelectionViewModel?
    var chatNotifications: ChatNotificationSettingsController? = nil
    let search: ChatListSearchViewModel?
    let globalSearch: SidebarGlobalSearchViewModel?
    let attentionModel: AccountAttentionViewModel?
    let deviceLinking: DeviceLinkingViewModel?
    let otherProfileLinkRequests: [ProfileLinkRequestsMonitor.Request]
    let onReviewOtherProfileLinkRequest: (ProfileLinkRequestsMonitor.Request) -> Void
    let onOpenSettings: () -> Void
    let onAddProfile: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onOpenGlobalSearchResult: (GlobalMessageSearchResult, String) -> Void
    /// The New group draft's picture, with its pick error. The picture is kept between the members
    /// and name panes, the error only until the pane changes. Both are dropped once the composer leaves the group flow: closed (on Create, on cancel, on the account switch that
    /// closes it) or back on its first pane, which is also where New Chat restarts a draft.
    @State private var groupDraftPicture = GroupDraftPicture()
    /// The sidebar's one search field, in its row under the toolbar (M-26).
    @FocusState private var isSearchFocused: Bool
    /// Keeps the empty search bar open while the user tabs across its Chat, Sender, and Date controls.
    @FocusState private var isFilterBarFocused: Bool
    /// The chat result ↓ / ↑ have reached from the search field. Only marked, never opened, until
    /// Return; the Messages section keeps its own reached match after the chats.
    @State private var searchHighlightedChatId: String?
    /// Whether the search field's row is open under the toolbar. A query or active filter keeps it
    /// open as well.
    @State private var isSearchExpanded = false
    @State private var isDateFilterPresented = false
    @State private var emptyCollapseTask: Task<Void, Never>?
    /// A pending request (`⇧⌘F`, the toolbar's Search) to put the caret in the search field, even when
    /// it already shows a query. The field clears it once it has taken focus.
    @State private var searchFieldFocusRequest: UUID?
    /// The drawn height of each account notice row, so the list's empty state sits under the
    /// notices instead of over them.
    @State private var noticeRowHeights: [SidebarNoticeRow: CGFloat] = [:]
    @State private var listHeight: CGFloat = 0
    @State private var rowMenus = ChatRowMenus()

    init(
        model: ChatListViewModel? = nil,
        historyNotices: HistoryNoticesViewModel? = nil,
        recoveryStatus: AccountRecoveryStatusViewModel? = nil,
        selection: ChatListSelectionViewModel? = nil,
        chatNotifications: ChatNotificationSettingsController? = nil,
        search: ChatListSearchViewModel? = nil,
        globalSearch: SidebarGlobalSearchViewModel? = nil,
        attentionModel: AccountAttentionViewModel? = nil,
        deviceLinking: DeviceLinkingViewModel? = nil,
        otherProfileLinkRequests: [ProfileLinkRequestsMonitor.Request] = [],
        onReviewOtherProfileLinkRequest: @escaping (ProfileLinkRequestsMonitor.Request) -> Void = { _ in },
        onOpenSettings: @escaping () -> Void = {},
        onAddProfile: @escaping () -> Void = {},
        onOpenDevicesSettings: @escaping () -> Void = {},
        onOpenGlobalSearchResult: @escaping (GlobalMessageSearchResult, String) -> Void = { _, _ in }
    ) {
        self.recoveryStatus = recoveryStatus
        self.model = model
        self.historyNotices = historyNotices
        self.selection = selection
        self.chatNotifications = chatNotifications
        self.search = search
        self.globalSearch = globalSearch
        self.attentionModel = attentionModel
        self.deviceLinking = deviceLinking
        self.otherProfileLinkRequests = otherProfileLinkRequests
        self.onReviewOtherProfileLinkRequest = onReviewOtherProfileLinkRequest
        self.onOpenSettings = onOpenSettings
        self.onAddProfile = onAddProfile
        self.onOpenDevicesSettings = onOpenDevicesSettings
        self.onOpenGlobalSearchResult = onOpenGlobalSearchResult
    }

    var body: some View {
        @Bindable var workspace = workspace

        VStack(spacing: 0) {
            // `⇧⌘F` from the composer brings the list and its search in front of the draft, which
            // returns once the search is cleared and put away.
            if workspace.isNewChatComposerVisible, globalSearch?.coversComposer != true {
                switch workspace.composePane {
                case .newChat:
                    NewChatPanelView()
                case .chooseMembers:
                    ChooseMembersPanelView()
                case .nameGroup:
                    NameGroupPanelView(draftPicture: $groupDraftPicture)
                }
            } else {
                let filter = workspace.chatListFilter
                let isShowingArchived = filter == .archived
                let listing = visibleChats(for: filter)
                let visibleChats = listing.chats
                // Message matches sit beside a batch of selected chats too; they are never part of it.
                let messageResults = isSearching ? globalSearch : nil
                let showsMessageSection = messageResults?.hasSectionContent == true
                // With message matches listed, a failed chat search says so in the Chats section
                // rather than in the overlay those matches replace.
                let showsChatSearchFailure =
                    hasSearchText && showsMessageSection && visibleChats.isEmpty && search?.phase == .failed

                if showsSearchField {
                    // Its own full-width row at the top of the sidebar, under the toolbar, as in
                    // Mail and Notes; the toolbar keeps Filter and New Chat beside it.
                    VStack(spacing: 8) {
                        SidebarSearchField(
                            text: $workspace.searchText,
                            hasActiveFilters: hasMessageSearchFilters,
                            isFocused: $isSearchFocused,
                            focusRequest: searchFieldFocusRequest,
                            onFocusRequestHandled: { handled in
                                if searchFieldFocusRequest == handled { searchFieldFocusRequest = nil }
                            },
                            onDismiss: dismissSearch
                        )

                        if let globalSearch {
                            SidebarMessageSearchFilterBar(
                                model: globalSearch,
                                chatOptions: searchFilterChatOptions,
                                senderOptions: searchFilterSenderOptions,
                                isDatePopoverPresented: $isDateFilterPresented
                            )
                            .focused($isFilterBarFocused)
                        }
                    }
                    .padding(.horizontal, MessagesLayout.sidebarListRowInset)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                // Keyboard steps through message matches scroll the reached one into view.
                ScrollViewReader { proxy in
                    let noticeRows = SidebarAccountNoticeRows(
                        deviceLinking: deviceLinking,
                        otherProfileLinkRequests: otherProfileLinkRequests,
                        historyNotices: historyNotices,
                        recoveryStatus: recoveryStatus,
                        // With no chats, the detail pane's empty state says the same thing.
                        showsPostLinkNotice: !visibleChats.isEmpty || model?.presentedRows.isEmpty == false,
                        onReviewOtherProfileLinkRequest: onReviewOtherProfileLinkRequest,
                        onOpenDevicesSettings: onOpenDevicesSettings,
                        onRowHeightChange: { row, height in noticeRowHeights[row] = height }
                    )
                    List(selection: openChatSelection(in: visibleChats)) {
                        noticeRows

                        // An account with no chats at all is told so by the detail pane, which has room
                        // for the invitation to start one and nothing else to say. Repeating it here left
                        // the window holding two notices about the same nothing.
                        if visibleChats.isEmpty, !showsMessageSection,
                            isSearching || filter != .active || model?.hasNoChats != true
                        {
                            let noticesHeight = noticeRows.shownRows.reduce(CGFloat.zero) { height, row in
                                height + (noticeRowHeights[row] ?? 0)
                            }
                            Group {
                                if hasSearchText, search?.phase != .ready, search?.phase != .failed {
                                    ProgressView()
                                        .controlSize(.small)
                                        .allowsHitTesting(false)
                                } else if hasSearchText, search?.phase == .failed {
                                    ChatListSearchFailedState(retry: retryChatSearch)
                                        .padding()
                                } else if hasMessageSearchFilters {
                                    ContentUnavailableView {
                                        Label(
                                            L10n.string("No matching messages", locale: locale),
                                            systemImage: "magnifyingglass"
                                        )
                                    } actions: {
                                        Button(L10n.string("Clear Filters", locale: locale)) {
                                            isDateFilterPresented = false
                                            globalSearch?.clearFilters()
                                        }
                                        .wnSecondaryButtonStyle()
                                        .controlSize(.small)
                                        .accessibilityIdentifier("message.search.empty.clearFilters")
                                    }
                                    .controlSize(.small)
                                } else if isSearching {
                                    // No chats and no messages: the system's own no-results view (M-26).
                                    ContentUnavailableView.search(
                                        text: workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    )
                                    .controlSize(.small)
                                    .allowsHitTesting(false)
                                } else {
                                    ChatListPlaceholder(
                                        hasLoaded: model?.hasLoaded == true, failure: model?.loadFailure,
                                        filter: filter,
                                        allChatsAreInArchive: workspace.activeChats.isEmpty
                                            && !workspace.archivedChats.contains(where: \.belongsToLeft)
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: max(0, listHeight - noticesHeight))
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .selectionDisabled()
                        }

                        // Under a Chats header only while message matches are listed too (M-26).
                        SidebarSearchSection(
                            showsHeader: showsMessageSection && (!visibleChats.isEmpty || showsChatSearchFailure)
                        ) {
                            ChatListRows(
                                chats: visibleChats,
                                archivedIds: listing.archivedIds,
                                // One match style: with a Messages section the chat rows keep their
                                // own previews.
                                showsMessageSnippets: (messageResults == nil || isShowingArchived)
                                    && model?.hasKnownBlockList != false,
                                blockedSenders: model?.blockedAccountIDs ?? [],
                                // Rows always get the selection model, so ⌘-/⇧-click can start a
                                // multi-selection from the list, beside message results too (M-47).
                                rowSelection: selection,
                                chatNotifications: chatNotifications,
                                resolveChat: { [model, nicknames = workspace.activeContactNicknames] id in
                                    visibleChats.first { $0.id == id }
                                        ?? model?.chatItem(groupIdHex: id, nicknames: nicknames)
                                },
                                resolveArchivedIds: hasSearchText
                                    ? { [model, rows = search?.rows ?? []] selectedIds in
                                        model?.archivedGroupIds(in: rows, selectedIds: selectedIds) ?? []
                                    } : nil,
                                menus: rowMenus,
                                titleHighlight: hasSearchText
                                    ? MessageSearchHighlight(query: workspace.searchText) : nil,
                                searchHighlightedChatId: isSearchFocused ? searchHighlightedChatId : nil,
                                // A message result reached from the field owns the one fill.
                                reachedMessageResult: isSearchFocused && messageResults?.selectedResultID != nil
                            ) { chat in
                                if hasSearchText {
                                    search?.setVisibleAnchor(groupIdHex: chat.id)
                                    if chat.id == visibleChats.last?.id { search?.pageForward() }
                                    if chat.id == visibleChats.first?.id { search?.pageBackward() }
                                    return
                                }
                                guard filter == .active else { return }
                                model?.setVisibleWindowAnchor(groupIdHex: chat.id)
                                if chat.id == visibleChats.last?.id {
                                    Task { await model?.pageWindow(.forward) }
                                }
                                if chat.id == visibleChats.first?.id {
                                    Task { await model?.pageWindow(.backward) }
                                }
                            }

                            if hasSearchText, search?.isTruncated == true, search?.hasMoreRows == false {
                                ChatListSearchTruncatedNote()
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8))
                            }

                            if showsChatSearchFailure {
                                ChatListSearchFailedState(retry: retryChatSearch)
                                    .listRowSeparator(.hidden)
                                    .selectionDisabled()
                            }
                        }

                        if showsMessageSection, let messageResults {
                            SidebarMessageResultsSection(
                                model: messageResults,
                                // A result is marked as reached only while the field the arrow keys
                                // reach it from has focus, as the chats' highlight is (M-43).
                                showsReachedResult: isSearchFocused,
                                // "You:" by account, not by a display name others can share (M-43).
                                selfAccountId: workspace.activeAccount?.accountIdHex,
                                chat: { [model, nicknames = workspace.activeContactNicknames] groupId in
                                    model?.chatItem(groupIdHex: groupId, nicknames: nicknames)
                                }
                            ) { result in
                                onOpenGlobalSearchResult(result, messageResults.resultsQuery)
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .preference(key: VisibleSidebarSelectionKey.self, value: selection?.isActive == true)
                    .onCommand(
                        #selector(NSText.selectAll(_:)),
                        perform: selection.flatMap { model in
                            guard model.isActive, model.canToggleAll, !model.isBusy else { return nil }
                            return { model.selectAll() }
                        }
                    )
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        listHeight = $0
                    }
                    .chatRowMenuShortcut {
                        if let selection, selection.isActive {
                            guard !selection.isBusy else { return }
                            // A row with keyboard focus handles its own menu. When the list has
                            // focus, anchor the batch menu on a picked row that is on screen.
                            for chat in visibleChats where selection.isSelected(chat.id) {
                                if rowMenus.show(for: chat.id) { return }
                            }
                        } else if case .chat(let id) = workspace.selection {
                            rowMenus.show(for: id)
                        }
                    }
                    .focused($isChatListFocused)
                    .textSelection(.disabled)
                    // ↑ / ↓ step through the message matches while the search field has focus; Return
                    // opens the one reached. With no matches the keys go on to the field.
                    .sidebarSearchKeyRouting(isActive: isSearchFocused) { key in
                        handleSearchKey(
                            key,
                            chats: isSearching ? visibleChats : [],
                            results: messageResults,
                            proxy: proxy
                        )
                    }
                    .toolbar {
                        // Filter and Search in one glass capsule, then New Chat (in every filter,
                        // Archived included) on its own glass circle, on the column's trailing
                        // edge; Search opens the one search field for chats and messages in its
                        // row under the toolbar (M-10, M-16, M-26). The pill draws its own glass.
                        ToolbarItem(placement: .automatic) {
                            SidebarToolbarPill(
                                isSearchShown: showsSearchField,
                                onSearch: openSearch,
                                onNewChat: {
                                    if globalSearch?.coversComposer == true, workspace.isNewChatComposerVisible {
                                        // The draft is already open behind the search: go back to
                                        // it rather than starting a new one over it.
                                        SidebarGlobalSearchViewModel.uncoverComposer(
                                            in: workspace, globalSearch: globalSearch)
                                    } else {
                                        workspace.showNewChat()
                                    }
                                }
                            ) {
                                ChatListFilterMenu()
                            }
                        }
                        .sharedBackgroundVisibilityIfAvailable(.hidden)
                    }
                    .accessibilityIdentifier(isShowingArchived ? "chat.archived.list" : "chat.list")
                    // One foot over the list, which scrolls on under it behind the soft edge: the
                    // profile switcher, opening upward over the list (M-41). A multi-selection is
                    // acted on from a selected row's context menu, so the foot never changes (M-47).
                    .sidebarFootBar {
                        SidebarProfileSwitcherView(
                            signedInAccounts: workspace.signedInAccounts,
                            activeAccount: workspace.activeAccount,
                            isAccountMutationInProgress: workspace.isAccountMutationInProgress,
                            attentionModel: attentionModel,
                            onSelectAccount: { workspace.selectAccount($0) },
                            onAddProfile: onAddProfile,
                            onOpenSettings: onOpenSettings
                        )
                    }
                    .onChange(of: workspace.searchText) { _, _ in
                        searchHighlightedChatId = nil
                        // MDK's search (`ChatListSearchViewModel`) decides which chats match and owns
                        // the progress shown in the list. This legacy search only supplies each
                        // row's message snippet (`sidebarMessageSearchResult(for:)`), so it shows no
                        // spinner of its own; a second one would duplicate the list's. Where the
                        // Messages section lists matches the rows show no snippet, so it doesn't run:
                        // one history read per query.
                        if globalSearch == nil {
                            workspace.scheduleSidebarMessageSearch()
                        }
                        syncMessageSearch()
                    }
                    .onChange(
                        of: isShowingArchived && hasSearchText && messageResults != nil
                            ? archivedSnippetQuery(for: visibleChats)
                            : nil,
                        initial: true
                    ) { previous, current in
                        if let current {
                            workspace.scheduleSidebarMessageSearch(
                                scopes: current.chats, blockedSenders: current.blockedSenders)
                        } else if previous != nil {
                            workspace.invalidateSidebarMessageSearch(clearQuery: false)
                        }
                    }
                    .onDisappear {
                        if isShowingArchived && messageResults != nil {
                            workspace.invalidateSidebarMessageSearch(clearQuery: false)
                        }
                    }
                    .onAppear { syncMessageSearch() }
                    .onChange(
                        of: ChatListSearchKey(
                            text: workspace.searchText,
                            view: filter.chatListView,
                            condition: filter.chatListCondition
                        ),
                        initial: true
                    ) { _, key in
                        search?.search(key.text, view: key.view, condition: key.condition)
                    }
                    .onChange(
                        of: ChatListSelectionScope(
                            query: hasSearchText
                                ? search?.matchesQuery ?? filter.unfilteredQuery
                                : filter.unfilteredQuery,
                            // Every tab reads Select All's universe from MDK. The inbox and search
                            // results are bounded windows, and the other tabs are drawn by host
                            // predicates that do not match MDK's views (MDK files a chat that is both
                            // archived and left under Left only; the Archived tab lists it too). The
                            // batch revalidates against MDK's view, so counting the host's rows would
                            // promise chats it then silently drops.
                            isWindowed: true,
                            visibleIds: visibleChats.map(\.id)
                        ),
                        initial: true
                    ) { _, scope in
                        selection?.updateVisibleChats(
                            scope.visibleIds, query: scope.query, isWindowed: scope.isWindowed)
                    }
                }

            }
        }
        .focusedSceneValue(
            \.sidebarSearchFocus,
            SidebarSearchFocus {
                // The same action as `⇧⌘F`, so over the composer the field is on screen before it
                // takes focus.
                if let globalSearch {
                    SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: globalSearch)
                } else {
                    openSearch()
                }
            }
        )
        .onChange(of: SidebarSearchFocusRequest(model: globalSearch, request: globalSearch?.focusRequest)) {
            old, new in
            // Only a request the same model issued: a new account's model starts with none.
            guard new.request != nil, new.model == old.model else { return }
            // The request may have just brought the list in front of the composer; focus the field
            // once the search it belongs to is on screen, the field's row open. The request reaches
            // AppKit too, so a field already showing a query takes the caret back.
            openSearch()
        }
        .onChange(of: workspace.activeAccountId) {
            isDateFilterPresented = false
            collapseSearchField()
        }
        .onChange(of: isSearchFocused) { _, focused in
            globalSearch?.isFieldFocused = focused
            guard !focused else {
                emptyCollapseTask?.cancel()
                emptyCollapseTask = nil
                return
            }
            // Both keyboard highlights are transient: neither outlives the field's focus, so a
            // reached message can't stay filled beside the open chat's fill.
            searchHighlightedChatId = nil
            globalSearch?.selectedResultID = nil
            scheduleEmptySearchCollapseCheck()
        }
        .onChange(of: isFilterBarFocused) { _, focused in
            if focused {
                emptyCollapseTask?.cancel()
                emptyCollapseTask = nil
            } else {
                scheduleEmptySearchCollapseCheck()
            }
        }
        .onChange(of: isDateFilterPresented) { _, presented in
            if presented {
                emptyCollapseTask?.cancel()
                emptyCollapseTask = nil
            } else {
                scheduleEmptySearchCollapseCheck()
            }
        }
        .onChange(of: globalSearch?.filters) { _, _ in
            searchHighlightedChatId = nil
            syncMessageSearch()
        }
        .animation(reduceMotion ? .none : .smooth(duration: 0.18), value: selection?.isActive == true)
        .onChange(of: showsSelectableList) { _, shows in
            // Selection belongs to the list on screen: the composer replacing it ends selection mode
            // rather than leaving it armed out of sight.
            if !shows {
                selection?.end()
                // Uncovering a draft clears search. Opening New Chat normally keeps the query
                // and its field for when the reader comes back.
                if workspace.isNewChatComposerVisible, !isSearching {
                    workspace.searchText = ""
                    collapseSearchField()
                }
            }
        }
        // Hiding the chat list unmounts this drawer, so the `onChange` above never sees it go.
        // Selection would stay armed with no Done button on screen, and the conversation toolbar
        // leaves Escape to that missing button.
        .onDisappear {
            emptyCollapseTask?.cancel()
            emptyCollapseTask = nil
            isDateFilterPresented = false
            selection?.end()
            // Stop the message search too. The query stays in the field, and the list's `onAppear`
            // resumes it on the way back.
            globalSearch?.isFieldFocused = false
            globalSearch?.dismiss()
        }
        .onChange(of: workspace.isNewChatComposerVisible) { _, isVisible in
            if isVisible {
                globalSearch?.dismiss()
            } else {
                groupDraftPicture = GroupDraftPicture()
                // A chat or result opened from the search closed the composer it covered.
                globalSearch?.releaseComposerCover()
                syncMessageSearch()
            }
        }
        // A profile link edits the draft the search covers: bring the draft back into view.
        .onChange(of: workspace.newChatQuery) { _, _ in
            SidebarGlobalSearchViewModel.uncoverComposer(in: workspace, globalSearch: globalSearch)
        }
        .onChange(of: workspace.newChatRecipients) { _, _ in
            SidebarGlobalSearchViewModel.uncoverComposer(in: workspace, globalSearch: globalSearch)
        }
        .onChange(of: workspace.composePane) { _, pane in
            if pane == .newChat {
                groupDraftPicture = GroupDraftPicture()
            } else {
                groupDraftPicture.clearPickError()
            }
        }
        .modifier(ChatListSelectionDialogs(model: selection))
    }

    /// Whether the search field's row is under the toolbar: opened, holding a query, or filtered.
    private var showsSearchField: Bool {
        isSearchExpanded || isSearchFocused || isFilterBarFocused || isDateFilterPresented || isSearching
    }

    /// The search field's row coming in and going, with the toolbar capsule's loupe.
    private var searchFieldAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.25)
    }

    /// The toolbar's Search: opens the field's row. The field takes focus itself once it is on
    /// screen, through its first-responder bridge; focusing it from here would land before the field
    /// exists and leave the caret elsewhere.
    private func openSearch() {
        emptyCollapseTask?.cancel()
        emptyCollapseTask = nil
        withAnimation(searchFieldAnimation) { isSearchExpanded = true }
        searchFieldFocusRequest = UUID()
    }

    /// Escape or the field's close button: clears the search and any filters, puts the field away
    /// and gives the keyboard back to the chat list.
    private func dismissSearch() {
        emptyCollapseTask?.cancel()
        emptyCollapseTask = nil
        isDateFilterPresented = false
        globalSearch?.dismiss()
        workspace.searchText = ""
        collapseSearchField()
        isChatListFocused = true
    }

    private func collapseSearchField() {
        emptyCollapseTask?.cancel()
        emptyCollapseTask = nil
        withAnimation(searchFieldAnimation) { isSearchExpanded = false }
        isSearchFocused = false
        isFilterBarFocused = false
        searchFieldFocusRequest = nil
    }

    /// Defers collapsing an empty search row by one main-actor turn so clicking a filter control
    /// (such as Date's popover button) or tabbing into the filter bar is not cut off by the text
    /// field resigning first responder first.
    private func scheduleEmptySearchCollapseCheck() {
        emptyCollapseTask?.cancel()
        emptyCollapseTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            emptyCollapseTask = nil
            guard !isSearchFocused, !isFilterBarFocused, !isDateFilterPresented else { return }
            syncMessageSearch(searchLostFocus: true)
            if !isSearching {
                workspace.searchText = ""
                withAnimation(searchFieldAnimation) { isSearchExpanded = false }
            }
        }
    }

    /// Keeps the Messages section on the sidebar's query and active filters. An empty query with no
    /// active filters puts message search away, except while `⇧⌘F` holds the search open over the
    /// composer: that lasts until the field loses focus empty.
    private func syncMessageSearch(searchLostFocus: Bool = false) {
        guard let globalSearch else { return }
        let query = workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty || globalSearch.hasActiveFilters {
            // The composer owns the sidebar unless `⇧⌘F` brought the search in front of it.
            guard !workspace.isNewChatComposerVisible || globalSearch.coversComposer else { return }
            if !globalSearch.isActive {
                globalSearch.activate(initialQuery: query)
            } else if globalSearch.query != query {
                globalSearch.query = query
            }
        } else if globalSearch.isActive {
            if globalSearch.coversComposer, !searchLostFocus {
                globalSearch.query = ""
            } else if !isDateFilterPresented {
                globalSearch.dismiss()
            }
        }
    }

    private var searchFilterChatOptions: [MessageSearchChatOption] {
        SidebarMessageSearchFilterOptions.chatOptions(from: workspace.activeChats)
    }

    private var searchFilterSenderOptions: [MessageSearchSenderOption] {
        SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: workspace.activeAccount?.accountIdHex,
            localDisplayName: workspace.activeAccount?.displayName ?? "",
            chats: workspace.activeChats,
            filteredGroupIdHex: globalSearch?.filters.normalizedGroupIdHex,
            selectedChatMembers: globalSearch?.selectedChatSenderOptions ?? [],
            cachedGroupMembers: workspace.groupMemberDetailsCache,
            results: globalSearch?.visibleResults ?? [],
            nicknames: workspace.activeContactNicknames,
            blockedSenders: model?.blockedAccountIDs ?? [],
            hasKnownBlockList: model?.hasKnownBlockList ?? true
        )
    }

    /// ↑ / ↓ / Return from the focused search field: one route through the results in the order
    /// they are listed, matching chats first and then message matches, scrolling the reached one
    /// into view. Reaching a result only marks it; Return opens it. The chat list's own selection
    /// is not touched.
    private func handleSearchKey(
        _ key: SidebarSearchKey,
        chats: [ChatItem],
        results: SidebarGlobalSearchViewModel?,
        proxy: ScrollViewProxy
    ) -> Bool {
        let messageResultsShown = results?.showsResults == true
        let reachedMessage = results?.selectedResultID != nil
        let chatIndex = searchHighlightedChatId.flatMap { id in chats.firstIndex { $0.id == id } }

        func reach(chat id: String) {
            searchHighlightedChatId = id
            results?.selectedResultID = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) }
        }
        func reachMessage(down: Bool) -> Bool {
            guard let results, results.moveSelection(down: down), let id = results.selectedResultID else {
                return false
            }
            searchHighlightedChatId = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(id) }
            return true
        }

        switch key {
        case .down:
            if reachedMessage { return reachMessage(down: true) }
            if let chatIndex {
                if chatIndex + 1 < chats.count {
                    reach(chat: chats[chatIndex + 1].id)
                    return true
                }
                return messageResultsShown ? reachMessage(down: true) : true
            }
            if let first = chats.first {
                reach(chat: first.id)
                return true
            }
            return messageResultsShown ? reachMessage(down: true) : false
        case .up:
            if reachedMessage, let results {
                // From the first message match, up goes back to the last matching chat, or to the
                // field with nothing reached when no chat matched.
                if results.visibleResults.first?.id == results.selectedResultID {
                    if let last = chats.last {
                        reach(chat: last.id)
                    } else {
                        results.selectedResultID = nil
                    }
                    return true
                }
                return reachMessage(down: false)
            }
            if let chatIndex {
                if chatIndex > 0 {
                    reach(chat: chats[chatIndex - 1].id)
                } else {
                    // Above the first result: back to the field with nothing reached.
                    searchHighlightedChatId = nil
                }
                return true
            }
            return false
        case .enter:
            if let chatIndex {
                guard selection?.isBusy != true else { return true }
                selection?.end()
                workspace.selectChat(chats[chatIndex])
                searchHighlightedChatId = nil
                return true
            }
            guard let results, let result = results.selectedResult() else { return false }
            results.selectedResultID = nil
            onOpenGlobalSearchResult(result, results.resultsQuery)
            return true
        }
    }

    private func archivedSnippetQuery(for chats: [ChatItem]) -> ArchivedSnippetQuery? {
        guard model?.hasKnownBlockList != false, let accountID = workspace.activeAccountId else { return nil }
        let scopes = chats.map { chat in
            GlobalMessageSearchScope(
                groupId: chat.id, title: chat.title,
                hiddenMessageIDs: workspace.hiddenMessageIds(accountId: accountID, groupIdHex: chat.id))
        }
        return ArchivedSnippetQuery(
            text: workspace.searchText, blockedSenders: model?.blockedAccountIDs ?? [], chats: scopes)
    }

    private func retryChatSearch() {
        // The search key has not changed, so `.onChange` will not rerun it; a failed search reruns
        // the same text when asked again.
        let filter = workspace.chatListFilter
        search?.search(workspace.searchText, view: filter.chatListView, condition: filter.chatListCondition)
    }

    private var showsSelectableList: Bool {
        !workspace.isNewChatComposerVisible || globalSearch?.coversComposer == true
    }

    private func openChatSelection(in visibleChats: [ChatItem]) -> Binding<String?> {
        Binding(
            get: {
                // Picked rows own the selection while the detail pane keeps its open chat.
                guard selection?.isActive != true else { return nil }
                if case .chat(let id) = workspace.selection { return id }
                return nil
            },
            set: { newId in
                let currentOpenId: String? =
                    if case .chat(let id) = workspace.selection { id } else { nil }
                guard
                    ChatListRowClickPolicy.shouldApplyNativeListSelection(
                        newId: newId,
                        currentOpenChatId: currentOpenId,
                        isBatchSelectionActive: selection?.isActive == true,
                        modifiers: NSEvent.modifierFlags
                    ),
                    let newId,
                    let chat = visibleChats.first(where: { $0.id == newId })
                else { return }
                workspace.selectChat(chat)
            }
        )
    }
}

/// Which model asked for sidebar search focus, and its latest request.
private struct SidebarSearchFocusRequest: Equatable {
    let model: ObjectIdentifier?
    let request: UUID?

    init(model: SidebarGlobalSearchViewModel?, request: UUID?) {
        self.model = model.map(ObjectIdentifier.init)
        self.request = request
    }
}

extension MessagesLayout {
    /// A sidebar section header's leading inset, so "Chats" and "Messages" start on the avatars'
    /// leading edge: a row's fill edge (`sidebarListRowInset`) plus its padding inside the fill,
    /// less where the sidebar List draws a header on its own (`listHeaderLeading`). Derived rather
    /// than fixed, so the headers follow the avatars wherever the rows' geometry puts them.
    static let sidebarSectionHeaderInset: CGFloat =
        sidebarListRowInset + chatRowSelectionPadding - listHeaderLeading
    /// Where the sidebar List draws a section header's text with no padding of its own: 14 pt from
    /// the column edge, its 16 pt row inset less 2 (measured in the 300 pt column).
    private static let listHeaderLeading: CGFloat = 14
}

extension View {
    /// The sidebar search's "Chats" and "Messages" headers: larger than the sidebar's default
    /// section title so they read at a glance, semibold secondary text, and on the avatars' leading
    /// edge rather than the list's edge (M-43).
    func sidebarSearchSectionHeaderStyle() -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, MessagesLayout.sidebarSectionHeaderInset)
    }
}

/// Shows the Chats heading when chat and message matches share the list.
private struct SidebarSearchSection<Content: View>: View {
    let showsHeader: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if showsHeader {
            Section {
                content
            } header: {
                Text("Chats")
                    .sidebarSearchSectionHeaderStyle()
            }
        } else {
            content
        }
    }
}

#Preview("SidebarSearchSection") {
    List {
        SidebarSearchSection(showsHeader: true) {
            Text(verbatim: "River Loop")
            Text(verbatim: "Book Club")
        }
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 200)
}

extension ChatListDrawerView {
    private var hasSearchText: Bool {
        !workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasMessageSearchFilters: Bool {
        globalSearch?.hasActiveFilters == true
    }

    private var isSearching: Bool {
        hasSearchText || hasMessageSearchFilters
    }

    /// The drawer's rows, and which of them are archived. `ChatItem` carries no archive flag, and
    /// the drawer's filter is not one either: the Left drawer lists archived chats beside active
    /// ones, and an archived row there must offer Unarchive rather than Pin — mdk refuses to pin
    /// an archived chat.
    fileprivate func visibleChats(for filter: ChatListFilter) -> (chats: [ChatItem], archivedIds: Set<String>) {
        if hasSearchText {
            // MDK matched these (`ChatListSearchViewModel`); until it answers nothing is shown.
            let rows = search?.rows ?? []
            let filteredGroupId = globalSearch?.filters.normalizedGroupIdHex
            let matchingRows = filteredGroupId.map { id in rows.filter { $0.row.groupIdHex == id } } ?? rows
            let chats =
                model?.chatItems(
                    for: matchingRows,
                    nicknames: workspace.activeContactNicknames,
                    mentionNames: workspace.cachedMentionNames(groupIdHex:)
                ) ?? []
            return (chats, Set(matchingRows.filter(\.row.archived).map(\.row.groupIdHex)))
        }
        if hasMessageSearchFilters {
            return ([], [])
        }
        let chats: [ChatItem]
        if let model {
            // Reads only the rows this tab shows. Every message also replaces the whole list, which
            // must not redraw an inbox that shows its own window of it.
            let nicknames = workspace.activeContactNicknames
            let mentionNames = workspace.cachedMentionNames(groupIdHex:)
            chats =
                filter == .invites
                ? model.pendingInvites(nicknames: nicknames, mentionNames: mentionNames)
                : model.chats(view: filter.chatListView, nicknames: nicknames, mentionNames: mentionNames)
        } else {
            switch filter {
            case .active: chats = workspace.activeChats.filter { !$0.belongsToLeft }
            case .unread: chats = workspace.activeChats.filter { $0.hasUnread && !$0.belongsToLeft }
            case .invites: chats = workspace.activeChats.filter { $0.pendingConfirmation && !$0.belongsToLeft }
            // A chat that is archived and left is filed under Left only, as in MDK's views.
            case .archived: chats = workspace.archivedChats.filter { !$0.belongsToLeft }
            case .left: chats = (workspace.activeChats + workspace.archivedChats).filter(\.belongsToLeft)
            }
        }
        let archivedIds: Set<String>
        switch filter {
        case .archived, .left:
            archivedIds = model?.archivedGroupIds ?? Set(workspace.archivedChats.map(\.id))
        case .active, .unread, .invites:
            archivedIds = []
        }
        return (chats, archivedIds)
    }
}

/// The five chat-list filters (Chats, Unread, Invites, Archived, Left Chats; N08, C07, #1037) as a
/// native pull-down. SwiftUI's `Menu` in the toolbar pill opened over the pill (as a pop-up aligning
/// its checked item with the glyph, and still from the glyph's middle as a pull-down), covering New
/// Chat and Search. A plain button pops an AppKit `NSMenu` whose top-left sits just below the pill's
/// bottom edge, at the pill's leading edge. Each item carries its monochrome template symbol, as on
/// iOS, and the one in use its checkmark. A filter other than Chats turns the control itself into an
/// ink capsule naming it, as iOS does; choosing Chats in the menu goes back to all chats (M-83).
struct ChatListFilterMenu: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @State private var anchor = ChatListFilterMenuAnchor()
    @Environment(\.sidebarToolbarMorphHost) private var morphHost
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var morph = ChatListFilterMorphPresenter()

    var body: some View {
        Button {
            // In the toolbar pill on macOS 26 and later the capsule's glass grows into the menu
            // (M-106); anywhere else the native pull-down drops from the control.
            if let morphHost,
                morph.open(
                    host: morphHost,
                    selection: workspace.chatListFilter,
                    locale: locale,
                    reduceMotion: reduceMotion,
                    onSelect: { workspace.chatListFilter = $0 }
                )
            {
                return
            }
            anchor.popUp(current: workspace.chatListFilter, locale: locale) { workspace.chatListFilter = $0 }
        } label: {
            // The pill's glyph cell or the ink capsule, so the anchor below has the control's frame
            // to position from.
            ChatListFilterLabel(filter: workspace.chatListFilter)
        }
        // The same plain button as New Chat and Search, so the three glyphs share one size and
        // weight (a borderless menu button ignored the pill's image scale).
        .buttonStyle(.plain)
        .background(ChatListFilterMenuAnchorView(anchor: anchor))
        .help(L10n.string("Filter chats", locale: locale))
        .accessibilityLabel(L10n.string("Filter chats", locale: locale))
        .accessibilityValue(workspace.chatListFilter.title(locale: locale))
        .onDisappear { morph.dismissImmediately() }
        .accessibilityIdentifier("chat.list.filter")
    }
}

/// Holds the AppKit view the filter menu is positioned from, and builds and runs the menu.
@MainActor
private final class ChatListFilterMenuAnchor {
    weak var view: NSView?

    /// How far the pill reaches past the glyph's cell: its 36 pt height around the 28 pt cell.
    private static var pillOverhang: CGFloat {
        (MessagesLayout.sidebarToolbarPillHeight - MessagesLayout.circleControlSize) / 2
    }
    /// The pill's leading padding before the filter glyph (`SidebarToolbarPillButtons`).
    private static let pillLeadingPadding: CGFloat = 8
    /// The gap between the pill's bottom edge and the menu, as a toolbar pull-down leaves.
    private static let gap: CGFloat = 4

    func popUp(current: ChatListFilter, locale: Locale, onSelect: @escaping (ChatListFilter) -> Void) {
        guard let view else { return }
        let target = ChatListFilterMenuTarget(onSelect: onSelect)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for filter in ChatListFilter.allCases {
            let item = NSMenuItem(
                title: filter.title(locale: locale),
                action: #selector(ChatListFilterMenuTarget.choose(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = filter.rawValue
            // System symbols are template images: the menu draws them monochrome, in its own ink.
            item.image = NSImage(systemSymbolName: filter.systemImage, accessibilityDescription: nil)
            // macOS 27 hides menu item images unless an item asks for them (M-105: every row keeps
            // its iOS symbol).
            #if compiler(>=6.4)
                if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            #endif
            item.state = filter == current ? .on : .off
            menu.addItem(item)
            // Chats, Unread and Invites narrow the main list; Archived and Left Chats are buckets
            // of their own, so a separator keeps the two kinds apart.
            if filter == .invites { menu.addItem(.separator()) }
        }
        // Top-left of the menu, in the anchor view's own coordinates: below the pill's bottom edge,
        // at its leading edge.
        let location = NSPoint(
            x: view.bounds.minX - Self.pillLeadingPadding,
            y: view.isFlipped
                ? view.bounds.maxY + Self.pillOverhang + Self.gap
                : view.bounds.minY - Self.pillOverhang - Self.gap
        )
        // Tracking is synchronous, so `target` stays alive for the whole menu.
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: location, in: view)
        }
    }
}

/// The menu items' target: hands the chosen filter back to SwiftUI.
@MainActor
private final class ChatListFilterMenuTarget: NSObject {
    let onSelect: (ChatListFilter) -> Void

    init(onSelect: @escaping (ChatListFilter) -> Void) {
        self.onSelect = onSelect
    }

    @objc func choose(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let filter = ChatListFilter(rawValue: raw) else {
            return
        }
        onSelect(filter)
    }
}

/// The filter control's face. On Chats, the unframed template glyph in the pill's 28 pt cell (M-20).
/// On any other filter, an inverted capsule (ink fill, background-coloured glyph and name) the same
/// height as the cell, like the iOS chat list's filter: the filter in use is named on the control
/// that changes it, so no row above the list is needed.
struct ChatListFilterLabel: View {
    let filter: ChatListFilter

    @Environment(\.locale) private var locale

    var body: some View {
        if filter == .active {
            Label(L10n.string("Filter chats", locale: locale), systemImage: "line.3.horizontal.decrease")
                .labelStyle(.iconOnly)
                .frame(width: MessagesLayout.circleControlSize, height: MessagesLayout.circleControlSize)
                .contentShape(Rectangle())
        } else {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                    .imageScale(.medium)
                    .accessibilityHidden(true)
                Text(filter.title(locale: locale))
                    .lineLimit(1)
            }
            // Keep room for the other toolbar controls in the fixed-width sidebar. The menu
            // still shows each filter’s full localized name.
            .font(.callout)
            .foregroundStyle(WNColor.fillContentPrimary)
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(maxWidth: MessagesLayout.chatListColumnWidth / 3)
            .fixedSize()
            .frame(height: MessagesLayout.circleControlSize)
            .background(WNColor.fillPrimary, in: Capsule())
            .contentShape(Capsule())
        }
    }
}

#Preview("Filter control") {
    HStack(spacing: 8) {
        ForEach(ChatListFilter.allCases, id: \.self) { filter in
            ChatListFilterLabel(filter: filter)
        }
    }
    .padding()
}

/// A zero-content view behind the filter button, so the menu can be positioned from its frame.
private struct ChatListFilterMenuAnchorView: NSViewRepresentable {
    let anchor: ChatListFilterMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

extension View {
    /// The sidebar's foot: the profile switcher, or the batch bar in its place. The list runs on under
    /// it and fades out just above it, so rows never meet the foot at a hard line.
    fileprivate func sidebarFootBar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        modifier(SidebarFootModifier(foot: content()))
    }
}

/// Hosts the foot over the bottom of the list. A clear safe-area inset of the foot's resting height
/// lets the last row scroll clear of it; the rows fade out over the band just above the foot
/// (`sidebarRowFade`), so nothing is cut by a line. The system's own bottom edge effect is turned off
/// on macOS 26, where it drew a hairline across the column above the switcher.
private struct SidebarFootModifier<Foot: View>: ViewModifier {
    let foot: Foot
    /// The foot's resting height. The switcher's panel is drawn over the list, not in its layout, so
    /// opening it does not move the list.
    @State private var footHeight: CGFloat = 0
    /// While the switcher's panel is open, how much of the column it covers, measured up from the
    /// foot's bottom edge (published by the switcher as `SidebarFootPanelHeightKey`; 0 when closed).
    /// The rows fade out above the panel as they do above the resting bar.
    @State private var panelHeight: CGFloat = 0
    /// How far above the foot the rows fade out.
    private let fadeHeight: CGFloat = 24

    func body(content: Content) -> some View {
        // Rows are fully gone across the whole foot, the glass's transparent margins included, and
        // fade over the band just above it, so nothing shows inside the bar's top edge.
        let covered = max(footHeight, panelHeight)
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Past the fade too, so the last row comes to rest fully clear of it.
                Color.clear.frame(height: footHeight + fadeHeight)
            }
            .sidebarBottomEdgeEffectHiddenIfAvailable()
            // On the rows only, so the system's top edge effect under the toolbar keeps its blur.
            .sidebarRowFade(fadeHeight: fadeHeight, coveredHeight: covered)
            .overlay(alignment: .bottom) {
                foot.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footHeight = $0 }
            }
            .onPreferenceChange(SidebarFootPanelHeightKey.self) { panelHeight = $0 }
    }
}

extension View {
    @ViewBuilder
    fileprivate func sidebarBottomEdgeEffectHiddenIfAvailable() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .bottom)
        } else {
            self
        }
    }
}

/// The account's notices as the list's first rows: device warnings, history notices, the
/// catching-up line and the post-link chats notice. Each view keeps its own inset; the rows add
/// none and draw no fill or separator.
private struct SidebarAccountNoticeRows: View {
    let deviceLinking: DeviceLinkingViewModel?
    var otherProfileLinkRequests: [ProfileLinkRequestsMonitor.Request] = []
    let historyNotices: HistoryNoticesViewModel?
    let recoveryStatus: AccountRecoveryStatusViewModel?
    let showsPostLinkNotice: Bool
    var onReviewOtherProfileLinkRequest: (ProfileLinkRequestsMonitor.Request) -> Void = { _ in }
    let onOpenDevicesSettings: () -> Void
    /// Updates the measured height of a notice that has been laid out.
    var onRowHeightChange: (SidebarNoticeRow, CGFloat) -> Void = { _, _ in }

    var body: some View {
        // Each notice is a row only while it has something to say: a row whose notice draws
        // nothing still takes the list's minimum row height, which left a blank band above the
        // chats with no notices showing.
        Group {
            if let deviceLinking, AccountDeviceWarningsBanner.hasWarnings(deviceLinking) {
                AccountDeviceWarningsBanner(model: deviceLinking, onOpenDevicesSettings: onOpenDevicesSettings)
                    .padding(.bottom, bottomMargin(for: .deviceWarnings))
                    .modifier(SidebarNoticeRowHeightReader(row: .deviceWarnings, onChange: onRowHeightChange))
            }
            if DeviceLinkSidebarNoticesView.hasNotices(
                model: deviceLinking,
                otherProfileRequests: otherProfileLinkRequests
            ) {
                DeviceLinkSidebarNoticesView(
                    model: deviceLinking,
                    otherProfileRequests: otherProfileLinkRequests,
                    onReviewOtherProfile: onReviewOtherProfileLinkRequest,
                    onOpenDevicesSettings: onOpenDevicesSettings
                )
                .padding(.bottom, bottomMargin(for: .deviceLinkNotices))
                .modifier(SidebarNoticeRowHeightReader(row: .deviceLinkNotices, onChange: onRowHeightChange))
            }
            if let historyNotices, !historyNotices.accountNotices.isEmpty {
                AccountHistoryNoticesView(model: historyNotices)
                    .padding(.bottom, bottomMargin(for: .historyNotices))
                    .modifier(SidebarNoticeRowHeightReader(row: .historyNotices, onChange: onRowHeightChange))
            }
            if let recoveryStatus, recoveryStatus.isCatchingUp {
                AccountCatchingUpRow(model: recoveryStatus)
                    .modifier(SidebarNoticeRowHeightReader(row: .catchingUp, onChange: onRowHeightChange))
            }
            if showsPostLinkNotice, let deviceLinking, deviceLinking.showsPostLinkChatsNotice {
                PostLinkChatsNoticeBanner(model: deviceLinking, onOpenDevicesSettings: onOpenDevicesSettings)
                    .padding(.bottom, bottomMargin(for: .postLinkChats))
                    .modifier(SidebarNoticeRowHeightReader(row: .postLinkChats, onChange: onRowHeightChange))
            }
        }
        // The callouts are filled boxes inside the rows' margins and wrap in full; history notices
        // dismiss from the × in their corner.
        .environment(\.wnCalloutPlacement, .sidebarRow)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
    }

    /// Below the last callout, on top of its own margin, so the first chat row sits as far under
    /// the notices as the notices sit under the toolbar's glass (board round 2026-12-03d). The
    /// "Catching up" row is a row rather than a callout and keeps the list's own spacing.
    static let lastCalloutBottomMargin: CGFloat = 8

    var shownRows: [SidebarNoticeRow] {
        var rows: [SidebarNoticeRow] = []
        if let deviceLinking, AccountDeviceWarningsBanner.hasWarnings(deviceLinking) { rows.append(.deviceWarnings) }
        if DeviceLinkSidebarNoticesView.hasNotices(
            model: deviceLinking,
            otherProfileRequests: otherProfileLinkRequests
        ) {
            rows.append(.deviceLinkNotices)
        }
        if let historyNotices, !historyNotices.accountNotices.isEmpty { rows.append(.historyNotices) }
        if let recoveryStatus, recoveryStatus.isCatchingUp { rows.append(.catchingUp) }
        if showsPostLinkNotice, let deviceLinking, deviceLinking.showsPostLinkChatsNotice {
            rows.append(.postLinkChats)
        }
        return rows
    }

    private func bottomMargin(for row: SidebarNoticeRow) -> CGFloat {
        shownRows.last == row ? Self.lastCalloutBottomMargin : 0
    }
}

/// The sidebar's account notice rows, in list order.
private enum SidebarNoticeRow: Hashable {
    case deviceWarnings
    case deviceLinkNotices
    case historyNotices
    case catchingUp
    case postLinkChats
}

/// Measures a notice row when it is laid out, including its margins.
private struct SidebarNoticeRowHeightReader: ViewModifier {
    let row: SidebarNoticeRow
    let onChange: (SidebarNoticeRow, CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                onChange(row, height)
            }
    }
}

#Preview("SidebarAccountNoticeRows") {
    List {
        SidebarAccountNoticeRows(
            deviceLinking: nil,
            historyNotices: .preview(notices: [
                HistoryNoticeFfi(noticeId: "a", cause: .deliveryLoss, groupIdHex: nil, parkedAtMs: nil)
            ]),
            recoveryStatus: .preview(inboxCatchingUp: true),
            showsPostLinkNotice: false,
            onOpenDevicesSettings: {}
        )
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 360)
}

/// What the list says in place of rows when nobody is searching it: why it could not be read, that it
/// is being read, or that the filter in use holds nothing.
private struct ChatListPlaceholder: View {
    @Environment(\.locale) private var locale
    let hasLoaded: Bool
    /// There is no button to try again: the list is read again and again until it can be.
    var failure: String? = nil
    let filter: ChatListFilter
    var allChatsAreInArchive = false

    var body: some View {
        if let failure {
            WNEmptyStateView(
                title: L10n.string("Couldn't load chats", locale: locale),
                description: failure,
                systemImage: "exclamationmark.triangle"
            )
            .padding()
        } else if !hasLoaded {
            ProgressView()
                .controlSize(.small)
        } else {
            switch filter {
            case .archived: ArchivedEmptyDrawerState()
            case .unread: UnreadEmptyDrawerState()
            case .invites: InvitesEmptyDrawerState()
            case .left: LeftEmptyDrawerState()
            // Everything is archived or left. The detail pane says "No Chat Selected" then, so this is
            // the only place that fact can be stated.
            case .active: EmptyDrawerState(allChatsAreInArchive: allChatsAreInArchive)
            }
        }
    }
}

#Preview("Chat list couldn't load") {
    ChatListPlaceholder(
        hasLoaded: false, failure: "This device is out of storage. Free up some space and try again.",
        filter: .active
    )
    .frame(width: 320, height: 240)
}

#Preview("Chat list loading") {
    ChatListPlaceholder(hasLoaded: false, filter: .active)
        .frame(width: 320, height: 240)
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

private struct ArchivedEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No Archived Chats", locale: locale),
            description: L10n.string("Chats you archive will appear here.", locale: locale),
            systemImage: "archivebox"
        )
        .padding()
    }
}

private struct InvitesEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No Pending Invites", locale: locale),
            description: L10n.string("Invitations to new chats will appear here.", locale: locale),
            systemImage: "envelope"
        )
        .padding()
    }
}

#Preview("No pending invites") {
    InvitesEmptyDrawerState()
        .frame(width: 320, height: 240)
}

private struct UnreadEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No Unread Chats", locale: locale),
            description: L10n.string("You’re all caught up.", locale: locale),
            systemImage: "message.badge"
        )
        .padding()
    }
}

private struct LeftEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No Left Chats", locale: locale),
            description: L10n.string("Chats you leave or are removed from will appear here.", locale: locale),
            systemImage: "rectangle.portrait.and.arrow.right"
        )
        .padding()
    }
}

/// The list's rows, given rows the drawer has already prepared. The open chat is read here rather
/// than in the drawer, so moving the selection (an arrow key, a click) redraws only these rows'
/// selection instead of rebuilding the drawer's filtered row list.
private struct ChatListRows: View {
    @Environment(WorkspaceState.self) private var workspace
    let chats: [ChatItem]
    let archivedIds: Set<String>
    /// Whether a search shows each chat's matching message in place of its last one.
    var showsMessageSnippets = true
    var blockedSenders: Set<String> = []
    /// The multi-selection rows add to and act on.
    let rowSelection: ChatListSelectionViewModel?
    var chatNotifications: ChatNotificationSettingsController? = nil
    /// A selected id's row, including chats outside the loaded window, for the selection's menu.
    var resolveChat: ((String) -> ChatItem?)?
    var resolveArchivedIds: ((Set<String>) -> Set<String>)?
    let menus: ChatRowMenus
    /// While searching, the query marked in each chat's name.
    var titleHighlight: MessageSearchHighlight?
    /// The chat result the arrow keys reached from the search field.
    var searchHighlightedChatId: String?
    /// Whether the arrow keys reached a message result instead; then no chat row is filled.
    var reachedMessageResult = false
    let onRowAppear: (ChatItem) -> Void

    var body: some View {
        let openChatId: String? = if case .chat(let id) = workspace.selection { id } else { nil }
        // While several chats are selected, their fills are the only selection on screen: the open
        // chat's fill would read as one more selected row.
        let isPicking = rowSelection?.isActive == true
        ForEach(chats) { chat in
            ChatSidebarRow(
                chat: chat,
                isArchived: archivedIds.contains(chat.id),
                searchResult: showsMessageSnippets
                    ? workspace.sidebarMessageSearchResult(for: chat, blockedSenders: blockedSenders) : nil,
                titleHighlight: titleHighlight,
                selection: rowSelection,
                chatNotifications: chatNotifications,
                resolveArchivedIds: resolveArchivedIds ?? { _ in archivedIds },
                resolveChat: resolveChat ?? { id in chats.first { $0.id == id } },
                selectionAppearance: .resolve(
                    // While a row's menu is open, that row alone wears the fill, so the menu clearly
                    // belongs to it; the open chat's fill comes back when the menu closes.
                    // While the arrow keys walk the results, only the reached result is filled; the
                    // open chat's fill returns when that highlight clears.
                    isOpen: !isPicking && menus.targetID == nil
                        && (searchHighlightedChatId == nil && !reachedMessageResult
                            ? chat.id == openChatId
                            : chat.id == searchHighlightedChatId),
                    // A selected row already wears its picked fill; a second one would darken it.
                    isContextMenuTarget: chat.id == menus.targetID
                        && rowSelection?.isSelected(chat.id) != true
                ),
                menus: menus
            )
            // While a batch is being picked the reached row gets no fill (the fills mean
            // "picked"), so a thin outline shows which chat Return will toggle (M-43, M-47).
            .overlay {
                if isPicking, chat.id == searchHighlightedChatId {
                    RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                        .strokeBorder(.secondary, lineWidth: Self.keyboardTargetOutlineWidth)
                        .allowsHitTesting(false)
                }
            }
            .tag(chat.id)
            // The row draws its own spacing and selection, edge to edge, with no separators.
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .onAppear { onRowAppear(chat) }
        }
    }

    /// The keyboard target's outline while picking: the same weight as New Group's picker outline.
    private static let keyboardTargetOutlineWidth: CGFloat = 1.25
}

/// Keeps the row's selection fill and selected trait in sync without rebuilding its label.
private struct ChatListPickedRowSelection: ViewModifier {
    let model: ChatListSelectionViewModel?
    let groupIdHex: String

    func body(content: Content) -> some View {
        let isPicked = model?.isActive == true && model?.isSelected(groupIdHex) == true
        content
            .background {
                if isPicked {
                    ChatRowSelectionBackground(appearance: .selected)
                        .padding(.horizontal, -MessagesLayout.chatRowFillOutset)
                }
            }
            .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

#Preview("Chat list search selection") {
    @Previewable @State var scenario = 0
    @Previewable @State var workspace = WorkspaceState.preview()
    @Previewable @State var batch = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    let chats = Array(ChatItem.samples.prefix(2))
    VStack {
        Picker(selection: $scenario) {
            Text(verbatim: "Open chat").tag(0)
            Text(verbatim: "Message result").tag(1)
            Text(verbatim: "Batch selection").tag(2)
        } label: {
            Text(verbatim: "Selection")
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        List {
            ChatListRows(
                chats: chats, archivedIds: [], rowSelection: scenario == 2 ? batch : nil,
                menus: ChatRowMenus(),
                searchHighlightedChatId: scenario == 2 ? chats.last?.id : nil,
                reachedMessageResult: scenario == 1, onRowAppear: { _ in }
            )
        }
        .listStyle(.sidebar)
    }
    .onAppear {
        if let first = chats.first { batch.begin(with: first.id) }
    }
    .environment(workspace)
    .frame(width: 300, height: 220)
}

private struct ChatSidebarRow: View {
    @Environment(WorkspaceState.self) private var workspace
    let chat: ChatItem
    let isArchived: Bool
    let searchResult: GlobalMessageSearchResult?
    var titleHighlight: MessageSearchHighlight?
    /// `nil` where selection is unavailable (global message search). The row reads only `isActive`;
    /// its fill observes the selected set on its own.
    let selection: ChatListSelectionViewModel?
    var chatNotifications: ChatNotificationSettingsController? = nil
    let resolveArchivedIds: (Set<String>) -> Set<String>
    let resolveChat: (String) -> ChatItem?
    let selectionAppearance: ChatRowSelectionAppearance
    let menus: ChatRowMenus

    var body: some View {
        Button {
            click()
        } label: {
            ChatSidebarRowContent(
                chat: chat,
                isArchived: isArchived,
                searchResult: searchResult,
                titleHighlight: titleHighlight
            )
            .chatRowSelectionChrome(selectionAppearance)
            // A plain-style button exposes none of its label's text on its own, so without this the
            // row reached Accessibility as an unnamed "button": name, preview and time are read as one.
            .accessibilityElement(children: .combine)
        }
        // Not `.plain`, which dims the row's content while the mouse is down.
        .buttonStyle(ChatRowButtonStyle())
        .modifier(ChatListPickedRowSelection(model: selection, groupIdHex: chat.id))
        .accessibilityIdentifier(isArchived ? "chat.archived.row.\(chat.id)" : "chat.row.\(chat.id)")
        .task(id: chatNotifications.map { "\($0.accountId):\(chat.id):\(ChatNotificationMode.isSupported(for: chat))" })
        {
            guard ChatNotificationMode.isSupported(for: chat) else { return }
            await chatNotifications?.loadIfNeeded(groupIdHex: chat.id, expectedMuted: chat.muted)
        }
        .chatRowContextMenu(
            for: chat.id, menus: menus, accountID: workspace.activeAccountId,
            enabled: selection?.isBusy != true
        ) {
            ChatSidebarRowMenuItems(
                chat: chat, isArchived: isArchived, selection: selection, chatNotifications: chatNotifications,
                resolveArchivedIds: resolveArchivedIds,
                resolveChat: resolveChat)
        }
    }

    /// A plain click opens the chat, putting any multi-selection back to that one chat. ⌘-click
    /// adds a chat to the selection or takes it out (the first one adds the open chat too), and
    /// ⇧-click selects the range from the open chat (or the last clicked row) to this one: the
    /// Finder and Mail conventions (M-47).
    private func click() {
        if let selection {
            guard !selection.isBusy else { return }
            switch ChatListRowClickPolicy.action(
                modifiers: NSEvent.modifierFlags,
                isBatchSelectionActive: selection.isActive,
                openChatId: openChatId
            ) {
            case .extendSelection(let defaultAnchor):
                selection.extend(to: chat.id, defaultAnchor: defaultAnchor)
                return
            case .toggleSelection:
                selection.toggle(chat.id)
                return
            case .beginSelection:
                // The open chat joins only when it is in the list being looked at: a chat a filter
                // or search hides would be acted on unseen.
                let visibleOpenChatId = openChatId.flatMap { selection.visibleOrder.contains($0) ? $0 : nil }
                selection.begin(with: visibleOpenChatId ?? chat.id)
                if let visibleOpenChatId, visibleOpenChatId != chat.id { selection.toggle(chat.id) }
                return
            case .openChat:
                if selection.isActive { selection.end() }
            }
        }
        workspace.selectChat(chat)
    }

    private var openChatId: String? {
        if case .chat(let id) = workspace.selection { return id }
        return nil
    }
}

private struct ChatSidebarRowContent: View {
    @Environment(WorkspaceState.self) private var workspace
    let chat: ChatItem
    let isArchived: Bool
    let searchResult: GlobalMessageSearchResult?
    var titleHighlight: MessageSearchHighlight?

    var body: some View {
        ChatRowContent(
            chat: chat,
            isPinned: !isArchived && workspace.isChatPinned(chat),
            searchResult: searchResult,
            titleHighlight: titleHighlight
        )
    }
}

private struct ChatSidebarRowMenuItems: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.locale) private var locale
    let chat: ChatItem
    let isArchived: Bool
    let selection: ChatListSelectionViewModel?
    var chatNotifications: ChatNotificationSettingsController? = nil
    let resolveArchivedIds: (Set<String>) -> Set<String>
    let resolveChat: (String) -> ChatItem?

    private var actions: ChatMenuActions { ChatMenuActions(workspace: workspace, chat: chat) }

    var body: some View {
        if let selection, selection.isActive, selection.isSelected(chat.id) {
            ChatListSelectionMenuItems(model: selection, chat: resolveChat, resolveArchivedIds: resolveArchivedIds)
        } else {
            // Groups by use (M-30): the everyday actions, then Select, then the destructive item alone.
            Group {
                Button {
                    Task {
                        await workspace.setChatManuallyUnread(
                            chat,
                            manuallyUnread: !chat.manuallyMarkedUnread
                        )
                    }
                } label: {
                    ChatRowMenuLabel(action: chat.manuallyMarkedUnread ? .clearUnread : .markUnread)
                }
                .disabled(workspace.isMutatingChatPreferences(chat))

                // An archived chat can't be pinned.
                if !isArchived {
                    let isPinned = workspace.isChatPinned(chat)
                    Button {
                        Task { await workspace.setChatPinned(chat, pinned: !isPinned) }
                    } label: {
                        ChatRowMenuLabel(action: isPinned ? .unpin : .pin)
                    }
                    .disabled(workspace.isMutatingChatPreferences(chat))
                }

                ChatMuteMenu(
                    actions: actions,
                    locale: locale,
                    showsRowIcon: true,
                    notifications: chatNotifications,
                    isCurrent: { true }
                )

                Button {
                    Task { await actions.setArchived(!isArchived) }
                } label: {
                    ChatRowMenuLabel(action: isArchived ? .unarchive : .archive)
                }
                .disabled(!actions.canArchive)

                if let selection {
                    Divider()
                    Button(L10n.string("Select", locale: locale)) {
                        guard !selection.isBusy else { return }
                        if selection.isActive {
                            if !selection.isSelected(chat.id) { selection.toggle(chat.id) }
                        } else {
                            selection.begin(with: chat.id)
                        }
                    }
                }

                destructiveItems
            }
            .menuLabelIcons()
        }
    }

    /// Leave / Delete, from the same policy the group-details inspector uses. A row knows only its
    /// membership, so `.leave` here is optimistic: `prepareChatLeave` resolves eligibility and
    /// reports a blocker if leaving turns out to be impossible.
    @ViewBuilder
    private var destructiveItems: some View {
        if let action = ChatDestructiveActions.action(for: chat) {
            Divider()

            Button(role: .destructive) {
                switch action {
                case .deleteLocally:
                    actions.requestDeleteLocally(endingGroupIDs: endingGroupIds)
                case .leave:
                    let originAccountId = workspace.activeAccountId
                    Task {
                        guard workspace.activeAccountId == originAccountId else { return }
                        await actions.requestLeave(endingGroupIDs: endingGroupIds)
                    }
                }
            } label: {
                ChatRowMenuLabel(action: action == .leave ? .leave : .deleteLocally)
            }
            .disabled(!actions.canPerformDestructive(action, endingGroupIDs: endingGroupIds))
        }
    }
}

struct ChatRowContent: View {
    @Environment(\.locale) private var locale
    @Environment(\.officialAccounts) private var officialAccounts
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    let chat: ChatItem
    var isPinned = false
    var searchResult: GlobalMessageSearchResult?
    /// While searching, the query marked in the chat's name, as a matched message is (M-26).
    var titleHighlight: MessageSearchHighlight?

    private var rowStatus: ChatRowStatus? { ChatRowStatus.status(for: chat) }

    var body: some View {
        // The avatar is centered on the name and preview together (M-21).
        HStack(alignment: .center, spacing: MessagesLayout.chatRowAvatarTextSpacing) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: chat.sanitizedPictureURL,
                localImagePayload: chat.groupImagePayload,
                asset: chat.avatarAsset,
                size: MessagesLayout.chatRowAvatarSize,
                isSelected: false
            )
            // URL-only placeholders share the invitation reveal. MDK assets have individual controls.
            .holdingInviteImages(chatID: chat.id, isPendingInvitation: chat.pendingConfirmation)
            .overlay(alignment: .bottomTrailing) {
                if isPinned {
                    ChatAvatarPinBadge()
                }
            }

            VStack(alignment: .leading, spacing: MessagesLayout.chatRowTextLineSpacing) {
                HStack(alignment: .firstTextBaseline) {
                    // While searching, the match is bold on a regular title, monochrome (M-26, M-43).
                    Text(SearchMatchHighlightStyle.sidebarMarking(chat.title, with: titleHighlight, font: .body))
                        .font(titleHighlight == nil ? MessagesRowFont.title : .body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        // A truncated name stays readable in full on hover.
                        .help(chat.title)
                    // The seal alone, so the title keeps a narrow sidebar's room; it never truncates.
                    if officialAccounts.isOfficialDirectChat(chat) {
                        OfficialAccountBadge(style: .compact)
                    }
                    // Precedence lives in `ChatRowStatus` so the badge and the row's
                    // destructive menu item are decided by one rule.
                    switch rowStatus {
                    case .groupLifecycle(let lifecycle) where lifecycle.sidebarBadgeLabel != nil:
                        GroupLifecycleBadge(lifecycle: lifecycle)
                    case .leaving:
                        LeavingGroupBadge()
                    // Settled endings — left, removed, group ended — report themselves on the line
                    // below instead, in the words the chat's own system message and composer notice
                    // use (`ChatItem.previewNotice(locale:)`). A pending invite does too: the invite
                    // text where the last message would be, the `+` badge where the unread count
                    // would be. Only the in-flight states keep a capsule beside the title.
                    case .groupLifecycle, .membershipEnded, .pendingInvite, nil:
                        EmptyView()
                    }
                    if chat.muted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(L10n.string("Muted"))
                    }
                    Spacer(minLength: 6)
                    ChatTimestampText(
                        chat: chat,
                        timelineAt: searchResult?.timelineAt,
                        referenceDate: timestampReferenceDate,
                        locale: locale
                    )
                    .equatable()
                    // Regular figures, as Messages and Mail print them (M-21).
                    .font(.subheadline)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 4) {
                    previewText
                        .font(MessagesRowFont.secondary)
                        .foregroundStyle(.secondary)
                        // Always two lines' room, so every row has the same height (M-21).
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The marker describes the message on this line, so it only appears when the
                    // line is actually showing one — not beside a removal notice or a placeholder.
                    if searchResult == nil, chat.previewNotice(locale: locale) == nil {
                        ChatDeliveryStateIcon(state: chat.latestMessageDelivery)
                    }
                    // An unanswered invite takes this slot outright, the way the other clients
                    // read it: it is the one thing in the chat that is actually waiting on you,
                    // and a count beside it would offer messages the invite has not let you open.
                    if rowStatus == .pendingInvite {
                        PendingInviteBadge()
                    } else if chat.hasUnread {
                        // The unread signals are prominent `WNBadge`s, muted or not (M-24, M-120).
                        if chat.hasMention {
                            WNBadge(symbol: WNBadge.mentionSymbol)
                                .help(L10n.string("You were mentioned"))
                        }
                        UnreadCountBadge(count: chat.unreadCount)
                    }
                }
            }
        }
        .padding(.vertical, MessagesLayout.chatRowVerticalPadding)
        // The sidebar's own emphasized-selection styling is kept out: the app draws the selection
        // as a quiet fill, and the row keeps its usual colors on it (M-22).
        .environment(\.backgroundProminence, .standard)
        .contentShape(Rectangle())
    }

    private var previewText: Text {
        // A search hit shows the matched message rather than the chat's last one, so the
        // last-message glyph would describe the wrong message.
        guard let searchResult else {
            // What an empty chat says here depends on why it is empty, and an unanswered invite
            // says so in words rather than in a badge beside the title — as do a left or removed
            // membership and an ended group, which take this line even when the chat has messages
            // behind it.
            if let notice = chat.previewNotice(locale: locale) {
                return Text(notice)
            }
            return Self.attributedPreview(for: chat)
        }
        let prefix: Text
        switch ChatLineSenderPrefix.resolve(
            isDirect: chat.isDirect,
            directPeerAccountIdHex: chat.directPeerAccountIdHex,
            senderAccountIdHex: searchResult.senderId,
            isOutgoing: searchResult.isOutgoing
        ) {
        case .you:
            prefix = Text(verbatim: String(format: L10n.string("You: %@", locale: locale), ""))
        case .none:
            prefix = Text(verbatim: "")
        case .name:
            prefix = Text(verbatim: "\(searchResult.senderName): ").font(.callout.weight(.semibold))
        }
        return prefix + SearchMatchHighlightStyle.sidebarText(searchResult.snippet.trimmedToWords())
    }

    /// The sender's name in Bold and their message. A line of your own ("You: …") carries no attribution and stays one
    /// plain run.
    private static func attributedPreview(for chat: ChatItem) -> Text {
        let glyph: Text =
            chat.previewAttachmentKind.map { kind in
                Text(Image(systemName: kind.systemImageName)) + Text(verbatim: " ")
            } ?? Text(verbatim: "")

        guard let parts = chat.previewAttributionParts else {
            return glyph + Text(chat.preview)
        }
        // An attributed line is never your own (see above), so this is `.none` or `.name`.
        let prefix = ChatLineSenderPrefix.resolve(
            isDirect: chat.isDirect,
            directPeerAccountIdHex: chat.directPeerAccountIdHex,
            senderAccountIdHex: chat.previewAttribution?.senderAccountIdHex,
            isOutgoing: false
        )
        if prefix == .none {
            return glyph + Text(parts.body)
        }
        return Text(verbatim: parts.senderName).font(.callout.weight(.semibold))
            + Text(verbatim: ": ")
            + glyph
            + Text(parts.body)
    }
}

private struct ChatDeliveryStateIcon: View {
    let state: ChatMessageDeliveryState

    private var markStyle: AnyShapeStyle { AnyShapeStyle(WNColor.backgroundContentSecondary) }

    var body: some View {
        // At the badges' scale, quieter than them: it describes the line, it asks for nothing.
        Group {
            switch state {
            case .notApplicable:
                EmptyView()
            case .pending:
                Image(systemName: "clock")
                    .foregroundStyle(markStyle)
                    .help(L10n.string("Sending"))
            // A delivered message needs no mark in the list: only a send still going out or one
            // that failed says anything here.
            case .delivered:
                EmptyView()
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .help(L10n.string("Not delivered"))
            }
        }
        .font(.caption.weight(.medium))
        // In a badge-high box, so the mark sits on the badges' centerline in the top-aligned
        // preview row rather than riding above it.
        .frame(minHeight: WNBadge.Metrics.circleDiameter)
    }
}

/// Keeps date formatting out of ordinary chat-row render passes while still allowing
/// the label to change when the app's shared calendar-day reference advances.
private struct ChatTimestampText: View, Equatable {
    let chat: ChatItem
    let timelineAt: UInt64?
    let referenceDate: Date
    let locale: Locale

    var body: some View {
        if let timelineAt {
            Text(
                DisplayText.relativeTimestamp(
                    for: Date(timeIntervalSince1970: TimeInterval(timelineAt)),
                    now: referenceDate,
                    locale: locale
                )
            )
        } else {
            Text(chat.timestampLabel(at: referenceDate, locale: locale))
        }
    }
}

/// An invitation waiting on an answer, drawn in the row's unread slot as a `+` on the same
/// prominent `WNBadge` the unread count and the mention mark use.
///
/// This is the other clients' `ChatStatusType.request`, and sharing the unread badge's shape is
/// the whole point of it: an invite and an unread message are the same kind of claim on the
/// reader — something in this chat is waiting — so they belong in the same slot, in the same fill,
/// distinguished only by the glyph. `+` reads as "join", which is the answer the row is asking
/// for. The neutral title-side capsule stays on `LeavingGroupBadge` and `GroupLifecycleBadge`,
/// which report a state in progress rather than ask for a decision.
///
/// Icon-only, so it carries both an accessibility label and a hover explanation; the row's
/// preview line says the same thing in words.
///
/// Both read "Invite pending" rather than "Group invite pending" or the bare "Invite":
/// `ChatRowStatus` never looks at `isDirect`, so this badge sits on direct invites too, and the
/// "Invite" key belongs to the group sheet's action button — translated as a verb ("Einladen",
/// "Invitar"), which is not what a status badge is saying.
struct PendingInviteBadge: View {
    var body: some View {
        WNBadge(symbol: "plus")
            .accessibilityLabel(L10n.string("Invite pending"))
            .help(L10n.string("Invite pending"))
    }
}

/// "Leaving" beside the title while a leave request is in flight: a neutral `WNBadge` status word
/// (M-24).
struct LeavingGroupBadge: View {
    var body: some View {
        WNBadge(text: L10n.string("Leaving"), emphasis: .neutral)
            .help(L10n.string("Leave request pending"))
    }
}

/// What a search runs on: the typed text and the drawer's view, with the tab's condition.
private struct ArchivedSnippetQuery: Equatable {
    let text: String
    let blockedSenders: Set<String>
    let chats: [GlobalMessageSearchScope]
}

private struct ChatListSearchKey: Equatable {
    let text: String
    let view: ChatListViewFfi
    let condition: ChatListConditionFfi?
}

/// Under search results capped at MDK's 500-id window: the rest exist but are not listed.
/// A chat search MDK could not finish. Typing again reruns it, but nothing else would: the text
/// it failed on is still the text in the field.
private struct ChatListSearchFailedState: View {
    @Environment(\.locale) private var locale
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(
                L10n.string("Search couldn't be completed.", locale: locale),
                systemImage: "magnifyingglass"
            )
        } actions: {
            Button(L10n.string("Try Again", locale: locale), action: retry)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("chat.search.retry")
        }
        .controlSize(.small)
    }
}

#Preview("ChatListSearchFailedState") {
    ChatListSearchFailedState {}
        .frame(width: 280)
}

private struct ChatListSearchTruncatedNote: View {
    @Environment(\.locale) private var locale

    var body: some View {
        Text(
            L10n.string(
                "Showing the first 500 matches. Refine your search to see the rest.",
                locale: locale
            )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityIdentifier("chat.search.truncated")
    }
}

#Preview("ChatListSearchTruncatedNote") {
    ChatListSearchTruncatedNote()
        .frame(width: 280)
}

#Preview("ChatSidebarRowContent") {
    ChatSidebarRowContent(
        chat: ChatItem.samples[0],
        isArchived: false,
        searchResult: nil
    )
    .padding()
    .frame(width: 320)
    .environment(WorkspaceState.preview())
}

#Preview("Chat selection") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    model.updateVisibleChats(["a", "b"])
    model.begin(with: "a")
    return VStack(spacing: 4) {
        Color.clear.modifier(ChatListPickedRowSelection(model: model, groupIdHex: "a"))
        Color.clear.modifier(ChatListPickedRowSelection(model: model, groupIdHex: "b"))
    }
    .frame(width: 280, height: 120)
    .padding()
}

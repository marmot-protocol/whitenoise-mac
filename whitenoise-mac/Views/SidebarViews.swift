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

/// The unread count, and the shape every other unread signal in the app borrows.
/// Digits are monospaced so a count ticking 9 → 10 does not shift the pill's width mid-scroll.
struct UnreadCountBadge: View {
    let count: Int
    /// On the open chat's ink selection the fill and its content trade places, so the badge stays
    /// visible (M-22).
    var isOnInk = false

    var body: some View {
        Text(verbatim: count > 99 ? "99+" : "\(count)")
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(isOnInk ? WNColor.fillPrimary : WNColor.fillContentPrimary)
            .padding(.horizontal, 5)
            .frame(minWidth: 19, minHeight: 19)
            .background(Capsule().fill(isOnInk ? WNColor.fillContentPrimary : WNColor.fillPrimary))
    }
}

struct ChatListDrawerView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    /// Read only, to draw the open chat's selection emphasized while the list has focus (M-22).
    @FocusState private var isChatListFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: ChatListViewModel?
    let historyNotices: HistoryNoticesViewModel?
    let recoveryStatus: AccountRecoveryStatusViewModel?
    let selection: ChatListSelectionViewModel?
    let search: ChatListSearchViewModel?
    let globalSearch: SidebarGlobalSearchViewModel?
    let attentionModel: AccountAttentionViewModel?
    let deviceLinking: DeviceLinkingViewModel?
    let onOpenSettings: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onOpenGlobalSearchResult: (GlobalMessageSearchResult, String) -> Void
    /// The New group draft's picture. Kept between the members and name panes, and dropped once
    /// the composer leaves the group flow: closed (on Create, on cancel, on the account switch that
    /// closes it) or back on its first pane, which is also where New Chat restarts a draft.
    @State private var groupDraftImage: GroupDraftImage?
    /// The sidebar's one search field, in its row under the toolbar (M-26).
    @FocusState private var isSearchFocused: Bool
    /// The chat result ↓ / ↑ have reached from the search field. Only marked, never opened, until
    /// Return; the Messages section keeps its own reached match after the chats.
    @State private var searchHighlightedChatId: String?
    /// Whether the search field's row is open under the toolbar. A query in the field keeps it open
    /// as well.
    @State private var isSearchExpanded = false
    /// A pending request (`⇧⌘F`, the toolbar's Search) to put the caret in the search field, even when
    /// it already shows a query. The field clears it once it has taken focus.
    @State private var searchFieldFocusRequest: UUID?

    init(
        model: ChatListViewModel? = nil,
        historyNotices: HistoryNoticesViewModel? = nil,
        recoveryStatus: AccountRecoveryStatusViewModel? = nil,
        selection: ChatListSelectionViewModel? = nil,
        search: ChatListSearchViewModel? = nil,
        globalSearch: SidebarGlobalSearchViewModel? = nil,
        attentionModel: AccountAttentionViewModel? = nil,
        deviceLinking: DeviceLinkingViewModel? = nil,
        onOpenSettings: @escaping () -> Void = {},
        onOpenDevicesSettings: @escaping () -> Void = {},
        onOpenGlobalSearchResult: @escaping (GlobalMessageSearchResult, String) -> Void = { _, _ in }
    ) {
        self.recoveryStatus = recoveryStatus
        self.model = model
        self.historyNotices = historyNotices
        self.selection = selection
        self.search = search
        self.globalSearch = globalSearch
        self.attentionModel = attentionModel
        self.deviceLinking = deviceLinking
        self.onOpenSettings = onOpenSettings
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
                    NameGroupPanelView(draftImage: $groupDraftImage)
                }
            } else {
                let filter = workspace.chatListFilter
                let isShowingArchived = filter == .archived
                let listing = visibleChats(for: filter)
                let visibleChats = listing.chats
                let showsBulkControls = selection?.isActive == true
                let activeSelection = showsBulkControls ? selection : nil
                // Message matches sit beside a batch of selected chats too; they are never part of it.
                let messageResults = isSearching ? globalSearch : nil
                let showsMessageSection = messageResults?.hasSectionContent == true
                // With message matches listed, a failed chat search says so in the Chats section
                // rather than in the overlay those matches replace.
                let showsChatSearchFailure =
                    showsMessageSection && visibleChats.isEmpty && search?.phase == .failed

                if showsSearchField {
                    // Its own full-width row at the top of the sidebar, under the toolbar, as in
                    // Mail and Notes; the toolbar keeps Filter and New Chat beside it.
                    SidebarSearchField(
                        text: $workspace.searchText,
                        isFocused: $isSearchFocused,
                        focusRequest: searchFieldFocusRequest,
                        onFocusRequestHandled: { handled in
                            if searchFieldFocusRequest == handled { searchFieldFocusRequest = nil }
                        },
                        onDismiss: dismissSearch
                    )
                    .padding(.horizontal, MessagesLayout.sidebarListRowInset)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                SidebarProfileSwitcherView(
                    signedInAccounts: workspace.signedInAccounts,
                    activeAccount: workspace.activeAccount,
                    isAccountMutationInProgress: workspace.isAccountMutationInProgress,
                    attentionModel: attentionModel,
                    onSelectAccount: { workspace.selectAccount($0) },
                    onAddProfile: { workspace.showAccountOnboarding() },
                    onOpenSettings: onOpenSettings
                )

                if filter != .active {
                    HStack(spacing: 6) {
                        Label(filter.title, systemImage: filter.systemImage)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button {
                            workspace.chatListFilter = .active
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Clear", locale: locale))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                }

                if let deviceLinking {
                    AccountDeviceWarningsBanner(
                        model: deviceLinking,
                        onOpenDevicesSettings: onOpenDevicesSettings
                    )
                }

                if let historyNotices {
                    AccountHistoryNoticesView(model: historyNotices)
                }

                if let recoveryStatus {
                    AccountCatchingUpRow(model: recoveryStatus)
                }

                if let deviceLinking, !workspace.hasNoChats {
                    PostLinkChatsNoticeBanner(
                        model: deviceLinking,
                        onOpenDevicesSettings: onOpenDevicesSettings
                    )
                }

                if let activeSelection {
                    // Under the search field and beside the rows' checkmarks it acts on, rather
                    // than in place of the title row.
                    ChatListSelectAllRow(model: activeSelection)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                // Keyboard steps through message matches scroll the reached one into view.
                ScrollViewReader { proxy in
                    List(selection: openChatSelection(in: visibleChats)) {
                        // Under a Chats header only while message matches are listed too (M-26).
                        SidebarSearchSection(
                            title: showsMessageSection && (!visibleChats.isEmpty || showsChatSearchFailure)
                                ? L10n.string("Chats", locale: locale) : nil
                        ) {
                            ChatListRows(
                                chats: visibleChats,
                                archivedIds: listing.archivedIds,
                                // One match style: with a Messages section the chat rows keep their
                                // own previews.
                                showsMessageSnippets: messageResults == nil,
                                rowSelection: showsBulkControls ? selection : nil,
                                batchSelection: selection,
                                isListFocused: $isChatListFocused,
                                titleHighlight: isSearching
                                    ? MessageSearchHighlight(query: workspace.searchText) : nil,
                                searchHighlightedChatId: isSearchFocused ? searchHighlightedChatId : nil,
                                // A message result reached from the field owns the one fill.
                                reachedMessageResult: isSearchFocused && messageResults?.selectedResultID != nil
                            ) { chat in
                                if isSearching {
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

                            if isSearching, search?.isTruncated == true, search?.hasMoreRows == false {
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
                    .overlay {
                        // Message matches fill the list on their own, and say for themselves when they
                        // are still searching or failed.
                        if visibleChats.isEmpty, !showsMessageSection {
                            if isSearching, search?.phase != .ready, search?.phase != .failed {
                                ProgressView()
                                    .controlSize(.small)
                            } else if isSearching, search?.phase == .failed {
                                ChatListSearchFailedState(retry: retryChatSearch)
                                    .padding()
                            } else if isSearching {
                                // No chats and no messages: the system's own no-results view (M-26).
                                ContentUnavailableView.search(
                                    text: workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                .controlSize(.small)
                            } else {
                                switch filter {
                                case .archived:
                                    ArchivedEmptyDrawerState()
                                case .unread:
                                    UnreadEmptyDrawerState()
                                case .invites:
                                    InvitesEmptyDrawerState()
                                case .left:
                                    LeftEmptyDrawerState()
                                case .active:
                                    // An account with no chats at all is told so by the detail
                                    // pane, which has room for the invitation to start one and
                                    // nothing else to say. Repeating it here left the window
                                    // holding two notices about the same nothing. When the
                                    // active drawer is empty only because everything is
                                    // archived, the detail pane is back to "Select a chat" and
                                    // this rail is the only place that fact can be stated.
                                    if !workspace.hasNoChats {
                                        EmptyDrawerState()
                                    }
                                }
                            }
                        }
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
                            query: isSearching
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
                        selection?.updateVisibleChats(scope.visibleIds, query: scope.query, isWindowed: scope.isWindowed)
                    }
                }

                if let activeSelection {
                    Divider()
                    let visibleById = Dictionary(
                        visibleChats.map { ($0.id, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    ChatListSelectionBar(
                        model: activeSelection,
                        chat: { [model, nicknames = workspace.activeContactNicknames] id in
                            visibleById[id] ?? model?.chatItem(groupIdHex: id, nicknames: nicknames)
                        },
                        archivedIds: listing.archivedIds
                    )
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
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
                    withAnimation(searchFieldAnimation) { isSearchExpanded = true }
                    searchFieldFocusRequest = UUID()
                    Task { isSearchFocused = true }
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
            withAnimation(searchFieldAnimation) { isSearchExpanded = true }
            searchFieldFocusRequest = UUID()
            Task { isSearchFocused = true }
        }
        .onChange(of: isSearchFocused) { _, focused in
            guard !focused else { return }
            // Both keyboard highlights are transient: neither outlives the field's focus, so a
            // reached result can't stay filled beside the open chat's fill (M-43).
            searchHighlightedChatId = nil
            globalSearch?.selectedResultID = nil
            syncMessageSearch(searchLostFocus: true)
            // An empty field that loses focus puts its row away.
            if workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                withAnimation(searchFieldAnimation) { isSearchExpanded = false }
            }
        }
        .animation(reduceMotion ? .none : .smooth(duration: 0.18), value: selection?.isActive == true)
        .onChange(of: showsSelectableList) { _, shows in
            // Selection belongs to the list on screen: settings or the composer
            // replacing it ends selection mode rather than leaving it armed out of sight.
            if !shows { selection?.end() }
        }
        // Hiding the chat list unmounts this drawer, so the `onChange` above never sees it go.
        // Selection would stay armed with no Done button on screen, and the conversation toolbar
        // leaves Escape to that missing button.
        .onDisappear {
            selection?.end()
            // Settings (or anything else) in the sidebar's place: stop the message search. The
            // query stays in the field, and the list's `onAppear` resumes it on the way back.
            globalSearch?.dismiss()
        }
        .onChange(of: workspace.isNewChatComposerVisible) { _, isVisible in
            if isVisible {
                globalSearch?.dismiss()
            } else {
                groupDraftImage = nil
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
            if pane == .newChat { groupDraftImage = nil }
        }
        .modifier(ChatListSelectionDialogs(model: selection))
    }

    /// Whether the search field's row is under the toolbar: opened, or holding a query.
    private var showsSearchField: Bool {
        isSearchExpanded || !workspace.searchText.isEmpty
    }

    /// The search field's row coming in and going, with the toolbar capsule's loupe.
    private var searchFieldAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.25)
    }

    /// The toolbar's Search: opens the field's row. The field takes focus itself once it is on
    /// screen, through its first-responder bridge; focusing it from here would land before the field
    /// exists and leave the caret elsewhere.
    private func openSearch() {
        withAnimation(searchFieldAnimation) { isSearchExpanded = true }
        searchFieldFocusRequest = UUID()
    }

    /// Escape or the field's close button: clears the search, puts the field away and gives the
    /// keyboard back to the chat list.
    private func dismissSearch() {
        workspace.searchText = ""
        withAnimation(searchFieldAnimation) { isSearchExpanded = false }
        isSearchFocused = false
        searchFieldFocusRequest = nil
        isChatListFocused = true
    }

    /// Keeps the Messages section on the sidebar's query. An empty query puts message search away,
    /// except while `⇧⌘F` holds the search open over the composer: that lasts until the field
    /// loses focus empty.
    private func syncMessageSearch(searchLostFocus: Bool = false) {
        guard let globalSearch else { return }
        let query = workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            // The composer owns the sidebar unless `⇧⌘F` brought the search in front of it.
            guard !workspace.isNewChatComposerVisible || globalSearch.coversComposer else { return }
            globalSearch.activate(initialQuery: query)
        } else if globalSearch.isActive {
            if globalSearch.coversComposer, !searchLostFocus {
                globalSearch.query = ""
            } else {
                globalSearch.dismiss()
            }
        }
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
        let messageResultsShown = results?.showsResults == true && results?.results.isEmpty == false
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
                if results.results.first?.id == results.selectedResultID {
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
                // Return does what a click on the reached row does: while a batch is being picked
                // it toggles the chat, otherwise it opens it.
                if let selection, selection.isActive {
                    selection.toggle(chats[chatIndex].id)
                } else {
                    workspace.selectChat(chats[chatIndex])
                    searchHighlightedChatId = nil
                }
                return true
            }
            guard let results, let result = results.selectedResult() else { return false }
            onOpenGlobalSearchResult(result, results.resultsQuery)
            return true
        }
    }

    private func retryChatSearch() {
        // The search key has not changed, so `.onChange` will not rerun it; a failed search reruns
        // the same text when asked again.
        let filter = workspace.chatListFilter
        search?.search(workspace.searchText, view: filter.chatListView, condition: filter.chatListCondition)
    }

    private var showsSelectableList: Bool {
        !workspace.isNewChatComposerVisible && workspace.isChatListVisible
    }

    private func openChatSelection(in visibleChats: [ChatItem]) -> Binding<String?> {
        Binding(
            get: {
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

/// The search's Chats section, with its header only while a title is given; otherwise the rows sit
/// in the list as they always do.
private struct SidebarSearchSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        if let title {
            Section {
                content
            } header: {
                Text(title)
                    .sidebarSearchSectionHeaderStyle()
            }
        } else {
            content
        }
    }
}

#Preview("SidebarSearchSection") {
    List {
        SidebarSearchSection(title: "Chats") {
            Text(verbatim: "River Loop")
            Text(verbatim: "Book Club")
        }
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 200)
}

extension ChatListDrawerView {
    private var isSearching: Bool {
        !workspace.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The drawer's rows, and which of them are archived. `ChatItem` carries no archive flag, and
    /// the drawer's filter is not one either: the Left drawer lists archived chats beside active
    /// ones, and an archived row there must offer Unarchive rather than Pin — mdk refuses to pin
    /// an archived chat.
    fileprivate func visibleChats(for filter: ChatListFilter) -> (chats: [ChatItem], archivedIds: Set<String>) {
        if isSearching {
            // MDK matched these (`ChatListSearchViewModel`); until it answers nothing is shown.
            let rows = search?.rows ?? []
            let chats =
                model?.chatItems(
                    for: rows,
                    nicknames: workspace.activeContactNicknames,
                    mentionNames: workspace.cachedMentionNames(groupIdHex:)
                ) ?? []
            return (chats, Set(rows.filter(\.row.archived).map(\.row.groupIdHex)))
        }
        let chats: [ChatItem]
        let activeChats =
            model?.chats(
                view: .chats,
                nicknames: workspace.activeContactNicknames,
                mentionNames: workspace.cachedMentionNames(groupIdHex:)
            )
            ?? workspace.activeChats
        let archivedChats =
            model?.chats(
                view: .archived,
                nicknames: workspace.activeContactNicknames,
                mentionNames: workspace.cachedMentionNames(groupIdHex:)
            )
            ?? workspace.archivedChats
        switch filter {
        case .active:
            chats = activeChats.filter { !$0.belongsToLeft }
        case .unread:
            chats =
                model?.chats(
                    view: .unread,
                    nicknames: workspace.activeContactNicknames,
                    mentionNames: workspace.cachedMentionNames(groupIdHex:)
                )
                ?? activeChats.filter { $0.hasUnread && !$0.belongsToLeft }
        case .invites:
            chats =
                model?.pendingInvites(
                    nicknames: workspace.activeContactNicknames,
                    mentionNames: workspace.cachedMentionNames(groupIdHex:)
                )
                ?? activeChats.filter { $0.pendingConfirmation && !$0.belongsToLeft }
        case .archived:
            // A chat that is archived and left is filed under Left only, as in MDK's views.
            chats = archivedChats.filter { !$0.belongsToLeft }
        case .left:
            chats =
                model?.chats(
                    view: .left,
                    nicknames: workspace.activeContactNicknames,
                    mentionNames: workspace.cachedMentionNames(groupIdHex:)
                )
                ?? (activeChats + archivedChats).filter(\.belongsToLeft)
        }
        let archivedIds: Set<String>
        switch filter {
        case .archived, .left:
            archivedIds = model?.archivedGroupIds ?? Set(archivedChats.map(\.id))
        case .active, .unread, .invites:
            archivedIds = []
        }
        return (chats, archivedIds)
    }
}

/// Native menu Picker exposing the five real chat-list filters: Chats, Unread, Invites, Archived,
/// and Left chats (N08, C07, #1037).
struct ChatListFilterMenu: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var workspace = workspace

        Menu {
            Picker(L10n.string("Filter chats", locale: locale), selection: $workspace.chatListFilter) {
                ForEach(ChatListFilter.allCases, id: \.self) { filter in
                    Label(filter.title, systemImage: filter.systemImage)
                        .tag(filter)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(
                L10n.string("Filter chats", locale: locale),
                // Unframed template glyph (M-20). A filter in use is named by the row above the
                // chat list, so the glyph no longer switches to a filled variant.
                systemImage: "line.3.horizontal.decrease"
            )
        }
        .menuIndicator(.hidden)
        .help(L10n.string("Filter chats", locale: locale))
        .accessibilityLabel(L10n.string("Filter chats", locale: locale))
        .accessibilityIdentifier("chat.list.filter")
    }
}

private struct ArchivedEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(title: L10n.string("No archived chats", locale: locale), systemImage: "archivebox")
            .padding()
    }
}

private struct InvitesEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(title: L10n.string("No pending invites", locale: locale), systemImage: "envelope")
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
        WNEmptyStateView(title: L10n.string("No unread chats", locale: locale), systemImage: "bubble.left")
            .padding()
    }
}

private struct LeftEmptyDrawerState: View {
    @Environment(\.locale) private var locale

    var body: some View {
        WNEmptyStateView(
            title: L10n.string("No chats", locale: locale),
            systemImage: "rectangle.portrait.and.arrow.right"
        )
        .padding()
    }
}

/// The list's rows, given rows the drawer has already prepared. The open chat is read here rather
/// than in the drawer, so moving the selection (an arrow key, a click) redraws only these rows'
/// selection and separators instead of rebuilding the drawer's filtered row list.
private struct ChatListRows: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.appearsActive) private var appearsActive
    let chats: [ChatItem]
    let archivedIds: Set<String>
    /// Whether a search shows each chat's matching message in place of its last one.
    var showsMessageSnippets = true
    /// What each row offers for batch selection; `nil` outside selection mode.
    let rowSelection: ChatListSelectionViewModel?
    let batchSelection: ChatListSelectionViewModel?
    /// Read only here, so focus moving between the list and the composer redraws these rows, not
    /// the drawer that prepares them.
    let isListFocused: FocusState<Bool>.Binding
    /// While searching, the query marked in each chat's name.
    var titleHighlight: MessageSearchHighlight?
    /// The chat result the arrow keys reached from the search field.
    var searchHighlightedChatId: String?
    /// Whether the arrow keys reached a message result instead; then no chat row is filled.
    var reachedMessageResult = false
    let onRowAppear: (ChatItem) -> Void

    var body: some View {
        let openChatId: String? = if case .chat(let id) = workspace.selection { id } else { nil }
        // While the arrow keys walk the results, only the reached result is filled; the open chat's
        // fill returns when that highlight clears (M-43).
        let filledChatId: String? =
            searchHighlightedChatId == nil && !reachedMessageResult ? openChatId : searchHighlightedChatId
        let rowAboveOpenChatId = rowId(before: filledChatId)
        let isBatchSelectionActive = batchSelection?.isActive == true
        let isListFocused = isListFocused.wrappedValue
        ForEach(chats) { chat in
            ChatSidebarRow(
                chat: chat,
                isArchived: archivedIds.contains(chat.id),
                searchResult: showsMessageSnippets ? workspace.sidebarMessageSearchResult(for: chat) : nil,
                titleHighlight: titleHighlight,
                selection: rowSelection,
                selectionAppearance: .resolve(
                    isOpen: chat.id == filledChatId,
                    isListFocused: isListFocused,
                    isWindowActive: appearsActive,
                    isBatchSelectionActive: isBatchSelectionActive
                ),
                // A separator never touches the open chat's fill, and the last row has no
                // neighbour to separate it from (M-21).
                showsSeparator: chat.id != filledChatId
                    && chat.id != rowAboveOpenChatId
                    && chat.id != chats.last?.id
            )
            // While a batch is being picked the reached row gets no fill (the fills mean
            // "picked"), so a thin outline shows which chat Return will toggle (M-43, M-47).
            .overlay {
                if isBatchSelectionActive, chat.id == searchHighlightedChatId {
                    RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                        .strokeBorder(.secondary, lineWidth: Self.keyboardTargetOutlineWidth)
                        .allowsHitTesting(false)
                }
            }
            .tag(chat.id)
            // The row draws its own spacing, selection and separator, edge to edge.
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .onAppear { onRowAppear(chat) }
        }
    }

    /// The keyboard target's outline while picking: the same weight as New Group's picker outline.
    private static let keyboardTargetOutlineWidth: CGFloat = 1.25

    /// The row drawn just above the open chat, whose separator would touch its selection.
    private func rowId(before openChatId: String?) -> String? {
        guard let openChatId, let index = chats.firstIndex(where: { $0.id == openChatId }), index > 0
        else { return nil }
        return chats[index - 1].id
    }
}

private struct ChatSidebarRow: View {
    @Environment(WorkspaceState.self) private var workspace
    let chat: ChatItem
    let isArchived: Bool
    let searchResult: GlobalMessageSearchResult?
    var titleHighlight: MessageSearchHighlight?
    /// `nil` where selection is unavailable (global message search). The row reads only `isActive`;
    /// the checkmark observes the selected set on its own.
    let selection: ChatListSelectionViewModel?
    let selectionAppearance: ChatRowSelectionAppearance
    let showsSeparator: Bool

    var body: some View {
        let isSelecting = selection?.isActive == true

        Button {
            click()
        } label: {
            HStack(spacing: 6) {
                if isSelecting, let selection {
                    ChatListSelectionIndicator(model: selection, groupIdHex: chat.id)
                        .padding(.leading, 4)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                ChatSidebarRowContent(
                    chat: chat,
                    isArchived: isArchived,
                    searchResult: searchResult,
                    titleHighlight: titleHighlight,
                    selectionAppearance: selectionAppearance,
                    showsSeparator: showsSeparator
                )
            }
            .chatRowSelectionChrome(selectionAppearance)
            // A plain-style button exposes none of its label's text on its own, so without this the
            // row reached Accessibility as an unnamed "button": name, preview and time are read as one.
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isArchived ? "chat.archived.row.\(chat.id)" : "chat.row.\(chat.id)")
        .contextMenu {
            // A row's own actions would act on one chat while several are selected; the bar
            // is where a selection is acted on.
            if !isSelecting {
                ChatSidebarRowMenuItems(chat: chat, isArchived: isArchived, selection: selection)
            }
        }
    }

    /// A plain click opens the chat; in selection mode it toggles it instead. ⌘-click starts a
    /// selection from this row, and ⇧-click selects the range from the open chat (or the last
    /// clicked row) to this one — the Finder and Mail conventions.
    private func click() {
        if let selection {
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
                selection.begin(with: chat.id)
                return
            case .openChat:
                break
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
    let selectionAppearance: ChatRowSelectionAppearance
    let showsSeparator: Bool

    var body: some View {
        ChatRowContent(
            chat: chat,
            isPinned: !isArchived && workspace.isChatPinned(chat),
            searchResult: searchResult,
            titleHighlight: titleHighlight,
            selectionAppearance: selectionAppearance,
            showsSeparator: showsSeparator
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

    private var actions: ChatMenuActions { ChatMenuActions(workspace: workspace, chat: chat) }

    var body: some View {
        Group {
            if let selection {
                Button {
                    selection.begin(with: chat.id)
                } label: {
                    ChatRowMenuLabel(action: .select)
                }
                .disabled(selection.isBusy)

                Divider()
            }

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

            ChatMuteMenu(actions: actions, locale: locale, showsRowIcon: true, isCurrent: { true })

            Divider()

            if isArchived {
                Button {
                    Task { await actions.setArchived(false) }
                } label: {
                    ChatRowMenuLabel(action: .unarchive)
                }
                .disabled(!actions.canArchive)
            } else {
                let isPinned = workspace.isChatPinned(chat)
                Button {
                    Task { await workspace.setChatPinned(chat, pinned: !isPinned) }
                } label: {
                    ChatRowMenuLabel(action: isPinned ? .unpin : .pin)
                }
                .disabled(workspace.isMutatingChatPreferences(chat))

                Divider()

                Button {
                    Task { await actions.setArchived(true) }
                } label: {
                    ChatRowMenuLabel(action: .archive)
                }
                .disabled(!actions.canArchive)
            }

            destructiveItems
        }
        .menuLabelIcons()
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
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    let chat: ChatItem
    var isPinned = false
    var searchResult: GlobalMessageSearchResult?
    /// While searching, the query marked in the chat's name, as a matched message is (M-43).
    var titleHighlight: MessageSearchHighlight?
    var selectionAppearance: ChatRowSelectionAppearance = .unselected
    /// A hairline along the row's bottom edge from the text column (M-21).
    var showsSeparator = false

    private var rowStatus: ChatRowStatus? { ChatRowStatus.status(for: chat) }
    private var isOnInk: Bool { selectionAppearance.isOnInk }

    var body: some View {
        // The avatar is centered on the name and preview together (M-21).
        HStack(alignment: .center, spacing: MessagesLayout.chatRowAvatarTextSpacing) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: chat.sanitizedPictureURL,
                localImagePayload: chat.groupImagePayload,
                size: MessagesLayout.chatRowAvatarSize,
                isSelected: false
            )
            .overlay(alignment: .bottomTrailing) {
                if isPinned {
                    ChatAvatarPinBadge()
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    // While searching, the match is bold on a regular title, monochrome (M-43). The
                    // mark's primary ink would vanish on the ink selection, which keeps the plain title.
                    let highlight = isOnInk ? nil : titleHighlight
                    Text(SearchMatchHighlightStyle.sidebarMarking(chat.title, with: highlight, font: .body))
                        .font(highlight == nil ? .body.weight(.semibold) : .body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        // A truncated name stays readable in full on hover (M-43).
                        .help(chat.title)
                    // Precedence lives in `ChatRowStatus` so the badge and the row's
                    // destructive menu item are decided by one rule.
                    switch rowStatus {
                    case .groupLifecycle(let lifecycle) where lifecycle.sidebarBadgeLabel != nil:
                        GroupLifecycleBadge(lifecycle: lifecycle, isOnInk: isOnInk)
                    case .leaving:
                        LeavingGroupBadge(isOnInk: isOnInk)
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
                    .foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 4) {
                    previewText
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        // Always two lines' room, so every row has the same height (M-21).
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The marker describes the message on this line, so it only appears when the
                    // line is actually showing one — not beside a removal notice or a placeholder.
                    if searchResult == nil, chat.previewNotice(locale: locale) == nil {
                        ChatDeliveryStateIcon(state: chat.latestMessageDelivery, isOnInk: isOnInk)
                    }
                    // An unanswered invite takes this slot outright, the way the other clients
                    // read it: it is the one thing in the chat that is actually waiting on you,
                    // and a count beside it would offer messages the invite has not let you open.
                    if rowStatus == .pendingInvite {
                        PendingInviteBadge(isOnInk: isOnInk)
                    } else if chat.hasUnread {
                        // The three unread signals share `fillPrimary` with `UnreadCountBadge`: a
                        // row can show the mention pill next to the count, and one of them in a
                        // different fill would read as a different kind of thing than the other.
                        // On the ink selection all of them swap to the paired content color, so
                        // unread stays visible whether or not the chat is open (M-21).
                        if chat.hasMention {
                            Image(systemName: "at")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isOnInk ? WNColor.fillPrimary : WNColor.fillContentPrimary)
                                .frame(width: 19, height: 19)
                                .background(Circle().fill(isOnInk ? WNColor.fillContentPrimary : WNColor.fillPrimary))
                                .help(L10n.string("You were mentioned"))
                        }
                        if chat.unreadCount > 0 {
                            UnreadCountBadge(count: chat.unreadCount, isOnInk: isOnInk)
                        } else {
                            Circle()
                                .fill(isOnInk ? WNColor.fillContentPrimary : WNColor.fillPrimary)
                                .frame(width: 9, height: 9)
                                .accessibilityLabel(L10n.string("Marked unread"))
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
        // On the ink selection the title and every `.primary` / `.secondary` line beneath it resolve
        // against the paired content color, so they invert with the fill (M-22). The sidebar's own
        // emphasized-selection styling is kept out: the app draws the selection.
        .foregroundStyle(isOnInk ? AnyShapeStyle(WNColor.fillContentPrimary) : AnyShapeStyle(.primary))
        .environment(\.backgroundProminence, .standard)
        .overlay(alignment: .bottomTrailing) {
            if showsSeparator {
                GlassSeparator(axis: .horizontal)
                    .padding(
                        .leading,
                        MessagesLayout.chatRowAvatarSize + MessagesLayout.chatRowAvatarTextSpacing
                    )
            }
        }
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
        // A direct chat's title already names the sender (M-43).
        let prefix: Text =
            !chat.isDirect
            ? Text(verbatim: "\(searchResult.senderName): ").font(.callout.weight(.semibold)) : Text(verbatim: "")
        let snippet = searchResult.snippet.trimmedToWords()
        // The match in bold, monochrome (M-43); on the ink selection it keeps the row's inverted ink.
        let marked =
            isOnInk
            ? Text(snippet.leading) + Text(snippet.match).bold() + Text(snippet.trailing)
            : SearchMatchHighlightStyle.sidebarText(snippet)
        return prefix + marked
    }

    /// Recovers the sender prefix from the composed preview line rather than rebuilding it from
    /// `publishedSenderName`, because a user's private contact nickname may have been patched into
    /// the preview. A line of your own ("You: …") carries no attribution and stays one plain run.
    private static func attributedPreview(for chat: ChatItem) -> Text {
        let glyph: Text =
            chat.previewAttachmentKind.map { kind in
                Text(Image(systemName: kind.systemImageName)) + Text(verbatim: " ")
            } ?? Text(verbatim: "")

        guard let parts = chat.previewAttributionParts else {
            return glyph + Text(chat.preview)
        }
        return Text(verbatim: parts.senderName).font(.callout.weight(.semibold))
            + Text(verbatim: ": ")
            + glyph
            + Text(parts.body)
    }
}

private struct ChatDeliveryStateIcon: View {
    let state: ChatMessageDeliveryState
    /// On the ink selection the marks follow the row's inverted secondary color.
    var isOnInk = false

    private var markStyle: AnyShapeStyle {
        isOnInk ? AnyShapeStyle(.secondary) : AnyShapeStyle(WNColor.backgroundContentSecondary)
    }

    var body: some View {
        switch state {
        case .notApplicable:
            EmptyView()
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(markStyle)
                .help(L10n.string("Sending"))
        case .delivered:
            Image(systemName: "checkmark")
                .foregroundStyle(markStyle)
                .help(L10n.string("Delivered"))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(WNColor.intentionErrorContent)
                .help(L10n.string("Not delivered"))
        }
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
/// `fillPrimary` disc the unread count and the mention pill use.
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
    /// On the open chat's ink selection the disc and its glyph trade colors (M-22).
    var isOnInk = false

    var body: some View {
        Image(systemName: "plus")
            .font(.caption2.weight(.bold))
            .foregroundStyle(isOnInk ? WNColor.fillPrimary : WNColor.fillContentPrimary)
            .frame(width: 18, height: 18)
            .background(Circle().fill(isOnInk ? WNColor.fillContentPrimary : WNColor.fillPrimary))
            .accessibilityLabel(L10n.string("Invite pending"))
            .help(L10n.string("Invite pending"))
    }
}

struct LeavingGroupBadge: View {
    /// On the open chat's ink selection the capsule takes the row's inverted colors, as every
    /// other badge in the row does (M-22).
    var isOnInk = false

    var body: some View {
        Label(L10n.string("Leaving"), systemImage: "hourglass")
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(isOnInk ? WNColor.fillPrimary : WNColor.fillContentTertiary)
            .background(isOnInk ? WNColor.fillContentPrimary : WNColor.fillSecondary, in: Capsule())
            .overlay(Capsule().strokeBorder(isOnInk ? Color.clear : WNColor.borderTertiary, lineWidth: 1))
            .help(L10n.string("Leave request pending"))
    }
}

/// What a search runs on: the typed text and the drawer's view, with the tab's condition.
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
        searchResult: nil,
        selectionAppearance: .unselected,
        showsSeparator: false
    )
    .padding()
    .frame(width: 320)
    .environment(WorkspaceState.preview())
}

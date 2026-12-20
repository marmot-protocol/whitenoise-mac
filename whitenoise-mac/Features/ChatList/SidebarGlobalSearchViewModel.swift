import Foundation
import Observation

/// The Messages half of the one sidebar search (M-10, M-16, M-26): individual message matches for
/// the query the sidebar's search field holds, listed under the matching chats.
///
/// Owned by `AccountScope` so switching or signing out of an account tears down search tasks and
/// state automatically without a manual reset checklist. Runs `GlobalMessageSearchEngine.searchPage`
/// off the main actor with task cancellation as the staleness guard, loads older pages from MDK's
/// cursor as the list reaches its end, and leaves the chat list's filter, bulk selection and any
/// in-progress New Chat / New Group draft as they are.
@MainActor
@Observable
final class SidebarGlobalSearchViewModel {
    /// One page of matches for `query` below `cursor` (the newest page when `nil`).
    typealias SearchRunner =
        @MainActor (
            _ query: String,
            _ cursor: MessageSearchCursor?,
            _ checkCancellation: @escaping @Sendable () throws -> Void
        ) async throws -> GlobalMessageSearchPage

    var isFieldFocused = false
    private(set) var isActive = false
    private(set) var results: [GlobalMessageSearchResult] = [] {
        didSet {
            if results.isEmpty { resultsQuery = "" }
        }
    }
    /// The query `results` answer. While a newer query runs the older matches stay listed, and one
    /// opened then is highlighted for the words that found it, not the words still searching.
    private(set) var resultsQuery = ""
    private(set) var isSearching = false
    /// Where the next older page of `results` starts; `nil` once MDK holds no older match.
    private(set) var nextCursor: MessageSearchCursor?
    private(set) var isLoadingMore = false
    /// Why the next older page did not load. The listed matches stand and `nextCursor` is kept, so
    /// the end of the list says it is incomplete instead of reading as "no older matches".
    private(set) var loadMoreError: String?
    /// Older pages that failed in a row from the same cursor; a second failure offers a fresh search
    /// from the newest matches instead of the same retry.
    private(set) var loadMoreFailureCount = 0
    private(set) var error: String?
    /// Each new value asks the sidebar to put focus in its search field (`⇧⌘F`, `⌥⌘F`). `nil`
    /// until one is asked for, so a new account's model never takes focus on its own.
    private(set) var focusRequest: UUID?
    /// Search was opened with `⇧⌘F` over the New Chat / New Group composer: the sidebar shows the
    /// list and its search in front of the draft until the search is put away.
    private(set) var coversComposer = false
    var selectedResultID: String?

    var query = "" {
        didSet {
            guard isActive, query != oldValue else { return }
            scheduleSearch()
        }
    }

    var hasQuery: Bool {
        MessageSearchQuery.needle(from: query) != nil
    }

    /// Older matches remain to be loaded for the listed results.
    var hasMoreResults: Bool {
        !isSearching && error == nil && nextCursor != nil && loadMoreError == nil
    }

    /// The older page failed more than once: retrying the cursor again is unlikely to help, so the
    /// row offers a new search from the newest matches.
    var offersSearchAgain: Bool {
        loadMoreFailureCount > 1
    }

    /// `results` without senders blocked now: a block made after a page loaded (or while it was
    /// loading) drops their rows at once, and lifting it brings them back, without a new search.
    /// The section, selection and keyboard navigation all read this, never `results`.
    var visibleResults: [GlobalMessageSearchResult] {
        results.filter { !isBlockedSender($0.senderId) }
    }

    var showsResults: Bool {
        hasQuery && error == nil && !visibleResults.isEmpty
    }

    /// Whether the Messages section has anything to show: progress, a failure or matches.
    var hasSectionContent: Bool {
        hasQuery && (isSearching || error != nil || !visibleResults.isEmpty || hasMoreResults || loadMoreError != nil)
    }

    @ObservationIgnored private let searchRunner: SearchRunner?
    @ObservationIgnored private let isBlockedSender: @MainActor (String) -> Bool
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Readable so a test can await a page load rather than guess with yields.
    @ObservationIgnored private(set) var loadMoreTask: Task<Void, Never>?
    /// Readable so a test can wait for an open to finish rather than guess with yields.
    @ObservationIgnored private(set) var openResultTask: Task<Void, Never>?
    @ObservationIgnored private var searchSessionID = UUID()
    @ObservationIgnored private var lastVisibleGroupIds: Set<String>?

    /// `isBlockedSender` is read on every render, so it should read observable state (the account's
    /// block list) for a block to drop rows as it lands.
    init(
        debounce: Duration = .milliseconds(250),
        searchRunner: SearchRunner? = nil,
        isBlockedSender: @escaping @MainActor (String) -> Bool = { _ in false }
    ) {
        self.debounce = debounce
        self.searchRunner = searchRunner
        self.isBlockedSender = isBlockedSender
    }

    /// Puts focus in the sidebar search (`⇧⌘F`, `⌥⌘F`) without tearing down an active New Chat / New Group
    /// composer draft underneath (`⇧⌘F`, #1043).
    static func open(in workspace: WorkspaceState, globalSearch: SidebarGlobalSearchViewModel?) {
        if workspace.isNewChatComposerVisible {
            globalSearch?.coversComposer = true
        }
        globalSearch?.activate(initialQuery: workspace.searchText)
        globalSearch?.focusRequest = UUID()
    }

    /// The composer the search covered has closed (a chat or result opened): nothing is covered
    /// any more, and New Chat starts a draft again.
    func releaseComposerCover() {
        coversComposer = false
    }

    /// Puts the covering search away so the composer and its draft are back in view (New Chat,
    /// ⌘N or a profile link while `⇧⌘F` covers the composer). The draft itself is never touched.
    static func uncoverComposer(in workspace: WorkspaceState, globalSearch: SidebarGlobalSearchViewModel?) {
        // Opening a result closes the composer and clears its draft fields. Those changes can
        // arrive before the sidebar observes the close; keep the search beside the opened chat.
        guard workspace.isNewChatComposerVisible, let globalSearch, globalSearch.coversComposer else { return }
        workspace.searchText = ""
        globalSearch.dismiss()
    }

    func activate(initialQuery: String? = nil) {
        let trimmedInitial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isActive {
            openResultTask?.cancel()
            openResultTask = nil
            searchSessionID = UUID()
            isActive = true
            error = nil
            if let trimmedInitial, !trimmedInitial.isEmpty {
                if query != trimmedInitial {
                    query = trimmedInitial
                } else {
                    scheduleSearch()
                }
            } else if hasQuery {
                scheduleSearch()
            }
        } else if let trimmedInitial, !trimmedInitial.isEmpty, query != trimmedInitial {
            query = trimmedInitial
        }
    }

    func dismiss() {
        searchTask?.cancel()
        searchTask = nil
        cancelLoadMore()
        openResultTask?.cancel()
        openResultTask = nil
        searchSessionID = UUID()
        isActive = false
        coversComposer = false
        query = ""
        results = []
        isSearching = false
        error = nil
        selectedResultID = nil
        lastVisibleGroupIds = nil
    }

    func stop() {
        dismiss()
        lastVisibleGroupIds = nil
    }

    func invalidate(clearQuery: Bool, restartIfActive: Bool = false) {
        searchTask?.cancel()
        searchTask = nil
        cancelLoadMore()
        results = []
        selectedResultID = nil
        error = nil
        isSearching = false
        if clearQuery {
            query = ""
        } else if restartIfActive, isActive, hasQuery {
            scheduleSearch()
        }
    }

    /// Called when the set of visible active chat IDs changes (e.g., a chat is deleted, archived,
    /// or added). Pure recency reorderings leave membership unchanged and keep current results,
    /// selection, and scroll position untouched.
    func handleVisibleChatsChanged(visibleGroupIds: Set<String>) {
        if let lastVisibleGroupIds, lastVisibleGroupIds == visibleGroupIds {
            return
        }
        lastVisibleGroupIds = visibleGroupIds
        if isActive {
            invalidate(clearQuery: false, restartIfActive: true)
        }
    }

    /// Navigates to a selected search result within the originating search session so a slow open
    /// can never touch a newer search started after the user backed out. The results stay listed
    /// after a successful open, beside the chat it opened (M-26).
    func openResult(
        _ result: GlobalMessageSearchResult,
        query: String,
        onOpenFromCoveredComposer: @escaping @MainActor () -> Void = {},
        navigate: @escaping @MainActor (GlobalMessageSearchResult, String?) async -> GlobalMessageNavigationTarget?
    ) {
        openResultTask?.cancel()
        let originatingSessionID = searchSessionID
        let openedOverComposer = coversComposer
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchQuery = trimmed.isEmpty ? nil : trimmed
        openResultTask = Task { [weak self] in
            let target = await navigate(result, searchQuery)
            guard let self, !Task.isCancelled, self.searchSessionID == originatingSessionID, self.isActive else {
                return
            }
            self.openResultTask = nil
            if target != nil, openedOverComposer, self.coversComposer {
                // Selecting a different chat already closes the composer. A match in the current
                // chat skips that selection step, but still leaves the covered draft on success.
                onOpenFromCoveredComposer()
                self.releaseComposerCover()
            }
            // A failed open refreshes the results it came from, never a newer query's.
            if target == nil, self.query == query, !self.isSearching {
                self.invalidate(clearQuery: false, restartIfActive: true)
            }
        }
    }

    func retry() {
        guard isActive, hasQuery else { return }
        scheduleSearch(debounceOverride: .zero)
    }

    @discardableResult
    func moveSelection(down: Bool) -> Bool {
        guard showsResults else { return false }
        let ids = visibleResults.map(\.id)
        let target =
            down
            ? GlobalMessageSearchSelection.next(after: selectedResultID, in: ids)
            : GlobalMessageSearchSelection.previous(before: selectedResultID, in: ids)
        guard let target else { return false }
        selectedResultID = target
        return true
    }

    func selectedResult() -> GlobalMessageSearchResult? {
        guard showsResults, let selectedResultID else { return nil }
        return visibleResults.first { $0.id == selectedResultID }
    }

    /// Loads the next older page of matches for the listed query (the list reached its end). A page
    /// lands only while the query, the search session and the cursor it started from are current;
    /// any change cancels it.
    func loadMore() {
        guard isActive, !isSearching, error == nil, loadMoreError == nil, loadMoreTask == nil,
            let cursor = nextCursor, let searchRunner
        else { return }
        let currentQuery = query
        let sessionID = searchSessionID
        isLoadingMore = true
        loadMoreTask = Task { [weak self] in
            do {
                let page = try await searchRunner(currentQuery, cursor) {
                    try Task.checkCancellation()
                }
                guard let self, !Task.isCancelled,
                    self.isCurrent(query: currentQuery, session: sessionID, cursor: cursor)
                else { return }
                let listed = Set(self.results.map(\.id))
                let fresh = page.results.filter { !listed.contains($0.id) }
                // An empty append still runs `results`' `didSet`, which would clear `resultsQuery`
                // while matches are still to come; a page with nothing new leaves `results` alone.
                if !fresh.isEmpty {
                    self.results.append(contentsOf: fresh)
                    // `isCurrent` guarantees this is the listed query, so restating it also mends
                    // a clear from an earlier empty first page.
                    self.resultsQuery = currentQuery
                }
                self.nextCursor = page.nextCursor
                self.loadMoreFailureCount = 0
                self.isLoadingMore = false
                self.loadMoreTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled,
                    self.isCurrent(query: currentQuery, session: sessionID, cursor: cursor)
                else { return }
                // The listed matches stand and the cursor is kept for a retry. A transient failure
                // (storage closed, I/O) loads on the next try; one that repeats (MDK no longer
                // holds the cursor row) is offered a fresh search instead (`offersSearchAgain`).
                self.loadMoreError = UserFacingError.message(for: error)
                self.loadMoreFailureCount += 1
                self.isLoadingMore = false
                self.loadMoreTask = nil
            }
        }
    }

    /// Tries the older page that failed again, from the same cursor.
    func retryLoadMore() {
        guard loadMoreError != nil else { return }
        loadMoreError = nil
        loadMore()
    }

    private func isCurrent(query currentQuery: String, session: UUID, cursor: MessageSearchCursor) -> Bool {
        isActive && query == currentQuery && searchSessionID == session && nextCursor == cursor
    }

    private func cancelLoadMore() {
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        nextCursor = nil
        loadMoreError = nil
        loadMoreFailureCount = 0
    }

    private func scheduleSearch(debounceOverride: Duration? = nil) {
        searchTask?.cancel()
        searchTask = nil
        cancelLoadMore()
        error = nil

        let currentQuery = query
        guard MessageSearchQuery.needle(from: currentQuery) != nil else {
            results = []
            selectedResultID = nil
            isSearching = false
            return
        }

        guard let searchRunner else {
            results = []
            selectedResultID = nil
            isSearching = false
            return
        }

        // The previous query's matches stay listed until this one's arrive, so the section doesn't
        // collapse to a spinner on every keystroke.
        isSearching = true
        selectedResultID = nil
        let waitDuration = debounceOverride ?? debounce
        searchTask = Task { [weak self] in
            do {
                if waitDuration > .zero {
                    try await Task.sleep(for: waitDuration)
                }
                guard let self, !Task.isCancelled else { return }
                let page = try await searchRunner(currentQuery, nil) {
                    try Task.checkCancellation()
                }
                guard !Task.isCancelled, self.isActive, self.query == currentQuery else { return }
                let found = page.results
                self.results = found
                self.nextCursor = page.nextCursor
                self.resultsQuery = currentQuery
                self.isSearching = false
                self.error = nil
                self.searchTask = nil
                self.selectedResultID = GlobalMessageSearchSelection.reanchored(
                    self.selectedResultID,
                    in: found.map(\.id),
                    whileSearching: false
                )
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.isActive, self.query == currentQuery else { return }
                self.error = UserFacingError.message(for: error)
                self.results = []
                self.isSearching = false
                self.searchTask = nil
                self.selectedResultID = nil
            }
        }
    }
}

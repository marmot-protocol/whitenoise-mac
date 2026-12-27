import Foundation
import Observation

/// The Messages half of the one sidebar search (M-10, M-16, M-26): individual message matches for
/// the query and filters the sidebar holds, listed under the matching chats.
///
/// Owned by `AccountScope` so switching or signing out of an account tears down search tasks and
/// state automatically without a manual reset checklist. Runs `GlobalMessageSearchEngine.searchPage`
/// off the main actor with task cancellation and request-identity checks as staleness guards, loads
/// older pages from MDK's cursor as the list reaches its end, revalidates rows before opening them
/// so deleted or expired messages never reopen from stale results, and leaves the chat list's
/// filter, bulk selection and any in-progress New Chat / New Group draft as they are.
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

    /// One page of matches for `request` (optional text plus optional chat, sender, and date
    /// filters) below `cursor` (the newest page when `nil`).
    typealias FilteredSearchRunner =
        @MainActor (
            _ request: MessageSearchRequest,
            _ cursor: MessageSearchCursor?,
            _ checkCancellation: @escaping @Sendable () throws -> Void
        ) async throws -> GlobalMessageSearchPage

    /// Verifies that a listed result still exists and remains admissible right before opening it.
    typealias ResultValidator =
        @MainActor (
            _ result: GlobalMessageSearchResult,
            _ checkCancellation: @escaping @Sendable () throws -> Void
        ) async throws -> Bool

    /// Loads the non-blocked member options for a filtered chat so every group member is selectable
    /// in the Sender menu even before Chat Info has been opened.
    typealias GroupSenderLoader =
        @MainActor (_ groupIdHex: String) async throws -> [MessageSearchSenderOption]

    var isFieldFocused = false
    private(set) var isActive = false
    private(set) var results: [GlobalMessageSearchResult] = [] {
        didSet {
            if results.isEmpty { resultsRequest = MessageSearchRequest() }
        }
    }
    /// The query and filters `results` answer. While a newer request runs the older matches stay
    /// listed, and one opened then is highlighted for the words that found it, not words still
    /// searching.
    private(set) var resultsRequest = MessageSearchRequest() {
        didSet {
            if resultsRequest != oldValue {
                openResultError = nil
                failedOpenResult = nil
            }
        }
    }
    var resultsQuery: String { resultsRequest.query }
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
    /// Transient failure while revalidating a clicked result before opening it; keeps the row in
    /// place so the reader can retry rather than silently dropping a valid match.
    private(set) var openResultError: String?
    private(set) var failedOpenResult: GlobalMessageSearchResult?
    /// Each new value asks the sidebar to put focus in its search field (`⇧⌘F`, `⌥⌘F`). `nil`
    /// until one is asked for, so a new account's model never takes focus on its own.
    private(set) var focusRequest: UUID?
    /// Search was opened with `⇧⌘F` over the New Chat / New Group composer: the sidebar shows the
    /// list and its search in front of the draft until the search is put away.
    private(set) var coversComposer = false
    var selectedResultID: String?
    /// Member options loaded for the currently selected chat filter, if any.
    private(set) var selectedChatSenderOptions: [MessageSearchSenderOption] = []

    var query = "" {
        didSet {
            guard isActive, query != oldValue else { return }
            scheduleSearch()
        }
    }

    var filters = MessageSearchFilters.none {
        didSet {
            let normalized = filters.normalized(calendar: calendar)
            if filters != normalized {
                filters = normalized
                return
            }
            guard filters != oldValue else { return }
            let chatFilterChanged = filters.normalizedGroupIdHex != oldValue.normalizedGroupIdHex
            if !isActive {
                guard !filters.isEmpty else {
                    if chatFilterChanged { reloadSelectedChatSenders(for: nil) }
                    return
                }
                openResultTask?.cancel()
                openResultTask = nil
                searchSessionID = UUID()
                isActive = true
                error = nil
                openResultError = nil
                failedOpenResult = nil
            }
            // Activate and mint `searchSessionID` before launching sender loading so the
            // completion matches the active session instead of being dropped as stale.
            if chatFilterChanged {
                reloadSelectedChatSenders(for: filters.normalizedGroupIdHex)
            }
            scheduleSearch(debounceOverride: .zero)
        }
    }

    var hasQuery: Bool {
        MessageSearchQuery.needle(from: query) != nil
    }

    var hasActiveFilters: Bool {
        !filters.isEmpty
    }

    var hasCriteria: Bool {
        hasQuery || hasActiveFilters
    }

    var currentRequest: MessageSearchRequest {
        MessageSearchRequest(query: query, filters: filters)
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
        hasCriteria && error == nil && !visibleResults.isEmpty
    }

    /// Whether the Messages section has anything to show: progress, a failure or matches.
    var hasSectionContent: Bool {
        hasCriteria
            && (isSearching || error != nil || openResultError != nil || !visibleResults.isEmpty
                || hasMoreResults || loadMoreError != nil)
    }

    @ObservationIgnored private let searchRunner: FilteredSearchRunner?
    @ObservationIgnored private let isBlockedSender: @MainActor (String) -> Bool
    @ObservationIgnored private let validateResult: ResultValidator?
    @ObservationIgnored private let groupSenderLoader: GroupSenderLoader?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Readable so a test can await a page load rather than guess with yields.
    @ObservationIgnored private(set) var loadMoreTask: Task<Void, Never>?
    /// Readable so a test can wait for an open to finish rather than guess with yields.
    @ObservationIgnored private(set) var openResultTask: Task<Void, Never>?
    @ObservationIgnored private var senderOptionsTask: Task<Void, Never>?
    @ObservationIgnored private var searchSessionID = UUID()
    @ObservationIgnored private var lastVisibleGroupIds: Set<String>?

    /// `isBlockedSender` is read on every render, so it should read observable state (the account's
    /// block list) for a block to drop rows as it lands.
    convenience init(
        debounce: Duration = .milliseconds(250),
        searchRunner: SearchRunner? = nil,
        isBlockedSender: @escaping @MainActor (String) -> Bool = { _ in false }
    ) {
        self.init(
            debounce: debounce,
            filteredSearchRunner: searchRunner.map { runner in
                { request, cursor, checkCancellation in
                    try await runner(request.query, cursor, checkCancellation)
                }
            },
            isBlockedSender: isBlockedSender
        )
    }

    init(
        debounce: Duration = .milliseconds(250),
        filteredSearchRunner: FilteredSearchRunner?,
        isBlockedSender: @escaping @MainActor (String) -> Bool = { _ in false },
        validateResult: ResultValidator? = nil,
        groupSenderLoader: GroupSenderLoader? = nil,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.debounce = debounce
        self.searchRunner = filteredSearchRunner
        self.isBlockedSender = isBlockedSender
        self.validateResult = validateResult
        self.groupSenderLoader = groupSenderLoader
        self.calendar = calendar
        self.now = now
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

    func setChatFilter(_ groupIdHex: String?) {
        var next = filters
        next.groupIdHex = groupIdHex
        filters = next
    }

    func setSenderFilter(_ senderAccountIdHex: String?) {
        var next = filters
        next.senderAccountIdHex = senderAccountIdHex
        filters = next
    }

    func setDateRangeFilter(_ dateRange: MessageSearchDateRange?) {
        var next = filters
        next.dateRange = dateRange?.normalized(calendar: calendar)
        filters = next
    }

    func clearFilters() {
        guard !filters.isEmpty else { return }
        filters = .none
    }

    func activate(initialQuery: String? = nil) {
        let trimmedInitial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isActive {
            openResultTask?.cancel()
            openResultTask = nil
            searchSessionID = UUID()
            isActive = true
            error = nil
            if let groupIdHex = filters.normalizedGroupIdHex {
                reloadSelectedChatSenders(for: groupIdHex)
            }
            if let trimmedInitial, !trimmedInitial.isEmpty {
                if query != trimmedInitial {
                    query = trimmedInitial
                } else {
                    scheduleSearch()
                }
            } else if hasCriteria {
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
        senderOptionsTask?.cancel()
        senderOptionsTask = nil
        selectedChatSenderOptions = []
        searchSessionID = UUID()
        isActive = false
        coversComposer = false
        query = ""
        filters = .none
        results = []
        isSearching = false
        error = nil
        openResultError = nil
        failedOpenResult = nil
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
        openResultError = nil
        failedOpenResult = nil
        isSearching = false
        if clearQuery {
            query = ""
            filters = .none
        } else if restartIfActive, isActive, hasCriteria {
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
        if let filteredGroupId = filters.normalizedGroupIdHex,
            !visibleGroupIds.contains(filteredGroupId)
        {
            results = []
            selectedResultID = nil
            var next = filters
            next.groupIdHex = nil
            filters = next
            return
        }
        if isActive {
            invalidate(clearQuery: false, restartIfActive: true)
        }
    }

    /// Navigates to a selected search result within the originating search session so a slow open
    /// can never touch a newer search started after the user backed out. Revalidates that the
    /// message has not been deleted, hidden, blocked, or retention-expired before switching chats;
    /// confirmed stale rows are dropped without opening, while transient read errors keep the row
    /// in place with a retryable error. The filtered results stay listed after a successful open,
    /// beside the chat it opened (M-26).
    func openResult(
        _ result: GlobalMessageSearchResult,
        query: String,
        onOpenFromCoveredComposer: @escaping @MainActor () -> Void = {},
        navigate: @escaping @MainActor (GlobalMessageSearchResult, String?) async -> GlobalMessageNavigationTarget?
    ) {
        openResultTask?.cancel()
        openResultError = nil
        failedOpenResult = nil
        let originatingSessionID = searchSessionID
        // Bind failed-open recovery to the request that produced the listed results, not a newer
        // in-flight `currentRequest` that has not replaced `results` yet.
        let originatingRequest = resultsRequest
        let openedOverComposer = coversComposer
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchQuery = trimmed.isEmpty ? nil : trimmed
        openResultTask = Task { [weak self] in
            guard let self else { return }
            let validation = await self.verifyResultBeforeOpening(result)
            guard !Task.isCancelled, self.searchSessionID == originatingSessionID, self.isActive else {
                return
            }
            switch validation {
            case .admissible:
                break
            case .cancelled:
                return
            case .inadmissible:
                self.openResultTask = nil
                guard self.resultsRequest == originatingRequest else { return }
                self.dropStaleResult(result.id)
                return
            case .failed(let message):
                self.openResultTask = nil
                guard self.resultsRequest == originatingRequest else { return }
                self.openResultError = message
                self.failedOpenResult = result
                return
            }

            let target = await navigate(result, searchQuery)
            guard !Task.isCancelled, self.searchSessionID == originatingSessionID, self.isActive else {
                return
            }
            self.openResultTask = nil
            if target != nil, openedOverComposer, self.coversComposer {
                // Selecting a different chat already closes the composer. A match in the current
                // chat skips that selection step, but still leaves the covered draft on success.
                onOpenFromCoveredComposer()
                self.releaseComposerCover()
            }
            // A failed open refreshes only the request whose listed results it came from, never a
            // newer search or pagination state that landed while navigation was in flight.
            if target == nil,
                self.currentRequest == originatingRequest,
                self.resultsRequest == originatingRequest,
                !self.isSearching
            {
                self.invalidate(clearQuery: false, restartIfActive: true)
            }
        }
    }

    /// Retries opening `failedOpenResult` only if `result` is still the active failed result
    /// belonging to the currently listed `results`. Prevents a stale Retry button action from
    /// reopening an obsolete match after a newer search replaces `results`.
    func retryFailedOpen(
        _ result: GlobalMessageSearchResult,
        open: @MainActor (GlobalMessageSearchResult) -> Void
    ) {
        guard failedOpenResult?.id == result.id,
            results.contains(where: { $0.id == result.id })
        else { return }
        open(result)
    }

    func retry() {
        guard isActive, hasCriteria else { return }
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

    /// Loads the next older page of matches for the listed query and filters (the list reached its
    /// end). A page lands only while the query, filters, search session and cursor it started from
    /// are current; any change cancels it.
    func loadMore() {
        guard isActive, !isSearching, error == nil, loadMoreError == nil, loadMoreTask == nil,
            let cursor = nextCursor, let searchRunner
        else { return }
        let request = currentRequest
        let sessionID = searchSessionID
        isLoadingMore = true
        loadMoreTask = Task { [weak self] in
            do {
                let page = try await searchRunner(request, cursor) {
                    try Task.checkCancellation()
                }
                guard let self, !Task.isCancelled,
                    self.isCurrent(request: request, session: sessionID, cursor: cursor)
                else { return }
                let listed = Set(self.results.map(\.id))
                let fresh = page.results.filter { !listed.contains($0.id) }
                // An empty append still runs `results`' `didSet`, which would clear `resultsRequest`
                // while matches are still to come; a page with nothing new leaves `results` alone.
                if !fresh.isEmpty {
                    self.results.append(contentsOf: fresh)
                    // `isCurrent` guarantees this is the listed request, so restating it also mends
                    // a clear from an earlier empty first page.
                    self.resultsRequest = request
                }
                self.nextCursor = page.nextCursor
                self.loadMoreFailureCount = 0
                self.isLoadingMore = false
                self.loadMoreTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled,
                    self.isCurrent(request: request, session: sessionID, cursor: cursor)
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

    private enum ResultValidationOutcome {
        case admissible
        case inadmissible
        case cancelled
        case failed(String)
    }

    private func verifyResultBeforeOpening(_ result: GlobalMessageSearchResult) async -> ResultValidationOutcome {
        if isBlockedSender(result.senderId) { return .inadmissible }
        if MessageSearchQuery.isRetentionExpired(expiresAt: result.retentionExpiresAt, now: now()) {
            return .inadmissible
        }
        guard let validateResult else { return .admissible }
        do {
            let admissible = try await validateResult(result) {
                try Task.checkCancellation()
            }
            return admissible ? .admissible : .inadmissible
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(UserFacingError.message(for: error))
        }
    }

    private func dropStaleResult(_ resultID: String) {
        if selectedResultID == resultID {
            selectedResultID = nil
        }
        results.removeAll { $0.id == resultID }
    }

    private func reloadSelectedChatSenders(for groupIdHex: String?) {
        senderOptionsTask?.cancel()
        senderOptionsTask = nil
        selectedChatSenderOptions = []
        guard let groupIdHex, let groupSenderLoader else { return }
        let sessionID = searchSessionID
        senderOptionsTask = Task { [weak self] in
            do {
                let loaded = try await groupSenderLoader(groupIdHex)
                guard let self, !Task.isCancelled,
                    self.searchSessionID == sessionID,
                    self.filters.normalizedGroupIdHex == groupIdHex
                else { return }
                self.selectedChatSenderOptions = loaded
                self.senderOptionsTask = nil
            } catch {
                guard let self, !Task.isCancelled,
                    self.searchSessionID == sessionID,
                    self.filters.normalizedGroupIdHex == groupIdHex
                else { return }
                self.senderOptionsTask = nil
            }
        }
    }

    private func isCurrent(request: MessageSearchRequest, session: UUID, cursor: MessageSearchCursor) -> Bool {
        isActive && currentRequest == request && searchSessionID == session && nextCursor == cursor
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
        openResultError = nil
        failedOpenResult = nil

        let request = currentRequest
        let sessionID = searchSessionID
        guard !request.isEmpty else {
            results = []
            resultsRequest = MessageSearchRequest(query: "", filters: .none)
            selectedResultID = nil
            isSearching = false
            return
        }

        guard let searchRunner else {
            results = []
            resultsRequest = MessageSearchRequest(query: "", filters: .none)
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
                let page = try await searchRunner(request, nil) {
                    try Task.checkCancellation()
                }
                guard !Task.isCancelled, self.isActive,
                    self.searchSessionID == sessionID,
                    self.currentRequest == request
                else { return }
                let found = page.results
                self.results = found
                self.nextCursor = page.nextCursor
                self.resultsRequest = request
                self.openResultError = nil
                self.failedOpenResult = nil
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
                guard let self, !Task.isCancelled, self.isActive,
                    self.searchSessionID == sessionID,
                    self.currentRequest == request
                else { return }
                self.error = UserFacingError.message(for: error)
                self.results = []
                self.resultsRequest = MessageSearchRequest(query: "", filters: .none)
                self.openResultError = nil
                self.failedOpenResult = nil
                self.isSearching = false
                self.searchTask = nil
                self.selectedResultID = nil
            }
        }
    }
}

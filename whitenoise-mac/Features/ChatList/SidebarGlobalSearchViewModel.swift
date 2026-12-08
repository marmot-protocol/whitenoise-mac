import Foundation
import Observation

/// The Messages half of the one sidebar search (M-10, M-16, M-26): individual message matches for
/// the query the sidebar's search field holds, listed under the matching chats.
///
/// Owned by `AccountScope` so switching or signing out of an account tears down search tasks and
/// state automatically without a manual reset checklist. Runs `GlobalMessageSearchEngine.search`
/// off the main actor with task cancellation as the staleness guard, keeps a truthful 50-match cap
/// indicator, and leaves the chat list's filter, bulk selection and any in-progress New Chat / New
/// Group draft as they are.
@MainActor
@Observable
final class SidebarGlobalSearchViewModel {
    typealias SearchRunner =
        @MainActor (_ query: String, _ checkCancellation: @escaping @Sendable () throws -> Void) async throws ->
        [GlobalMessageSearchResult]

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
        !GlobalMessageSearchText.tokens(in: query).isEmpty
    }

    /// Truthful limit notice: `GlobalMessageSearchEngine.search` caps output at 50 newest matches.
    var isTruncated: Bool {
        !isSearching && error == nil && results.count >= GlobalMessageSearchEngine.resultLimit
    }

    var showsResults: Bool {
        hasQuery && error == nil && !results.isEmpty
    }

    /// Whether the Messages section has anything to show: progress, a failure or matches.
    var hasSectionContent: Bool {
        hasQuery && (isSearching || error != nil || !results.isEmpty)
    }

    @ObservationIgnored private let searchRunner: SearchRunner?
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Readable so a test can wait for an open to finish rather than guess with yields.
    @ObservationIgnored private(set) var openResultTask: Task<Void, Never>?
    @ObservationIgnored private var searchSessionID = UUID()
    @ObservationIgnored private var lastVisibleGroupIds: Set<String>?

    init(
        debounce: Duration = .milliseconds(250),
        searchRunner: SearchRunner? = nil
    ) {
        self.debounce = debounce
        self.searchRunner = searchRunner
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
        let ids = results.map(\.id)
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
        return results.first { $0.id == selectedResultID }
    }

    private func scheduleSearch(debounceOverride: Duration? = nil) {
        searchTask?.cancel()
        searchTask = nil
        error = nil

        let currentQuery = query
        guard !GlobalMessageSearchText.tokens(in: currentQuery).isEmpty else {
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
                let found = try await searchRunner(currentQuery) {
                    try Task.checkCancellation()
                }
                guard !Task.isCancelled, self.isActive, self.query == currentQuery else { return }
                self.results = found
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

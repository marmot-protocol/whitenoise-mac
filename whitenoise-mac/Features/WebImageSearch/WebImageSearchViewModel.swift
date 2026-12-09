//
//  WebImageSearchViewModel.swift
//  whitenoise-mac
//
//  Finding a picture on the web for an avatar: the query, the pages of results, and the one the
//  person is holding before they commit to it.
//

import Foundation
import Observation

/// The state behind `WebImageSearchSheet`, shared by every picker that offers **Find image on
/// web** — a profile picture, a group's picture in chat info, and the picture a new group is
/// founded with.
///
/// It owns the search and nothing after it. Choosing a result only moves the selection; what
/// **Next** does with it (crop, then save to an account, a group, or a draft) belongs to whoever
/// presented the sheet. One instance lives for one presentation of the sheet, so closing it is
/// what forgets the query, the results and the selection.
///
/// Staleness is handled by cancelling tasks rather than with a generation counter: a new search
/// cancels the search and page load it replaces, and a cancelled task never writes its answer.
@MainActor
@Observable
final class WebImageSearchViewModel {
    /// What the result area shows when there is no grid of results to draw.
    enum Phase: Equatable {
        /// Nothing has been searched for in this visit, or the field was emptied.
        case idle
        /// The first page of a query is on its way.
        case searching
        /// A query has an answer, which may be no results at all.
        case loaded
        /// The first page failed. The message is already user-facing.
        case failed(String)
    }

    /// How many columns the grid lays out. The keyboard moves the selection a row at a time by
    /// this much, so the view and the model agree on it here.
    nonisolated static let columnCount = 4

    var query = ""
    private(set) var phase: Phase = .idle
    private(set) var results: [GroupImageSearchResult] = []
    /// The trimmed query `results` answers, or `nil` while nothing has been answered.
    ///
    /// What separates "nothing found" from "nothing searched for yet": an empty grid under a
    /// non-empty field is also what shows while the first query is still being typed.
    var answeredQuery: String? { phase == .loaded ? submittedQuery : nil }
    private var submittedQuery: String?
    private(set) var hasMorePages = false
    private(set) var isLoadingMorePages = false
    /// Why the last attempt at the next page failed. The results already shown stay.
    private(set) var pagingError: String?
    /// The result the person is holding. Kept across searches: re-searching to check one more
    /// idea must not throw away an answer already found, because only **Next** commits.
    private(set) var selection: GroupImageSearchResult?

    @ObservationIgnored private let client: any GroupImageSearchClient
    @ObservationIgnored private var nextPage = 1
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?

    init(client: any GroupImageSearchClient) {
        self.client = client
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSearch: Bool {
        !trimmedQuery.isEmpty
    }

    var isSearching: Bool {
        phase == .searching
    }

    /// Whether the empty grid is answering the query in the field, rather than one typed over.
    var hasAnsweredCurrentQuery: Bool {
        answeredQuery != nil && answeredQuery == trimmedQuery
    }

    // MARK: - Searching

    /// Clears the result grid and cancels pending pages without submitting any text.
    /// A held selection stays available for Next, just as it does across searches.
    func clearResults() {
        cancel()
        results = []
        submittedQuery = nil
        hasMorePages = false
        pagingError = nil
        phase = .idle
    }

    /// Capture the field at submission, before a later keystroke can change it.
    @discardableResult
    func search() -> Task<Void, Never>? {
        startSearch(trimmedQuery)
    }

    private func startSearch(_ query: String) -> Task<Void, Never>? {
        clearResults()
        guard !query.isEmpty else { return nil }
        submittedQuery = query
        phase = .searching

        let client = client
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let page = try await client.searchImages(query: query, page: 1)
                guard !Task.isCancelled, let self else { return }
                self.results = Self.unique(page.results)
                self.hasMorePages = page.hasMorePages
                self.nextPage = page.page + 1
                self.phase = .loaded
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.phase = .failed(UserFacingError.message(for: error))
            }
        }
        searchTask = task
        return task
    }

    /// Appends the next page of the answered query. Does nothing while a page is already on its
    /// way, after the last page, or before the first page has arrived.
    func loadNextPage() async {
        guard phase == .loaded, hasMorePages, !isLoadingMorePages, let query = answeredQuery else { return }

        isLoadingMorePages = true
        pagingError = nil
        let page = nextPage
        let client = client
        let task = Task { [weak self] in
            do {
                let next = try await client.searchImages(query: query, page: page)
                guard !Task.isCancelled, let self else { return }
                let known = Set(self.results.map(\.id))
                self.results += Self.unique(next.results).filter { !known.contains($0.id) }
                self.hasMorePages = next.hasMorePages
                self.nextPage = next.page + 1
                self.isLoadingMorePages = false
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.pagingError = UserFacingError.message(for: error)
                self.isLoadingMorePages = false
            }
        }
        pageTask = task
        await task.value
    }

    /// Repeats whatever failed: the first page, or the next one.
    func retry() async {
        if case .failed = phase, let submittedQuery {
            await startSearch(submittedQuery)?.value
        } else if pagingError != nil {
            await loadNextPage()
        }
    }

    /// Stops any search still on its way. The sheet calls this when it goes away.
    func cancel() {
        searchTask?.cancel()
        pageTask?.cancel()
        searchTask = nil
        pageTask = nil
        isLoadingMorePages = false
        if phase == .searching {
            phase = .idle
        }
    }

    // MARK: - Choosing

    /// Takes the selection, or drops it when the result already holding it is chosen again.
    /// Nothing is downloaded here; that waits for **Next**.
    func select(_ result: GroupImageSearchResult) {
        selection = selection == result ? nil : result
    }

    /// Moves the selection through the grid from the keyboard: `offset` is ±1 for a column and
    /// ±`columnCount` for a row. With nothing selected, any move lands on the first result.
    /// Returns whether the selection moved, so an arrow at the grid's edge can fall through.
    @discardableResult
    func moveSelection(by offset: Int) -> Bool {
        guard !results.isEmpty else { return false }
        guard let selection, let index = results.firstIndex(of: selection) else {
            self.selection = results[0]
            return true
        }
        let target = index + offset
        guard results.indices.contains(target) else { return false }
        self.selection = results[target]
        return true
    }

    private static func unique(_ results: [GroupImageSearchResult]) -> [GroupImageSearchResult] {
        var seen = Set<String>()
        return results.filter { seen.insert($0.id).inserted }
    }
}

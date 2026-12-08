//
//  WebImageSearchViewModelTests.swift
//  whitenoise-macTests
//

import Foundation
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The shared web image search behind every avatar picker: what it asks for, how it pages, what
/// it shows when a search fails, and the selection it holds until **Next**.
@MainActor
struct WebImageSearchViewModelTests {

    // MARK: - Query

    @Test func anEmptyQueryNeverReachesTheService() async {
        let client = FakeGroupImageSearchClient(results: [Self.result("a")])
        let model = WebImageSearchViewModel(client: client)

        model.query = "   "
        await model.search()?.value

        #expect(await client.requests.isEmpty)
        #expect(model.phase == .idle)
        #expect(!model.canSearch)
    }

    @Test func aSearchSendsTheTrimmedQueryForTheFirstPage() async {
        let client = FakeGroupImageSearchClient(results: [Self.result("a"), Self.result("b")])
        let model = WebImageSearchViewModel(client: client)

        model.query = "  marmot  "
        let submitted = model.search()
        model.query = "private draft"
        await submitted?.value

        #expect(await client.requests == [.init(query: "marmot", page: 1)])
        #expect(model.results.map(\.id) == ["a", "b"])
        #expect(model.phase == .loaded)
        #expect(model.answeredQuery == "marmot")
    }

    /// A search that came back with nothing has to say so, and the field cannot say it: a
    /// half-typed query is non-empty too.
    @Test func aSearchThatFindsNothingAnswersOnlyTheQueryItRan() async {
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: []))

        #expect(!model.hasAnsweredCurrentQuery)

        model.query = "marmot"
        await model.search()?.value

        #expect(model.results.isEmpty)
        #expect(model.hasAnsweredCurrentQuery)

        // Typing on: the empty grid no longer answers what is in the field.
        model.query = "marmot h"

        #expect(!model.hasAnsweredCurrentQuery)
    }

    @Test func emptyingTheFieldAndSearchingClearsTheResults() async {
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: [Self.result("a")]))

        model.query = "marmot"
        await model.search()?.value
        model.query = ""
        await model.search()?.value

        #expect(model.results.isEmpty)
        #expect(model.answeredQuery == nil)
        #expect(model.phase == .idle)
    }

    @Test func clearingTheSearchFieldCancelsItsRequestAndKeepsTheHeldPicture() async throws {
        let client = GatedImageSearchClient()
        let model = WebImageSearchViewModel(client: client)
        model.query = "mountain"
        let initial = model.search()
        await client.waitForRequests(1)
        await client.answer(query: "mountain", with: [Self.result("selected")])
        await initial?.value
        let held = try #require(model.results.first)
        model.select(held)

        model.query = "marmot"
        let search = model.search()
        await client.waitForRequests(2)
        var isShowingSearch = false
        let sheet = WebImageSearchSheet(model: model, onCancel: {}, onNext: { _ in }) {
            EmptyView()
        } sources: {
            EmptyView()
        }
        .onAppear { isShowingSearch = true }
        let host = HostedViewWindow(sheet, size: CGSize(width: 620, height: 600))
        defer { host.close() }
        #expect(await host.settle { isShowingSearch })

        model.query = ""
        #expect(await host.settle { model.phase == .idle })
        await client.answer(query: "marmot", with: [Self.result("late")])
        await search?.value

        #expect(model.results.isEmpty)
        #expect(model.phase == .idle)
        #expect(model.answeredQuery == nil)
        #expect(model.selection == held)
        #expect(await client.requestCount == 2)
    }

    /// Last request wins: a slow earlier search that resolves after a newer one must not replace
    /// the newer one's results.
    @Test func aSupersededSearchDoesNotOverwriteTheNewerOne() async {
        let client = GatedImageSearchClient()
        let model = WebImageSearchViewModel(client: client)

        model.query = "slow"
        let slow = model.search()
        await client.waitForRequests(1)

        model.query = "fast"
        let fast = model.search()
        await client.waitForRequests(2)

        await client.answer(query: "fast", with: [Self.result("fast-1")])
        await fast?.value
        await client.answer(query: "slow", with: [Self.result("slow-1")])
        await slow?.value

        #expect(model.results.map(\.id) == ["fast-1"])
        #expect(model.answeredQuery == "fast")
        #expect(model.phase == .loaded)
    }

    // MARK: - Paging

    @Test func nextPageAppendsAndStopsAtTheLastPage() async {
        let client = FakeGroupImageSearchClient(pages: [
            [Self.result("a"), Self.result("b")],
            [Self.result("c")],
        ])
        let model = WebImageSearchViewModel(client: client)

        model.query = "marmot"
        await model.search()?.value
        #expect(model.hasMorePages)

        model.query = "private draft"
        await model.loadNextPage()

        #expect(model.results.map(\.id) == ["a", "b", "c"])
        #expect(!model.hasMorePages)

        await model.loadNextPage()

        #expect(
            await client.requests == [
                .init(query: "marmot", page: 1),
                .init(query: "marmot", page: 2),
            ])
    }

    /// Openverse can hand the same image back on two pages; the grid keys tiles by id, so a
    /// repeat would be two tiles with one identity.
    @Test func aResultRepeatedOnTheNextPageIsShownOnce() async {
        let model = WebImageSearchViewModel(
            client: FakeGroupImageSearchClient(pages: [
                [Self.result("a"), Self.result("b")],
                [Self.result("b"), Self.result("c")],
            ]))

        model.query = "marmot"
        await model.search()?.value
        await model.loadNextPage()

        #expect(model.results.map(\.id) == ["a", "b", "c"])
    }

    @Test func noPageIsRequestedBeforeTheFirstOneArrives() async {
        let client = FakeGroupImageSearchClient(pages: [[Self.result("a")], [Self.result("b")]])
        let model = WebImageSearchViewModel(client: client)

        await model.loadNextPage()

        #expect(await client.requests.isEmpty)
    }

    /// A new search starts again from page 1 rather than going on from where the last one was.
    @Test func aNewSearchStartsFromTheFirstPage() async {
        let client = FakeGroupImageSearchClient(pages: [[Self.result("a")], [Self.result("b")]])
        let model = WebImageSearchViewModel(client: client)

        model.query = "marmot"
        await model.search()?.value
        await model.loadNextPage()
        model.query = "alpine"
        await model.search()?.value

        #expect(model.results.map(\.id) == ["a"])
        #expect(model.hasMorePages)
        #expect(await client.requests.last == .init(query: "alpine", page: 1))
    }

    // MARK: - Errors

    /// A search that *failed* answered nothing. The service being unreachable is not a spelling
    /// mistake, so the state is the failure with its message, not *No images*.
    @Test func aFailedSearchShowsTheErrorAndRetryRunsItAgain() async {
        let client = FakeGroupImageSearchClient(pages: [[Self.result("a")]], failingPages: [1])
        let model = WebImageSearchViewModel(client: client)

        model.query = "marmot"
        await model.search()?.value

        guard case .failed(let message) = model.phase else {
            Issue.record("expected a failed phase, got \(model.phase)")
            return
        }
        #expect(!message.isEmpty)
        #expect(!model.hasAnsweredCurrentQuery)
        #expect(model.results.isEmpty)

        model.query = "private draft"
        await model.retry()

        #expect(model.phase == .loaded)
        #expect(model.results.map(\.id) == ["a"])
        #expect(await client.requests == [.init(query: "marmot", page: 1), .init(query: "marmot", page: 1)])
    }

    /// A later page failing keeps everything already shown, and its retry asks for that page again.
    @Test func aFailedNextPageKeepsTheResultsAndRetriesThatPage() async {
        let client = FakeGroupImageSearchClient(
            pages: [[Self.result("a")], [Self.result("b")]],
            failingPages: [2]
        )
        let model = WebImageSearchViewModel(client: client)

        model.query = "marmot"
        await model.search()?.value
        await model.loadNextPage()

        #expect(model.pagingError != nil)
        #expect(model.phase == .loaded)
        #expect(model.results.map(\.id) == ["a"])
        #expect(!model.isLoadingMorePages)

        model.query = "private draft"
        await model.retry()

        #expect(model.pagingError == nil)
        #expect(model.results.map(\.id) == ["a", "b"])
        #expect(
            await client.requests == [
                .init(query: "marmot", page: 1),
                .init(query: "marmot", page: 2),
                .init(query: "marmot", page: 2),
            ])
    }

    @Test func cancellingASearchInFlightDropsItsAnswer() async {
        let client = GatedImageSearchClient()
        let model = WebImageSearchViewModel(client: client)

        model.query = "marmot"
        let search = model.search()
        await client.waitForRequests(1)

        model.cancel()
        await client.answer(query: "marmot", with: [Self.result("a")])
        await search?.value

        #expect(model.results.isEmpty)
        #expect(model.phase == .idle)
    }

    // MARK: - Selection

    /// Choosing is not committing: a press moves the badge and nothing else, and pressing the
    /// badged tile again takes it off, so Next can be disabled again.
    @Test func selectingTogglesTheHeldResult() {
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: []))
        let first = Self.result("first")
        let second = Self.result("second")

        model.select(first)
        #expect(model.selection == first)

        model.select(second)
        #expect(model.selection == second)

        model.select(second)
        #expect(model.selection == nil)
    }

    /// Re-searching to check one more idea must not throw away the answer already found.
    @Test func searchingAgainKeepsTheSelection() async {
        let held = Self.result("held")
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: [Self.result("other")]))

        model.select(held)
        model.query = "marmot"
        await model.search()?.value

        #expect(model.selection == held)
    }

    @Test func arrowKeysMoveTheSelectionByColumnAndRowAndStopAtTheEdges() async {
        let results = (0..<10).map { Self.result("r\($0)") }
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: results))
        let row = WebImageSearchViewModel.columnCount

        model.query = "marmot"
        await model.search()?.value

        // Nothing held: any arrow lands on the first result.
        #expect(model.moveSelection(by: 1))
        #expect(model.selection?.id == "r0")

        #expect(model.moveSelection(by: 1))
        #expect(model.selection?.id == "r1")

        #expect(model.moveSelection(by: row))
        #expect(model.selection?.id == "r\(1 + row)")

        // Off the top edge: nothing moves, and the arrow is left for someone else.
        model.select(results[0])
        model.select(results[1])
        #expect(!model.moveSelection(by: -row))
        #expect(model.selection?.id == "r1")

        model.select(results[9])
        #expect(!model.moveSelection(by: 1))
        #expect(model.selection?.id == "r9")
    }

    @Test func arrowKeysDoNothingWithoutResults() {
        let model = WebImageSearchViewModel(client: FakeGroupImageSearchClient(results: []))

        #expect(!model.moveSelection(by: 1))
        #expect(model.selection == nil)
    }

    // MARK: - Helpers

    private static func result(_ id: String) -> GroupImageSearchResult {
        GroupImageSearchResult(
            id: id,
            title: "Image \(id)",
            imageURL: "https://example.com/\(id).png",
            thumbnailURL: nil,
            creator: "A Photographer",
            license: "by",
            attribution: nil,
            sourceURL: nil,
            width: 640,
            height: 640
        )
    }
}

/// A search service that holds every request until the test answers it, so two searches can be
/// made to resolve in the opposite order to the one they were issued in.
private actor GatedImageSearchClient: GroupImageSearchClient {
    private var pending: [(query: String, continuation: CheckedContinuation<GroupImageSearchPage, Never>)] = []
    private(set) var requestCount = 0
    private var requestWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage {
        await withCheckedContinuation { continuation in
            pending.append((query, continuation))
            requestCount += 1
            let ready = requestWaiters.filter { $0.count <= requestCount }
            requestWaiters.removeAll { $0.count <= requestCount }
            ready.forEach { $0.continuation.resume() }
        }
    }

    func waitForRequests(_ count: Int) async {
        guard requestCount < count else { return }
        await withCheckedContinuation { requestWaiters.append((count, $0)) }
    }

    func answer(query: String, with results: [GroupImageSearchResult]) {
        guard let index = pending.firstIndex(where: { $0.query == query }) else { return }
        let request = pending.remove(at: index)
        request.continuation.resume(returning: GroupImageSearchPage(results: results, page: 1, hasMorePages: false))
    }
}

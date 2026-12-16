//
//  MessageSearchQueryTests.swift
//  whitenoise-macTests
//
//  Message search on MDK's timeline query: the query the host sends, the rows it still drops
//  itself, and paging older results into the sidebar's Messages section.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

struct MessageSearchQueryTests {
    private let sender = String(repeating: "a", count: 64)
    private let blocked = String(repeating: "b", count: 64)

    // MARK: - Query

    @Test func needleIsTrimmedComposedAndNilWhenBlank() {
        #expect(MessageSearchQuery.needle(from: "  hello world \n") == "hello world")
        // Scalars, not `String ==`, which treats the decomposed form as equal.
        #expect(
            MessageSearchQuery.needle(from: "cafe\u{0301}").map { Array($0.unicodeScalars) }
                == Array("caf\u{00E9}".unicodeScalars))
        #expect(MessageSearchQuery.needle(from: " \t\n") == nil)
        // A literal search finds punctuation too; nothing is tokenized away.
        #expect(MessageSearchQuery.needle(from: ":)") == ":)")
    }

    @Test func accountWideQueryCarriesTheWholeCursorOrNone() {
        let fresh = MessageSearchQuery.ffiQuery(needle: "hello")
        #expect(fresh.groupIdHex == nil)
        #expect(fresh.search == "hello")
        #expect(fresh.searchWallClock)
        #expect(fresh.limit == MessageSearchQuery.pageLimit)
        #expect(fresh.before == nil && fresh.beforeMessageId == nil && fresh.cursorGroupId == nil)
        #expect(fresh.sender == nil && fresh.since == nil && fresh.until == nil)

        let cursor = MessageSearchCursor(timelineAt: 42, messageIdHex: "m", groupIdHex: "g")
        let paged = MessageSearchQuery.ffiQuery(needle: "hello", cursor: cursor)
        #expect(paged.before == 42)
        #expect(paged.beforeMessageId == "m")
        #expect(paged.cursorGroupId == "g")
        #expect(paged.after == nil && paged.afterMessageId == nil)
    }

    @Test func oneChatQueryLeavesTheGroupTieBreakerOut() {
        let cursor = MessageSearchCursor(timelineAt: 42, messageIdHex: "m", groupIdHex: "g")
        let query = MessageSearchQuery.ffiQuery(needle: "hello", groupIdHex: "g", cursor: cursor)
        #expect(query.groupIdHex == "g")
        #expect(query.before == 42)
        #expect(query.beforeMessageId == "m")
        #expect(query.cursorGroupId == nil)
    }

    // MARK: - Host-side exclusions

    @Test func admitsDropsWhatMDKDoesNotFilter() {
        let now = Date(timeIntervalSince1970: 1_000)
        func admits(_ record: TimelineMessageRecordFfi, hidden: Set<String> = []) -> Bool {
            MessageSearchQuery.admits(record, hiddenMessageIds: hidden, blockedSenders: [blocked], now: now)
        }
        let plain = timelineMessage(id: "plain", groupIdHex: "g", sender: sender, plaintext: "hi", recordedAt: 1)
        #expect(admits(plain))
        #expect(!admits(plain, hidden: ["plain"]))

        let deleted = timelineMessage(
            id: "deleted", groupIdHex: "g", sender: sender, plaintext: "hi", recordedAt: 1, deleted: true)
        #expect(!admits(deleted))

        let invalidated = timelineMessage(
            id: "invalid", groupIdHex: "g", sender: sender, plaintext: "hi", recordedAt: 1,
            invalidationStatus: "LosingBranch")
        #expect(!admits(invalidated))

        let system = timelineMessage(
            id: "system", groupIdHex: "g", sender: sender, plaintext: "hi", kind: 1210, recordedAt: 1)
        #expect(!admits(system))

        let fromBlocked = timelineMessage(
            id: "blocked", groupIdHex: "g", sender: blocked.uppercased(), plaintext: "hi", recordedAt: 1)
        #expect(!admits(fromBlocked))

        var expired = plain
        expired.retentionExpiresAt = 1_000
        #expect(!admits(expired))
        var expiring = plain
        expiring.retentionExpiresAt = 1_001
        #expect(admits(expiring))
        var noDeadline = plain
        noDeadline.retentionExpiresAt = 0
        #expect(admits(noDeadline))
    }

    // MARK: - Engine

    @Test func aLoadOfOnlyHiddenMatchesReadsAtMostFourPagesAndKeepsTheCursor() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let pageSize = Int(MessageSearchQuery.pageLimit)
        let hiddenCount = pageSize * GlobalMessageSearchEngine.maxNativePagesPerLoad + 10
        var records: [TimelineMessageRecordFfi] = []
        var hiddenIds = Set<String>()
        // The oldest match is visible; every newer one was deleted for me.
        records.append(
            timelineMessage(
                id: String(format: "%064x", 0), groupIdHex: "group", sender: sender, plaintext: "needle visible",
                recordedAt: 1))
        for index in 1...hiddenCount {
            let id = String(format: "%064x", index)
            hiddenIds.insert(id)
            records.append(
                timelineMessage(
                    id: id, groupIdHex: "group", sender: sender, plaintext: "needle hidden \(index)",
                    recordedAt: UInt64(index + 1)))
        }
        runtime.installTimelinePage(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false), groupIdHex: "group")
        let scopes = [GlobalMessageSearchScope(groupId: "group", title: "Group", hiddenMessageIDs: hiddenIds)]

        func load(_ cursor: MessageSearchCursor?) throws -> GlobalMessageSearchPage {
            try GlobalMessageSearchEngine.searchPage(
                client: runtime, accountRef: "Desktop Account", localAccountId: sender,
                localDisplayName: "Desktop Account", scopes: scopes, query: "needle", cursor: cursor,
                checkCancellation: {})
        }

        let first = try load(nil)
        #expect(first.results.isEmpty)
        #expect(first.nextCursor != nil)
        #expect(runtime.timelineMessageQueries.count == GlobalMessageSearchEngine.maxNativePagesPerLoad)

        let second = try load(first.nextCursor)
        #expect(second.results.map(\.messageId) == [String(format: "%064x", 0)])
        #expect(second.nextCursor == nil)
    }

    /// A chat's row keeps its snippet however many inadmissible matches sit above its newest
    /// visible one: the per-chat search has no page cap and nothing that could resume it.
    @Test func latestByChatReadsPastAnyRunOfHiddenMatches() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var records = [
            timelineMessage(
                id: String(format: "%064x", 0), groupIdHex: "group", sender: sender, plaintext: "needle visible",
                recordedAt: 1)
        ]
        for index in 1...210 {
            records.append(
                timelineMessage(
                    id: String(format: "%064x", index), groupIdHex: "group", sender: blocked,
                    plaintext: "needle \(index)", recordedAt: UInt64(index + 1)))
        }
        runtime.installTimelinePage(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false), groupIdHex: "group")

        let results = try GlobalMessageSearchEngine.searchLatestByChat(
            blockedSenders: [blocked], client: runtime, accountRef: "Desktop Account", localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "group", title: "Group")],
            query: "needle", checkCancellation: {})

        #expect(results.map(\.messageId) == [String(format: "%064x", 0)])
        #expect(runtime.timelineMessageQueries.count > GlobalMessageSearchEngine.maxNativePagesPerLoad)
    }

    @Test func accountWideResultsSkipBlockedSendersAndChatsOutsideTheSearch() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(format: "%064x", 1), groupIdHex: "visible", sender: sender,
                        plaintext: "needle kept", recordedAt: 1),
                    timelineMessage(
                        id: String(format: "%064x", 2), groupIdHex: "visible", sender: blocked,
                        plaintext: "needle blocked", recordedAt: 2),
                ],
                hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "visible")
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(format: "%064x", 3), groupIdHex: "archived", sender: sender,
                        plaintext: "needle elsewhere", recordedAt: 3)
                ],
                hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "archived")

        let page = try GlobalMessageSearchEngine.searchPage(
            client: runtime, accountRef: "Desktop Account", localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "visible", title: "Visible")],
            blockedSenders: [blocked], query: "needle", checkCancellation: {})

        #expect(page.results.map(\.messageId) == [String(format: "%064x", 1)])
        #expect(page.results.first?.chatTitle == "Visible")
        #expect(page.nextCursor == nil)
    }

    /// The literal-substring rule MDK applies: words out of order or split by punctuation no
    /// longer match, the same as on every other client.
    @Test func matchingIsALiteralSubstring() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: String(format: "%064x", 1), groupIdHex: "group", sender: sender,
                        plaintext: "hello, big world", recordedAt: 1),
                    timelineMessage(
                        id: String(format: "%064x", 2), groupIdHex: "group", sender: sender,
                        plaintext: "Say Hello World", recordedAt: 2),
                ],
                hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "group")

        let page = try GlobalMessageSearchEngine.searchPage(
            client: runtime, accountRef: "Desktop Account", localAccountId: sender,
            localDisplayName: "Desktop Account",
            scopes: [GlobalMessageSearchScope(groupId: "group", title: "Group")],
            query: "hello world", checkCancellation: {})

        #expect(page.results.map(\.messageId) == [String(format: "%064x", 2)])
        #expect(page.results.first?.snippet.match == "Hello World")
    }

    /// The snippet highlights what MDK matched: case folded only, so an accented or full-width
    /// look-alike earlier in the message is not taken for the match, and a needle with a tab still
    /// finds the flattened text.
    @Test func literalSnippetsHighlightWhatMDKMatched() {
        let accented = GlobalMessageSearchText.snippet(from: "un café, luego otro CAFE", literal: "cafe")
        #expect(accented.match == "CAFE")
        #expect(accented.leading.contains("café"))

        let wide = GlobalMessageSearchText.snippet(from: "ｃａｆｅ then cafe", literal: "cafe")
        #expect(wide.match == "cafe")
        #expect(wide.leading == "ｃａｆｅ then ")

        let tabbed = GlobalMessageSearchText.snippet(from: "see a\tb here", literal: "a\tb")
        #expect(tabbed.match == "a b")
        #expect(tabbed.leading == "see ")
    }

    /// MDK lowercases by Unicode rules (mdk `text_contains`), so case folds beyond ASCII; it compares
    /// code units, so a message stored decomposed is not found by the composed needle the host sends.
    /// When MDK starts normalizing (mdk #1363), the last expectation changes on purpose.
    @Test func matchingFoldsUnicodeCaseButNotCanonicalEquivalence() throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let texts = ["Привет всем", "ÉCOLE du soir", "une e\u{0301}cole"]
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: texts.enumerated().map { index, text in
                    timelineMessage(
                        id: String(format: "%064x", index), groupIdHex: "group", sender: sender, plaintext: text,
                        recordedAt: UInt64(index + 1))
                },
                hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "group")

        func found(_ query: String) throws -> [String] {
            try GlobalMessageSearchEngine.searchPage(
                client: runtime, accountRef: "Desktop Account", localAccountId: sender,
                localDisplayName: "Desktop Account",
                scopes: [GlobalMessageSearchScope(groupId: "group", title: "Group")],
                query: query, checkCancellation: {}
            ).results.map(\.messageId)
        }

        #expect(try found("привет") == [String(format: "%064x", 0)])
        #expect(try found("école") == [String(format: "%064x", 1)])
        // The NFD-stored "école" (message 2) is not found by the composed needle.
        #expect(try !found("école").contains(String(format: "%064x", 2)))
    }
}

/// Paging in the sidebar's Messages section.
@MainActor
struct SidebarGlobalSearchPagingTests {
    private func result(_ index: Int) -> GlobalMessageSearchResult {
        GlobalMessageSearchResult(
            messageId: "m\(index)", groupId: "g", chatTitle: "Chat", senderName: "Ana",
            timelineAt: UInt64(1_000 - index),
            snippet: GlobalMessageSearchSnippet(leading: "", match: "needle", trailing: ""))
    }

    private func cursor(_ index: Int) -> MessageSearchCursor {
        MessageSearchCursor(timelineAt: UInt64(1_000 - index), messageIdHex: "m\(index)", groupIdHex: "g")
    }

    private func settle(_ model: SidebarGlobalSearchViewModel) async {
        _ = await waitFor { !model.isSearching }
    }

    @Test func loadMoreAppendsTheNextPageWithoutRepeatsUntilTheEnd() async throws {
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] _, cursor, _ in
            if cursor == nil {
                return GlobalMessageSearchPage(results: [result(0), result(1)], nextCursor: self.cursor(1))
            }
            if cursor == self.cursor(1) {
                // MDK may hand back a row already listed; it is not listed twice.
                return GlobalMessageSearchPage(results: [result(1), result(2)], nextCursor: self.cursor(2))
            }
            return GlobalMessageSearchPage(results: [result(3)], nextCursor: nil)
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m0", "m1"])
        #expect(model.hasMoreResults)

        model.loadMore()
        #expect(model.isLoadingMore)
        try await #require(model.loadMoreTask).value
        #expect(model.results.map(\.messageId) == ["m0", "m1", "m2"])
        #expect(!model.isLoadingMore)

        model.loadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.results.map(\.messageId) == ["m0", "m1", "m2", "m3"])
        #expect(!model.hasMoreResults)

        model.loadMore()
        #expect(model.loadMoreTask == nil)
    }

    /// The stale page really comes back (the runner ignores cancellation), so what drops it is the
    /// model's own guard after the await, not a throw inside the runner. A query change both cancels
    /// the load and fails `isCurrent`; removing both lets `m9` in, removing either alone does not.
    @Test func aQueryChangeDropsAPageStillLoading() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let reached = AsyncStream<Void>.makeStream()
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] query, cursor, _ in
            if cursor != nil {
                reached.continuation.yield()
                // An unstructured task's value ignores this task's cancellation, as an FFI call
                // already under way would; iterating the stream here would end on cancellation.
                await Task { for await _ in gate.stream { break } }.value
                return GlobalMessageSearchPage(results: [result(9)], nextCursor: nil)
            }
            return GlobalMessageSearchPage(
                results: [query == "old" ? result(0) : result(5)],
                nextCursor: query == "old" ? self.cursor(0) : nil)
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "old")
        await settle(model)
        model.loadMore()
        let stale = try #require(model.loadMoreTask)
        // The older page is in flight before the query changes.
        for await _ in reached.stream { break }

        model.query = "new"
        #expect(model.loadMoreTask == nil)
        #expect(!model.isLoadingMore)
        await settle(model)
        gate.continuation.yield()
        gate.continuation.finish()
        await stale.value

        #expect(model.results.map(\.messageId) == ["m5"])
        #expect(!model.hasMoreResults)
    }

    /// A failed older page says so at the end of the list instead of reading as "no older matches",
    /// keeps the cursor for Try Again, and offers a fresh search once the same page fails twice.
    @Test func aFailedPageKeepsTheListedResultsAndOffersARetry() async throws {
        final class Outcomes { var failuresLeft = 2 }
        let outcomes = Outcomes()
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] _, cursor, _ in
            guard let cursor else {
                return GlobalMessageSearchPage(results: [result(0)], nextCursor: self.cursor(0))
            }
            #expect(cursor == self.cursor(0))
            if outcomes.failuresLeft > 0 {
                outcomes.failuresLeft -= 1
                throw FakeMarmotRuntimeError.unused
            }
            return GlobalMessageSearchPage(results: [result(1)], nextCursor: nil)
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        model.loadMore()
        try await #require(model.loadMoreTask).value

        #expect(model.results.map(\.messageId) == ["m0"])
        #expect(model.error == nil)
        #expect(model.loadMoreError != nil)
        #expect(model.nextCursor == cursor(0))
        #expect(!model.hasMoreResults)
        #expect(!model.offersSearchAgain)
        #expect(model.hasSectionContent)
        // The row's own load never retries on its own.
        model.loadMore()
        #expect(model.loadMoreTask == nil)

        model.retryLoadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.loadMoreError != nil)
        #expect(model.offersSearchAgain)

        model.retryLoadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.results.map(\.messageId) == ["m0", "m1"])
        #expect(model.loadMoreError == nil)
        #expect(!model.offersSearchAgain)
        #expect(!model.hasMoreResults)
    }

    /// A new search starts from the newest matches and forgets the failed older page.
    @Test func aNewSearchClearsAFailedPage() async throws {
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] _, cursor, _ in
            if cursor != nil { throw FakeMarmotRuntimeError.unused }
            return GlobalMessageSearchPage(results: [result(0)], nextCursor: self.cursor(0))
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        model.loadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.loadMoreError != nil)

        model.retry()
        #expect(model.loadMoreError == nil)
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m0"])
        #expect(model.hasMoreResults)
    }

    /// Pages with nothing new never clear the query the listed matches answer, so a match found
    /// after them still opens highlighted for the words that found it.
    @Test func emptyPagesBeforeAMatchKeepTheResultsQuery() async throws {
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] _, cursor, _ in
            if cursor == nil { return GlobalMessageSearchPage(results: [], nextCursor: self.cursor(1)) }
            if cursor == self.cursor(1) { return GlobalMessageSearchPage(results: [], nextCursor: self.cursor(2)) }
            return GlobalMessageSearchPage(results: [result(3)], nextCursor: nil)
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        #expect(model.resultsQuery == "needle")

        model.loadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.results.isEmpty)
        model.loadMore()
        try await #require(model.loadMoreTask).value

        #expect(model.results.map(\.messageId) == ["m3"])
        #expect(model.resultsQuery == "needle")
    }

    /// A block that lands after matches are listed drops that sender's rows at once, from the
    /// section and from keyboard navigation, and lifting it brings them back, with no new search.
    @Test func blockingASenderHidesTheirListedMatchesWithoutANewSearch() async {
        final class Blocks {
            var ids: Set<String> = []
            var searches = 0
        }
        let blocks = Blocks()
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            searchRunner: { [self] _, _, _ in
                blocks.searches += 1
                var fromA = result(0)
                fromA.senderId = "a"
                var fromB = result(1)
                fromB.senderId = "b"
                return GlobalMessageSearchPage(results: [fromA, fromB])
            },
            isBlockedSender: { blocks.ids.contains($0) }
        )
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        #expect(model.visibleResults.map(\.messageId) == ["m0", "m1"])

        blocks.ids = ["b"]
        #expect(model.visibleResults.map(\.messageId) == ["m0"])
        #expect(model.results.count == 2)
        // The blocked row is skipped: down stops at the last visible match.
        #expect(model.moveSelection(down: true))
        #expect(model.moveSelection(down: true))
        #expect(model.selectedResult()?.messageId == "m0")

        blocks.ids = ["a", "b"]
        #expect(!model.showsResults)
        #expect(!model.hasSectionContent)

        blocks.ids = []
        #expect(model.visibleResults.map(\.messageId) == ["m0", "m1"])
        #expect(blocks.searches == 1)
    }

    /// Until the block list is read anyone may be blocked: search holds everyone's text but the
    /// account's own, and shows it once the list is known.
    @Test func searchHoldsOthersTextUntilTheBlockListIsKnown() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let blockedUsers = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        let me = String(repeating: "a", count: 64)
        let friend = String(repeating: "c", count: 64)
        #expect(blockedUsers.hidesMessageText(from: friend, selfAccountID: me))
        #expect(!blockedUsers.hidesMessageText(from: me.uppercased(), selfAccountID: me))

        blockedUsers.start()
        defer { blockedUsers.stop() }
        _ = await waitFor { blockedUsers.isKnown }
        #expect(!blockedUsers.hidesMessageText(from: friend, selfAccountID: me))
    }

    /// A first page with every match hidden on the host still offers the next one, so the section
    /// keeps its load-more row instead of reading as "no results".
    @Test func anEmptyFirstPageWithACursorKeepsTheSectionOpen() async {
        let model = SidebarGlobalSearchViewModel(debounce: .zero) { [self] _, _, _ in
            GlobalMessageSearchPage(results: [], nextCursor: self.cursor(0))
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "needle")
        await settle(model)
        #expect(model.results.isEmpty)
        #expect(model.hasMoreResults)
        #expect(model.hasSectionContent)
    }
}

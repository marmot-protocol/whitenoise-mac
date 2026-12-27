//
//  MessageSearchQueryTests.swift
//  whitenoise-macTests
//
//  Message search on MDK's timeline query: the query the host sends, the rows it still drops
//  itself, and paging older results into the sidebar's Messages section.
//

import Foundation
import MarmotKit
import SwiftUI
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

    @Test func ffiQueryForwardsChatSenderAndDateBoundsBeforePagination() {
        let cursor = MessageSearchCursor(timelineAt: 900, messageIdHex: "m9", groupIdHex: "g1")
        let accountWide = MessageSearchQuery.ffiQuery(
            needle: nil,
            groupIdHex: nil,
            sender: sender,
            since: 100,
            until: 200,
            cursor: cursor
        )
        #expect(accountWide.groupIdHex == nil)
        #expect(accountWide.search == nil)
        #expect(accountWide.sender == sender)
        #expect(accountWide.since == 100)
        #expect(accountWide.until == 200)
        #expect(accountWide.searchWallClock)
        #expect(accountWide.before == 900)
        #expect(accountWide.beforeMessageId == "m9")
        #expect(accountWide.cursorGroupId == "g1")

        let singleChat = MessageSearchQuery.ffiQuery(
            needle: "status",
            groupIdHex: "g1",
            sender: sender,
            since: 100,
            until: 200,
            cursor: cursor
        )
        #expect(singleChat.groupIdHex == "g1")
        #expect(singleChat.search == "status")
        #expect(singleChat.sender == sender)
        #expect(singleChat.since == 100)
        #expect(singleChat.until == 200)
        #expect(singleChat.cursorGroupId == nil)
    }

    @Test func dateRangeUnixBoundsRespectTimezoneAndDSTBoundaries() throws {
        var nyCalendar = Calendar(identifier: .gregorian)
        nyCalendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))

        // 2026-03-08 is a 23-hour DST spring-forward day in America/New_York (EST -05:00 -> EDT -04:00).
        let springMidday = try #require(
            nyCalendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 14, minute: 30))
        )
        let springRange = MessageSearchDateRange(startDate: springMidday, endDate: springMidday)
        let springBounds = springRange.unixBounds(calendar: nyCalendar)
        #expect(!springBounds.isEmptyWindow)
        let springSince = try #require(springBounds.since)
        let springUntil = try #require(springBounds.until)
        #expect(springUntil - springSince == 23 * 3600)

        // 2026-11-01 is a 25-hour DST fall-back day in America/New_York (EDT -04:00 -> EST -05:00).
        let fallMidday = try #require(
            nyCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 10, minute: 15))
        )
        let fallRange = MessageSearchDateRange(startDate: fallMidday, endDate: fallMidday)
        let fallBounds = fallRange.unixBounds(calendar: nyCalendar)
        #expect(!fallBounds.isEmptyWindow)
        let fallSince = try #require(fallBounds.since)
        let fallUntil = try #require(fallBounds.until)
        #expect(fallUntil - fallSince == 25 * 3600)

        // Open-ended start-only and end-only bounds.
        let fromOnly = MessageSearchDateRange(startDate: springMidday, endDate: nil).unixBounds(calendar: nyCalendar)
        #expect(fromOnly.since == springSince)
        #expect(fromOnly.until == nil)
        #expect(!fromOnly.isEmptyWindow)

        let untilOnly = MessageSearchDateRange(startDate: nil, endDate: springMidday).unixBounds(calendar: nyCalendar)
        #expect(untilOnly.since == nil)
        #expect(untilOnly.until == springUntil)
        #expect(!untilOnly.isEmptyWindow)

        // Inverted range short-circuits as empty.
        let inverted = MessageSearchDateRange(startDate: fallMidday, endDate: springMidday)
            .unixBounds(calendar: nyCalendar)
        #expect(inverted.isEmptyWindow)
    }

    @Test func filteredSearchBySenderAndDateAppliesFiltersBeforePaginationBeyondFirstBatch() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let targetDay = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 10)))
        let dayStart = UInt64(utcCalendar.startOfDay(for: targetDay).timeIntervalSince1970)
        let nextDayStart = dayStart + 86_400
        let otherSender = String(repeating: "c", count: 64)

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var group1Records: [TimelineMessageRecordFfi] = []
        var group2Records: [TimelineMessageRecordFfi] = []

        // Noise: newer messages from another sender and outside the target day (would crowd out
        // page 1 if filters were applied after pagination).
        for i in 0..<40 {
            group1Records.append(
                timelineMessage(
                    id: String(format: "%064x", 10_000 + i),
                    groupIdHex: "g1",
                    sender: otherSender,
                    plaintext: "other sender noise \(i)",
                    recordedAt: dayStart + 50_000 + UInt64(i)
                )
            )
            group2Records.append(
                timelineMessage(
                    id: String(format: "%064x", 20_000 + i),
                    groupIdHex: "g2",
                    sender: sender,
                    plaintext: "next day noise \(i)",
                    recordedAt: nextDayStart + UInt64(i)
                )
            )
        }

        // 65 matching messages from `sender` on `targetDay` across two chats (exceeds 50-row page limit).
        for i in 1...65 {
            let groupId = i.isMultiple(of: 2) ? "g1" : "g2"
            let record = timelineMessage(
                id: String(format: "%064x", i),
                groupIdHex: groupId,
                sender: sender,
                plaintext: "match \(i)",
                recordedAt: dayStart + UInt64(i * 10)
            )
            if groupId == "g1" {
                group1Records.append(record)
            } else {
                group2Records.append(record)
            }
        }
        // Boundary check: exact nextDayStart is excluded by exclusive `until`.
        group1Records.append(
            timelineMessage(
                id: String(format: "%064x", 999),
                groupIdHex: "g1",
                sender: sender,
                plaintext: "exact next day boundary",
                recordedAt: nextDayStart
            )
        )

        runtime.installTimelinePage(
            TimelinePageFfi(messages: group1Records, hasMoreBefore: false, hasMoreAfter: false), groupIdHex: "g1")
        runtime.installTimelinePage(
            TimelinePageFfi(messages: group2Records, hasMoreBefore: false, hasMoreAfter: false), groupIdHex: "g2")

        let scopes = [
            GlobalMessageSearchScope(groupId: "g1", title: "Alpha"),
            GlobalMessageSearchScope(groupId: "g2", title: "Beta"),
        ]
        let filters = MessageSearchFilters(
            senderAccountIdHex: sender.uppercased(),
            dateRange: MessageSearchDateRange(startDate: targetDay, endDate: targetDay)
        )

        let page1 = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: otherSender,
            localDisplayName: "Me",
            scopes: scopes,
            query: "",
            filters: filters,
            calendar: utcCalendar,
            cursor: nil,
            checkCancellation: {}
        )
        #expect(page1.results.count == 50)
        #expect(page1.results.first?.messageId == String(format: "%064x", 65))
        #expect(page1.results.last?.messageId == String(format: "%064x", 16))
        #expect(page1.nextCursor != nil)
        #expect(runtime.timelineMessageQueries.count == 1)
        let firstQuery = try #require(runtime.timelineMessageQueries.first)
        #expect(firstQuery.search == nil)
        #expect(firstQuery.sender == sender)
        #expect(firstQuery.since == dayStart)
        #expect(firstQuery.until == nextDayStart)

        let page2 = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: otherSender,
            localDisplayName: "Me",
            scopes: scopes,
            query: "",
            filters: filters,
            calendar: utcCalendar,
            cursor: page1.nextCursor,
            checkCancellation: {}
        )
        #expect(page2.results.count == 15)
        #expect(page2.results.first?.messageId == String(format: "%064x", 15))
        #expect(page2.results.last?.messageId == String(format: "%064x", 1))
        #expect(page2.nextCursor == nil)
        #expect(runtime.timelineMessageQueries.count == 2)
        let secondQuery = try #require(runtime.timelineMessageQueries.last)
        #expect(secondQuery.cursorGroupId == page1.nextCursor?.groupIdHex)
        #expect(secondQuery.before == page1.nextCursor?.timelineAt)
        #expect(secondQuery.beforeMessageId == page1.nextCursor?.messageIdHex)
    }

    @Test func combinedFiltersNarrowBeforePagingAndStillDropDeletedHiddenAndExpired() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        let dayStart = UInt64(utcCalendar.startOfDay(for: day).timeIntervalSince1970)
        let now = Date(timeIntervalSince1970: TimeInterval(dayStart + 5_000))

        var expiredRecord = timelineMessage(
            id: String(format: "%064x", 2), groupIdHex: "g1", sender: sender, plaintext: "budget expired",
            recordedAt: dayStart + 100)
        expiredRecord.retentionExpiresAt = dayStart + 4_000
        let deletedRecord = timelineMessage(
            id: String(format: "%064x", 3), groupIdHex: "g1", sender: sender, plaintext: "budget deleted",
            recordedAt: dayStart + 200, deleted: true)
        let hiddenRecord = timelineMessage(
            id: String(format: "%064x", 4), groupIdHex: "g1", sender: sender, plaintext: "budget hidden",
            recordedAt: dayStart + 300)
        let keptRecord = timelineMessage(
            id: String(format: "%064x", 5), groupIdHex: "g1", sender: sender, plaintext: "budget approved",
            recordedAt: dayStart + 400)
        let otherChatRecord = timelineMessage(
            id: String(format: "%064x", 6), groupIdHex: "g2", sender: sender, plaintext: "budget in other chat",
            recordedAt: dayStart + 500)

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [expiredRecord, deletedRecord, hiddenRecord, keptRecord],
                hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "g1")
        runtime.installTimelinePage(
            TimelinePageFfi(messages: [otherChatRecord], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "g2")

        let scopes = [
            GlobalMessageSearchScope(
                groupId: "g1", title: "Finance", hiddenMessageIDs: [String(format: "%064x", 4)]),
            GlobalMessageSearchScope(groupId: "g2", title: "Random"),
        ]
        let filters = MessageSearchFilters(
            groupIdHex: "g1",
            senderAccountIdHex: sender,
            dateRange: MessageSearchDateRange(startDate: day, endDate: day)
        )

        let page = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Desktop Account",
            localAccountId: String(repeating: "f", count: 64),
            localDisplayName: "Me",
            scopes: scopes,
            query: "budget",
            filters: filters,
            calendar: utcCalendar,
            now: now,
            checkCancellation: {}
        )
        #expect(page.results.map(\.messageId) == [String(format: "%064x", 5)])
        #expect(page.results.first?.snippet.match == "budget")
        #expect(runtime.timelineMessageQueries.first?.groupIdHex == "g1")
        #expect(runtime.timelineMessageQueries.first?.cursorGroupId == nil)
    }

    @Test func isResultAdmissibleRejectsDeletedHiddenBlockedExpiredAndRemovedChats() throws {
        let now = Date(timeIntervalSince1970: 2_000)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var live = timelineMessage(
            id: String(format: "%064x", 1), groupIdHex: "g1", sender: sender, plaintext: "still here",
            recordedAt: 1_500)
        live.retentionExpiresAt = 2_500
        let deleted = timelineMessage(
            id: String(format: "%064x", 2), groupIdHex: "g1", sender: sender, plaintext: "gone",
            recordedAt: 1_500, deleted: true)
        var expired = timelineMessage(
            id: String(format: "%064x", 3), groupIdHex: "g1", sender: sender, plaintext: "poof",
            recordedAt: 1_500)
        expired.retentionExpiresAt = 1_900

        runtime.installTimelinePage(
            TimelinePageFfi(messages: [live, deleted, expired], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "g1")

        let scopes = [GlobalMessageSearchScope(groupId: "g1", title: "Chat", hiddenMessageIDs: [])]
        let liveResult = GlobalMessageSearchResult(
            messageId: live.messageIdHex, groupId: "g1", chatTitle: "Chat", senderName: "Alice",
            timelineAt: 1_500, snippet: GlobalMessageSearchSnippet(leading: "still here", match: "", trailing: ""),
            senderId: sender, retentionExpiresAt: 2_500)
        let deletedResult = GlobalMessageSearchResult(
            messageId: deleted.messageIdHex, groupId: "g1", chatTitle: "Chat", senderName: "Alice",
            timelineAt: 1_500, snippet: GlobalMessageSearchSnippet(leading: "gone", match: "", trailing: ""),
            senderId: sender)
        let expiredResult = GlobalMessageSearchResult(
            messageId: expired.messageIdHex, groupId: "g1", chatTitle: "Chat", senderName: "Alice",
            timelineAt: 1_500, snippet: GlobalMessageSearchSnippet(leading: "poof", match: "", trailing: ""),
            senderId: sender, retentionExpiresAt: 1_900)

        #expect(
            try GlobalMessageSearchEngine.isResultAdmissible(
                liveResult, client: runtime, accountRef: "Desktop Account", scopes: scopes, now: now,
                checkCancellation: {}))
        #expect(
            try !GlobalMessageSearchEngine.isResultAdmissible(
                deletedResult, client: runtime, accountRef: "Desktop Account", scopes: scopes, now: now,
                checkCancellation: {}))
        #expect(
            try !GlobalMessageSearchEngine.isResultAdmissible(
                expiredResult, client: runtime, accountRef: "Desktop Account", scopes: scopes, now: now,
                checkCancellation: {}))
        #expect(
            try !GlobalMessageSearchEngine.isResultAdmissible(
                liveResult, client: runtime, accountRef: "Desktop Account",
                scopes: [GlobalMessageSearchScope(groupId: "g1", title: "Chat", hiddenMessageIDs: [live.messageIdHex])],
                now: now, checkCancellation: {}))
        #expect(
            try !GlobalMessageSearchEngine.isResultAdmissible(
                liveResult, client: runtime, accountRef: "Desktop Account", scopes: scopes,
                blockedSenders: [sender], now: now, checkCancellation: {}))
        #expect(
            try !GlobalMessageSearchEngine.isResultAdmissible(
                liveResult, client: runtime, accountRef: "Desktop Account", scopes: [], now: now,
                checkCancellation: {}))
    }
}

/// Paging in the sidebar's Messages section.
@MainActor
struct SidebarGlobalSearchPagingTests {
    private func result(_ index: Int, groupId: String = "g") -> GlobalMessageSearchResult {
        GlobalMessageSearchResult(
            messageId: "m\(index)", groupId: groupId, chatTitle: "Chat", senderName: "Ana",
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

    /// Acceptance check 1: find a message by sender and date beyond the first batch (without text),
    /// open it, and preserve the exact filtered results and cursor when returning to the sidebar.
    @Test func filterOnlySearchPagesBeyondFirstBatchOpensResultAndPreservesFilteredResults() async throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 10)))
        let senderId = String(repeating: "a", count: 64)
        var seenRequests: [MessageSearchRequest] = []

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] request, cursor, _ in
                seenRequests.append(request)
                if cursor == nil {
                    return GlobalMessageSearchPage(results: [result(0), result(1)], nextCursor: self.cursor(1))
                }
                return GlobalMessageSearchPage(results: [result(2), result(3)], nextCursor: self.cursor(3))
            },
            calendar: utcCalendar
        )
        defer { model.dismiss() }

        model.setSenderFilter(senderId)
        model.setDateRangeFilter(MessageSearchDateRange(startDate: day, endDate: day))
        await settle(model)

        #expect(model.isActive)
        #expect(!model.hasQuery)
        #expect(model.hasActiveFilters)
        #expect(model.results.map(\.messageId) == ["m0", "m1"])
        #expect(model.hasMoreResults)

        model.loadMore()
        try await #require(model.loadMoreTask).value
        #expect(model.results.map(\.messageId) == ["m0", "m1", "m2", "m3"])

        let targetHit = try #require(model.results.first { $0.messageId == "m3" })
        var navigatedTarget: (String, String?)?
        model.openResult(targetHit, query: model.resultsQuery) { hit, searchQuery in
            navigatedTarget = (hit.messageId, searchQuery)
            return GlobalMessageNavigationTarget(
                requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId, searchQuery: searchQuery)
        }
        try await #require(model.openResultTask).value

        // Filter-only open passes `nil` text query, and keeps the filtered multi-page results intact.
        #expect(navigatedTarget?.0 == "m3")
        #expect(navigatedTarget?.1 == nil)
        #expect(model.isActive)
        #expect(model.filters.normalizedSenderAccountIdHex == senderId)
        #expect(model.filters.normalizedDateRange == MessageSearchDateRange(startDate: day, endDate: day))
        #expect(model.results.map(\.messageId) == ["m0", "m1", "m2", "m3"])
        #expect(model.nextCursor == self.cursor(3))
        #expect(seenRequests.last?.filters.normalizedSenderAccountIdHex == senderId)
    }

    /// Acceptance check 2: changing a filter while an older page request is in flight drops the
    /// late stale page and shows only the new filter's results.
    @Test func changingFilterDuringInFlightPageRequestDropsStalePageAndLoadsCurrentFilter() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let reached = AsyncStream<Void>.makeStream()
        let senderA = String(repeating: "a", count: 64)
        let senderB = String(repeating: "b", count: 64)

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] request, cursor, _ in
                if cursor != nil, request.filters.normalizedSenderAccountIdHex == senderA {
                    reached.continuation.yield()
                    // Ignore Swift task cancellation, simulating an FFI read already running.
                    await Task { for await _ in gate.stream { break } }.value
                    return GlobalMessageSearchPage(results: [result(9)], nextCursor: nil)
                }
                if request.filters.normalizedSenderAccountIdHex == senderA {
                    return GlobalMessageSearchPage(results: [result(0)], nextCursor: self.cursor(0))
                }
                return GlobalMessageSearchPage(results: [result(5)], nextCursor: nil)
            }
        )
        defer { model.dismiss() }

        model.setSenderFilter(senderA)
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m0"])

        model.loadMore()
        let staleTask = try #require(model.loadMoreTask)
        for await _ in reached.stream { break }

        // Switch sender filter mid-flight, then let the stale page return.
        model.setSenderFilter(senderB)
        await settle(model)
        gate.continuation.yield()
        gate.continuation.finish()
        await staleTask.value

        #expect(model.results.map(\.messageId) == ["m5"])
        #expect(!model.results.contains { $0.messageId == "m9" })
        #expect(model.nextCursor == nil)
    }

    /// Acceptance check 2: switching accounts tears down an active filtered search and isolates
    /// the replacement account from any late response.
    @Test func switchingAccountsStopsActiveFilteredSearchAndIsolatesResults() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let reached = AsyncStream<Void>.makeStream()

        let accountA = AccountSummaryFfi(
            label: "Alice", accountIdHex: String(repeating: "a", count: 64),
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let accountB = AccountSummaryFfi(
            label: "Bob", accountIdHex: String(repeating: "b", count: 64),
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])

        let scopeA = AccountScope(
            account: AccountItem(summary: accountA),
            runtime: runtime,
            globalMessageSearchScopes: { [GlobalMessageSearchScope(groupId: "gA", title: "Chat A")] }
        )
        let scopeB = AccountScope(
            account: AccountItem(summary: accountB),
            runtime: runtime,
            globalMessageSearchScopes: { [GlobalMessageSearchScope(groupId: "gB", title: "Chat B")] }
        )
        scopeA.start(connectivityAvailable: true)
        scopeB.start(connectivityAvailable: true)

        let blockedModel = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] _, _, _ in
                reached.continuation.yield()
                await Task { for await _ in gate.stream { break } }.value
                return GlobalMessageSearchPage(results: [result(7)], nextCursor: nil)
            }
        )
        blockedModel.setChatFilter("gA")
        for await _ in reached.stream { break }
        blockedModel.stop()
        gate.continuation.yield()
        gate.continuation.finish()
        _ = await waitFor { !blockedModel.isSearching }

        #expect(!blockedModel.isActive)
        #expect(blockedModel.filters.isEmpty)
        #expect(blockedModel.results.isEmpty)

        scopeA.globalMessageSearch.setChatFilter("gA")
        #expect(scopeA.globalMessageSearch.hasActiveFilters)
        await scopeA.cancelAll()
        #expect(!scopeA.globalMessageSearch.isActive)
        #expect(scopeA.globalMessageSearch.filters.isEmpty)
        #expect(!scopeB.globalMessageSearch.isActive)
        #expect(scopeB.globalMessageSearch.filters.isEmpty)
        #expect(scopeB.globalMessageSearch.results.isEmpty)
        await scopeB.cancelAll()
    }

    /// Acceptance check 2: deleted or retention-expired messages do not reopen from a stale result,
    /// and the stale row is removed without disturbing remaining results.
    @Test func openingStaleDeletedOrExpiredResultDoesNotNavigateAndRemovesRow() async throws {
        var currentNow = Date(timeIntervalSince1970: 1_000)
        var deletedMessageIds: Set<String> = []
        var navigatedIds: [String] = []

        var expiring = result(0)
        expiring.retentionExpiresAt = 1_500
        let deletable = result(1)
        let surviving = result(2)

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { _, _, _ in
                GlobalMessageSearchPage(results: [expiring, deletable, surviving])
            },
            validateResult: { hit, _ in
                !deletedMessageIds.contains(hit.messageId)
            },
            now: { currentNow }
        )
        defer { model.dismiss() }

        model.setChatFilter("g")
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m0", "m1", "m2"])

        // Advance time past m0's retention deadline and mark m1 deleted in MDK.
        currentNow = Date(timeIntervalSince1970: 1_600)
        deletedMessageIds.insert("m1")

        model.openResult(expiring, query: "") { hit, _ in
            navigatedIds.append(hit.messageId)
            return GlobalMessageNavigationTarget(requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId)
        }
        try await #require(model.openResultTask).value
        #expect(navigatedIds.isEmpty)
        #expect(model.results.map(\.messageId) == ["m1", "m2"])

        model.openResult(deletable, query: "") { hit, _ in
            navigatedIds.append(hit.messageId)
            return GlobalMessageNavigationTarget(requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId)
        }
        try await #require(model.openResultTask).value
        #expect(navigatedIds.isEmpty)
        #expect(model.results.map(\.messageId) == ["m2"])

        // Surviving message still opens cleanly.
        model.openResult(surviving, query: "") { hit, _ in
            navigatedIds.append(hit.messageId)
            return GlobalMessageNavigationTarget(requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId)
        }
        try await #require(model.openResultTask).value
        #expect(navigatedIds == ["m2"])
    }

    @Test func clearingFiltersRestoresUnfilteredTextSearchOrClearsFilterOnlyResults() async {
        var seen: [MessageSearchRequest] = []
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] request, _, _ in
                seen.append(request)
                return GlobalMessageSearchPage(results: [request.filters.isEmpty ? result(0) : result(1)])
            }
        )
        defer { model.dismiss() }

        model.activate(initialQuery: "launch")
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m0"])

        model.setChatFilter("g1")
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m1"])

        model.clearFilters()
        await settle(model)
        #expect(!model.hasActiveFilters)
        #expect(model.results.map(\.messageId) == ["m0"])
        #expect(seen.last == MessageSearchRequest(query: "launch", filters: .none))

        model.query = ""
        model.setChatFilter("g1")
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m1"])

        model.clearFilters()
        #expect(!model.hasActiveFilters)
        #expect(model.results.isEmpty)
    }

    @Test func filterOptionsRespectNicknamesHideBlockedSendersAndIncludeSelectedChatMembers() {
        let selfId = String(repeating: "1", count: 64)
        let aliceId = String(repeating: "2", count: 64)
        let bobId = String(repeating: "3", count: 64)
        let blockedId = String(repeating: "4", count: 64)

        let directChat = ChatItem(
            id: "g-dm", title: "Alice", subtitle: "", preview: "", updatedAt: Date(),
            avatarSeed: aliceId, directPeerAccountIdHex: aliceId, pictureURL: nil,
            unreadCount: 0, isDirect: true)
        let groupChat = ChatItem(
            id: "g-team", title: "Alpha Team", subtitle: "", preview: "", updatedAt: Date(),
            avatarSeed: "g-team", pictureURL: nil,
            unreadCount: 0, isDirect: false)

        let chatOptions = SidebarMessageSearchFilterOptions.chatOptions(from: [directChat, groupChat])
        #expect(chatOptions.map(\.groupIdHex) == ["g-dm", "g-team"])

        let nicknames = ContactNicknames(ownerAccountIdHex: selfId, byContactIdHex: [aliceId: "Ally"])
        let groupMembers = [
            MessageSearchSenderOption(accountIdHex: bobId, displayName: "Bob", isSelf: false),
            MessageSearchSenderOption(accountIdHex: blockedId, displayName: "Blocked", isSelf: false),
        ]

        let scopedSenders = SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: selfId,
            localDisplayName: "Me",
            chats: [directChat, groupChat],
            filteredGroupIdHex: "g-team",
            selectedChatMembers: groupMembers,
            cachedGroupMembers: [:],
            results: [],
            nicknames: nicknames,
            blockedSenders: [blockedId]
        )
        #expect(scopedSenders.map(\.accountIdHex) == [selfId, bobId])
        #expect(scopedSenders.first?.isSelf == true)

        let allSenders = SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: selfId,
            localDisplayName: "Me",
            chats: [directChat, groupChat],
            filteredGroupIdHex: nil,
            selectedChatMembers: [],
            cachedGroupMembers: [:],
            results: [],
            nicknames: nicknames,
            blockedSenders: [blockedId]
        )
        #expect(allSenders.map(\.accountIdHex) == [selfId, aliceId])
        #expect(allSenders.last?.displayName == "Ally")
    }

    @Test func filterBarRendersActiveFilterPillsAndClearFiltersAction() async throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let day = try #require(utcCalendar.date(from: DateComponents(year: 2026, month: 6, day: 10)))

        let model = SidebarGlobalSearchViewModel(debounce: .zero, filteredSearchRunner: nil, calendar: utcCalendar)
        model.setChatFilter("g1")
        model.setSenderFilter("ana")
        model.setDateRangeFilter(MessageSearchDateRange(startDate: day, endDate: day))

        let host = HostedViewWindow(
            SidebarMessageSearchFilterBar(
                model: model,
                chatOptions: [MessageSearchChatOption(groupIdHex: "g1", title: "Design Crew")],
                senderOptions: [MessageSearchSenderOption(accountIdHex: "ana", displayName: "Ana", isSelf: false)],
                isDatePopoverPresented: .constant(false),
                calendar: utcCalendar
            )
            .padding()
            .frame(width: MessagesLayout.chatListColumnWidth),
            size: CGSize(width: MessagesLayout.chatListColumnWidth, height: 64)
        )
        defer { host.close() }

        let rendered = await host.settleDrawing { rep in
            DrawnText.contains("Design", in: rep) && DrawnText.contains("Ana", in: rep)
        }
        #expect(rendered != nil)
    }

    @Test func marmotMappingProjectsGroupMemberDetailsToMessageSearchSenderOption() {
        let selfId = String(repeating: "1", count: 64)
        let peerId = String(repeating: "2", count: 64)
        let blockedId = String(repeating: "3", count: 64)
        let nicknames = ContactNicknames(ownerAccountIdHex: selfId, byContactIdHex: [peerId: "Private Nick"])

        let selfMember = GroupMemberDetailsFfi(
            memberIdHex: selfId.uppercased(), account: nil, local: true, isAdmin: true, isSelf: true,
            npub: "npub1self", displayName: "Published Self")
        let selfOption = selfMember.messageSearchSenderOption(
            localAccountIdHex: selfId, localDisplayName: "My Mac", nicknames: nicknames)
        #expect(selfOption == MessageSearchSenderOption(accountIdHex: selfId, displayName: "My Mac", isSelf: true))

        let peerMember = GroupMemberDetailsFfi(
            memberIdHex: peerId.uppercased(), account: nil, local: false, isAdmin: false, isSelf: false,
            npub: "npub1peer", displayName: "Published Peer")
        let peerOption = peerMember.messageSearchSenderOption(
            localAccountIdHex: selfId, localDisplayName: "My Mac", nicknames: nicknames)
        #expect(
            peerOption == MessageSearchSenderOption(accountIdHex: peerId, displayName: "Private Nick", isSelf: false))

        let blockedMember = GroupMemberDetailsFfi(
            memberIdHex: blockedId, account: nil, local: false, isAdmin: false, isSelf: false,
            npub: "npub1blocked", displayName: "Blocked")
        let blockedOption = blockedMember.messageSearchSenderOption(
            localAccountIdHex: selfId, localDisplayName: "My Mac", nicknames: nicknames, isBlocked: true)
        #expect(blockedOption == nil)
    }

    @Test func selectingChatFilterFromInactiveSearchLoadsGroupSendersIntoActiveSession() async {
        let bobId = String(repeating: "b", count: 64)
        let expected = [MessageSearchSenderOption(accountIdHex: bobId, displayName: "Bob", isSelf: false)]
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { _, _, _ in GlobalMessageSearchPage() },
            groupSenderLoader: { groupId in
                groupId == "g-uncached" ? expected : []
            }
        )
        defer { model.dismiss() }

        #expect(!model.isActive)
        model.setChatFilter("g-uncached")
        let loaded = await waitFor { model.selectedChatSenderOptions == expected }
        #expect(loaded)
        #expect(model.isActive)
        #expect(model.selectedChatSenderOptions == expected)
    }

    @Test func transientValidationFailurePreservesRowSurfacesRetryableErrorAndRetriesCleanly() async throws {
        struct TransientReadError: LocalizedError {
            var errorDescription: String? { "Temporary storage read error" }
        }
        var shouldFailValidation = true
        var navigatedIds: [String] = []
        let row = result(0)

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { _, _, _ in GlobalMessageSearchPage(results: [row]) },
            validateResult: { _, _ in
                if shouldFailValidation { throw TransientReadError() }
                return true
            }
        )
        defer { model.dismiss() }

        model.setChatFilter("g")
        await settle(model)
        #expect(model.results == [row])

        model.openResult(row, query: "") { hit, _ in
            navigatedIds.append(hit.messageId)
            return GlobalMessageNavigationTarget(requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId)
        }
        try await #require(model.openResultTask).value

        #expect(navigatedIds.isEmpty)
        #expect(model.results == [row])
        #expect(model.openResultError != nil)
        #expect(model.failedOpenResult == row)

        shouldFailValidation = false
        model.openResult(row, query: "") { hit, _ in
            navigatedIds.append(hit.messageId)
            return GlobalMessageNavigationTarget(requestId: UUID(), groupId: hit.groupId, messageId: hit.messageId)
        }
        try await #require(model.openResultTask).value

        #expect(navigatedIds == [row.messageId])
        #expect(model.openResultError == nil)
        #expect(model.failedOpenResult == nil)
        #expect(model.results == [row])
    }

    @Test func failedOpenFromPreviousResultsDoesNotResetNewerSearchOrPagination() async throws {
        let searchBGate = AsyncStream<Void>.makeStream()
        let searchBReached = AsyncStream<Void>.makeStream()
        let navGate = AsyncStream<Void>.makeStream()
        let navReached = AsyncStream<Void>.makeStream()
        var searchBCalls = 0

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] request, _, _ in
                if request.query == "alpha" {
                    return GlobalMessageSearchPage(results: [result(0)], nextCursor: nil)
                }
                searchBCalls += 1
                if searchBCalls == 1 {
                    searchBReached.continuation.yield()
                    await Task { for await _ in searchBGate.stream { break } }.value
                }
                return GlobalMessageSearchPage(results: [result(10), result(11)], nextCursor: self.cursor(11))
            }
        )
        defer { model.dismiss() }

        model.activate(initialQuery: "alpha")
        await settle(model)
        let alphaRow = try #require(model.results.first)
        #expect(model.resultsRequest.query == "alpha")

        // Start a newer search ("beta") while alpha's results remain visible and clickable.
        model.query = "beta"
        for await _ in searchBReached.stream { break }
        #expect(model.resultsRequest.query == "alpha")

        // Click alpha's row while beta is in flight; let navigation suspend and return nil AFTER beta lands.
        model.openResult(alphaRow, query: model.resultsQuery) { _, _ in
            navReached.continuation.yield()
            await Task { for await _ in navGate.stream { break } }.value
            return nil
        }
        let openTask = try #require(model.openResultTask)
        for await _ in navReached.stream { break }

        searchBGate.continuation.yield()
        searchBGate.continuation.finish()
        await settle(model)
        #expect(model.results.map(\.messageId) == ["m10", "m11"])
        #expect(model.nextCursor == self.cursor(11))

        navGate.continuation.yield()
        navGate.continuation.finish()
        await openTask.value

        // Beta's valid results and pagination cursor must remain untouched and beta must not restart.
        #expect(searchBCalls == 1)
        #expect(model.results.map(\.messageId) == ["m10", "m11"])
        #expect(model.nextCursor == self.cursor(11))
    }

    @Test func filterOnlySearchUsesMediaStickerAndGiphyPreviewLabelsAndDropsBlankNonMediaRows() throws {
        let alice = String(repeating: "a", count: 64)
        let bob = String(repeating: "b", count: 64)
        let account = AccountSummaryFfi(
            label: "Alice", accountIdHex: alice,
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])

        var captionlessPhoto = timelineMessage(
            id: "m-photo", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 100)
        captionlessPhoto.media = [
            .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: String(repeating: "1", count: 64),
                    plaintextSha256: String(repeating: "2", count: 64),
                    nonceHex: String(repeating: "3", count: 24),
                    fileName: "sunset.jpg",
                    mediaType: "image/jpeg",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: "800x600",
                    thumbhash: nil
                )
            )
        ]

        var stickerOnly = timelineMessage(
            id: "m-sticker", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 101)
        stickerOnly.sticker = StickerRefFfi(
            packCoordinate: "30089:\(bob):pack-1",
            shortcode: "wave",
            plaintextSha256: String(repeating: "7", count: 64)
        )

        var voiceNote = timelineMessage(id: "m-voice", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 102)
        voiceNote.media = [
            .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: String(repeating: "4", count: 64),
                    plaintextSha256: String(repeating: "5", count: 64),
                    nonceHex: String(repeating: "6", count: 24),
                    fileName: "note.m4a",
                    mediaType: "audio/mp4",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: nil,
                    thumbhash: nil
                )
            )
        ]

        var captionlessVideo = timelineMessage(
            id: "m-video", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 103)
        captionlessVideo.media = [
            .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: String(repeating: "8", count: 64),
                    plaintextSha256: String(repeating: "9", count: 64),
                    nonceHex: String(repeating: "a", count: 24),
                    fileName: "clip.mp4",
                    mediaType: "video/mp4",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: "1280x720",
                    thumbhash: nil
                )
            )
        ]

        var captionlessDocument = timelineMessage(
            id: "m-doc", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 104)
        captionlessDocument.media = [
            .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: String(repeating: "b", count: 64),
                    plaintextSha256: String(repeating: "c", count: 64),
                    nonceHex: String(repeating: "d", count: 24),
                    fileName: "report.pdf",
                    mediaType: "application/pdf",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: nil,
                    thumbhash: nil
                )
            )
        ]

        var unsupportedAttachment = timelineMessage(
            id: "m-rejected-unsupported", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 105)
        unsupportedAttachment.media = [
            .rejected(
                attachmentIndex: 0,
                rejection: MediaAttachmentRejectionFfi(kind: .unsupportedFormat, detail: "legacy version")
            )
        ]

        var unreadableAttachment = timelineMessage(
            id: "m-rejected-unreadable", groupIdHex: "g1", sender: bob, plaintext: "", recordedAt: 106)
        unreadableAttachment.media = [
            .rejected(
                attachmentIndex: 0,
                rejection: MediaAttachmentRejectionFfi(kind: .invalidStructure, detail: "malformed tag")
            )
        ]

        let giphyEnvelope = RemoteGiphyMedia(
            url: try #require(URL(string: "https://media1.giphy.com/media/abc123/giphy.gif")),
            width: 400,
            height: 300,
            attribution: "Studio"
        ).wireText
        let giphyMessage = timelineMessage(
            id: "m-giphy", groupIdHex: "g1", sender: bob, plaintext: giphyEnvelope, recordedAt: 107)

        let blankNonMedia = timelineMessage(
            id: "m-blank", groupIdHex: "g1", sender: bob, plaintext: "   ", recordedAt: 108)

        runtime.installTimelinePage(
            TimelinePageFfi(
                messages: [
                    captionlessPhoto, stickerOnly, voiceNote, captionlessVideo, captionlessDocument,
                    unsupportedAttachment, unreadableAttachment, giphyMessage, blankNonMedia,
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "g1"
        )

        let page = try GlobalMessageSearchEngine.searchPage(
            client: runtime,
            accountRef: "Alice",
            localAccountId: alice,
            localDisplayName: "Alice",
            scopes: [GlobalMessageSearchScope(groupId: "g1", title: "General", hiddenMessageIDs: [])],
            query: "",
            filters: MessageSearchFilters(groupIdHex: "g1"),
            checkCancellation: {}
        )

        func snippetText(_ snippet: GlobalMessageSearchSnippet) -> String {
            snippet.leading + snippet.match + snippet.trailing
        }

        // Blank non-media row is excluded; accepted media, rejected attachments, stickers, and GIPHY rows carry preview labels.
        #expect(
            page.results.map(\.messageId) == [
                "m-giphy", "m-rejected-unreadable", "m-rejected-unsupported", "m-doc", "m-video", "m-voice",
                "m-sticker", "m-photo",
            ]
        )
        for item in page.results {
            #expect(!snippetText(item.snippet).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(
            page.results.first { $0.messageId == "m-giphy" }.map { snippetText($0.snippet) }
                == RemoteGiphyMedia.envelopePreviewText(for: giphyEnvelope))
        #expect(
            page.results.first { $0.messageId == "m-rejected-unsupported" }.map { snippetText($0.snippet) }
                == L10n.string("Unsupported attachment"))
        #expect(
            page.results.first { $0.messageId == "m-rejected-unreadable" }.map { snippetText($0.snippet) }
                == L10n.string("Attachment couldn’t be read"))
        #expect(
            page.results.first { $0.messageId == "m-doc" }.map { snippetText($0.snippet) }
                == L10n.string("Attachment"))
        #expect(
            page.results.first { $0.messageId == "m-video" }.map { snippetText($0.snippet) } == L10n.string("Video"))
        #expect(
            page.results.first { $0.messageId == "m-sticker" }.map { snippetText($0.snippet) } == L10n.string("Sticker")
        )
        #expect(
            page.results.first { $0.messageId == "m-photo" }.map { snippetText($0.snippet) } == L10n.string("Photo"))
        #expect(
            page.results.first { $0.messageId == "m-voice" }.map { snippetText($0.snippet) } == L10n.string("Audio"))
    }

    @Test func staleOpenResultValidationFailureDoesNotAttachToNewerSearchResults() async throws {
        struct TransientValidationFailure: LocalizedError {
            var errorDescription: String? { "Temporary storage read error" }
        }
        let validationGate = AsyncStream<Void>.makeStream()
        let validationReached = AsyncStream<Void>.makeStream()
        let rowA = result(0, groupId: "g1")
        let rowB = result(1, groupId: "g2")

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { request, _, _ in
                if request.filters.normalizedGroupIdHex == "g1" {
                    return GlobalMessageSearchPage(results: [rowA], nextCursor: nil)
                }
                return GlobalMessageSearchPage(results: [rowB], nextCursor: nil)
            },
            validateResult: { _, _ in
                validationReached.continuation.yield()
                // Ignore task cancellation to simulate an FFI validation call finishing late with an error.
                await Task { for await _ in validationGate.stream { break } }.value
                throw TransientValidationFailure()
            }
        )
        defer { model.dismiss() }

        model.setChatFilter("g1")
        await settle(model)
        #expect(model.results == [rowA])

        model.openResult(rowA, query: "") { _, _ -> GlobalMessageNavigationTarget? in nil }
        let staleOpenTask = try #require(model.openResultTask)
        for await _ in validationReached.stream { break }

        // Switching chat filters loads g2's results while the older open validation is still running.
        model.setChatFilter("g2")
        await settle(model)
        #expect(model.results == [rowB])
        #expect(model.openResultError == nil)

        // Even when the suspended validation finishes late with an error, g2's results stay clean.
        validationGate.continuation.yield()
        validationGate.continuation.finish()
        await staleOpenTask.value

        #expect(model.results == [rowB])
        #expect(model.openResultError == nil)
        #expect(model.failedOpenResult == nil)
    }

    @Test func openResultFailureWhileNewerSearchIsInFlightClearsWhenNewerSearchCompletesEmptyOrFails() async throws {
        struct TransientValidationFailure: LocalizedError {
            var errorDescription: String? { "Temporary storage read error" }
        }
        struct SearchBackendFailure: LocalizedError {
            var errorDescription: String? { "Search index unavailable" }
        }

        let rowA = result(0, groupId: "g1")
        let rowB = result(1, groupId: "g2")
        let rowBPage2 = result(2, groupId: "g2")
        let nextCursorB = cursor(1)

        // Sub-case 1: Search A validation fails while Search B is still running; Search B finishes with results + cursor.
        do {
            let validationGate = AsyncStream<Void>.makeStream()
            let validationReached = AsyncStream<Void>.makeStream()
            let searchBGate = AsyncStream<Void>.makeStream()
            let searchBReached = AsyncStream<Void>.makeStream()

            let model = SidebarGlobalSearchViewModel(
                debounce: .zero,
                filteredSearchRunner: { request, cursor, _ in
                    if request.filters.normalizedGroupIdHex == "g1" {
                        return GlobalMessageSearchPage(results: [rowA], nextCursor: nil)
                    }
                    if cursor == nil {
                        searchBReached.continuation.yield()
                        for await _ in searchBGate.stream { break }
                        return GlobalMessageSearchPage(results: [rowB], nextCursor: nextCursorB)
                    }
                    return GlobalMessageSearchPage(results: [rowBPage2], nextCursor: nil)
                },
                validateResult: { _, _ in
                    validationReached.continuation.yield()
                    for await _ in validationGate.stream { break }
                    throw TransientValidationFailure()
                }
            )
            defer { model.dismiss() }

            model.setChatFilter("g1")
            await settle(model)
            #expect(model.results == [rowA])

            // Start opening rowA and suspend inside validation.
            model.openResult(rowA, query: "") { _, _ -> GlobalMessageNavigationTarget? in nil }
            let openTask = try #require(model.openResultTask)
            for await _ in validationReached.stream { break }

            // Start Search B (g2) and hold it in flight so resultsRequest is still g1.
            model.setChatFilter("g2")
            for await _ in searchBReached.stream { break }

            // Validation for Search A fails BEFORE Search B completes -> temporarily valid for A's displayed results.
            validationGate.continuation.yield()
            validationGate.continuation.finish()
            await openTask.value
            #expect(model.openResultError == "Temporary storage read error")
            #expect(model.failedOpenResult == rowA)

            // Search B completes -> clears Search A's error/failedOpenResult, keeps pagination working, and
            // blocks stale Retry actions from reopening rowA.
            searchBGate.continuation.yield()
            searchBGate.continuation.finish()
            await settle(model)

            #expect(model.results == [rowB])
            #expect(model.openResultError == nil)
            #expect(model.failedOpenResult == nil)

            var retriedObsolete = false
            model.retryFailedOpen(rowA) { _ in retriedObsolete = true }
            #expect(!retriedObsolete)

            // Pagination on Search B still works cleanly.
            model.loadMore()
            if let loadMoreTask = model.loadMoreTask {
                await loadMoreTask.value
            }
            #expect(model.results == [rowB, rowBPage2])
            #expect(model.nextCursor == nil)
        }

        // Sub-case 2: Search A validation fails while Search B is in flight; Search B returns 0 matches.
        do {
            let validationGate = AsyncStream<Void>.makeStream()
            let validationReached = AsyncStream<Void>.makeStream()
            let searchBGate = AsyncStream<Void>.makeStream()
            let searchBReached = AsyncStream<Void>.makeStream()

            let model = SidebarGlobalSearchViewModel(
                debounce: .zero,
                filteredSearchRunner: { request, _, _ in
                    if request.filters.normalizedGroupIdHex == "g1" {
                        return GlobalMessageSearchPage(results: [rowA], nextCursor: nil)
                    }
                    searchBReached.continuation.yield()
                    for await _ in searchBGate.stream { break }
                    return GlobalMessageSearchPage(results: [], nextCursor: nil)
                },
                validateResult: { _, _ in
                    validationReached.continuation.yield()
                    for await _ in validationGate.stream { break }
                    throw TransientValidationFailure()
                }
            )
            defer { model.dismiss() }

            model.setChatFilter("g1")
            await settle(model)
            model.openResult(rowA, query: "") { _, _ -> GlobalMessageNavigationTarget? in nil }
            let openTask = try #require(model.openResultTask)
            for await _ in validationReached.stream { break }

            model.setChatFilter("g2")
            for await _ in searchBReached.stream { break }

            validationGate.continuation.yield()
            validationGate.continuation.finish()
            await openTask.value
            #expect(model.openResultError != nil)

            searchBGate.continuation.yield()
            searchBGate.continuation.finish()
            await settle(model)

            #expect(model.results.isEmpty)
            #expect(model.openResultError == nil)
            #expect(model.failedOpenResult == nil)
            // Must be false so the "No matching messages" empty state is not suppressed.
            #expect(!model.hasSectionContent)
        }

        // Sub-case 3: Search A validation fails while Search B is in flight; Search B fails independently.
        do {
            let validationGate = AsyncStream<Void>.makeStream()
            let validationReached = AsyncStream<Void>.makeStream()
            let searchBGate = AsyncStream<Void>.makeStream()
            let searchBReached = AsyncStream<Void>.makeStream()

            let model = SidebarGlobalSearchViewModel(
                debounce: .zero,
                filteredSearchRunner: { request, _, _ in
                    if request.filters.normalizedGroupIdHex == "g1" {
                        return GlobalMessageSearchPage(results: [rowA], nextCursor: nil)
                    }
                    searchBReached.continuation.yield()
                    for await _ in searchBGate.stream { break }
                    throw SearchBackendFailure()
                },
                validateResult: { _, _ in
                    validationReached.continuation.yield()
                    for await _ in validationGate.stream { break }
                    throw TransientValidationFailure()
                }
            )
            defer { model.dismiss() }

            model.setChatFilter("g1")
            await settle(model)
            model.openResult(rowA, query: "") { _, _ -> GlobalMessageNavigationTarget? in nil }
            let openTask = try #require(model.openResultTask)
            for await _ in validationReached.stream { break }

            model.setChatFilter("g2")
            for await _ in searchBReached.stream { break }

            validationGate.continuation.yield()
            validationGate.continuation.finish()
            await openTask.value
            #expect(model.openResultError != nil)
            #expect(model.failedOpenResult == rowA)

            searchBGate.continuation.yield()
            searchBGate.continuation.finish()
            await settle(model)

            #expect(model.results.isEmpty)
            #expect(model.error == "Search index unavailable")
            #expect(model.openResultError == nil)
            #expect(model.failedOpenResult == nil)

            var retriedObsolete = false
            model.retryFailedOpen(rowA) { _ in retriedObsolete = true }
            #expect(!retriedObsolete)
        }
    }

    @Test func groupSenderOptionsHidePeersUntilBlockListIsKnownAndRestoreAfterUnblock() {
        let selfHex = String(repeating: "a", count: 64)
        let bobHex = String(repeating: "b", count: 64)
        let carolHex = String(repeating: "c", count: 64)

        // All group members returned unfiltered from groupSenderLoader (including Bob and Carol).
        let loadedMembers = [
            MessageSearchSenderOption(accountIdHex: selfHex, displayName: "Alice", isSelf: true),
            MessageSearchSenderOption(accountIdHex: bobHex, displayName: "Bob", isSelf: false),
            MessageSearchSenderOption(accountIdHex: carolHex, displayName: "Carol", isSelf: false),
        ]

        // Before block list is known, only self is exposed (no non-self sender leaks).
        let unknownListOptions = SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: selfHex,
            localDisplayName: "Alice",
            chats: [],
            filteredGroupIdHex: "g1",
            selectedChatMembers: loadedMembers,
            cachedGroupMembers: [:],
            results: [],
            nicknames: .none,
            blockedSenders: [],
            hasKnownBlockList: false
        )
        #expect(unknownListOptions.map(\.accountIdHex) == [selfHex])

        // Once block list loads with Bob blocked, Alice and Carol appear without reloading members.
        let bobBlockedOptions = SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: selfHex,
            localDisplayName: "Alice",
            chats: [],
            filteredGroupIdHex: "g1",
            selectedChatMembers: loadedMembers,
            cachedGroupMembers: [:],
            results: [],
            nicknames: .none,
            blockedSenders: [bobHex],
            hasKnownBlockList: true
        )
        #expect(bobBlockedOptions.map(\.accountIdHex) == [selfHex, carolHex])

        // Once Bob is unblocked, Bob reappears immediately from the retained member list.
        let unblockedOptions = SidebarMessageSearchFilterOptions.senderOptions(
            localAccountIdHex: selfHex,
            localDisplayName: "Alice",
            chats: [],
            filteredGroupIdHex: "g1",
            selectedChatMembers: loadedMembers,
            cachedGroupMembers: [:],
            results: [],
            nicknames: .none,
            blockedSenders: [],
            hasKnownBlockList: true
        )
        #expect(unblockedOptions.map(\.accountIdHex) == [selfHex, bobHex, carolHex])
    }

    @Test func removingFilteredChatFromVisibleScopeClearsPhantomChatFilter() async {
        var seenRequests: [MessageSearchRequest] = []
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            filteredSearchRunner: { [self] request, _, _ in
                seenRequests.append(request)
                return GlobalMessageSearchPage(
                    results: [result(0, groupId: request.filters.normalizedGroupIdHex ?? "g2")], nextCursor: nil)
            }
        )
        defer { model.dismiss() }

        model.handleVisibleChatsChanged(visibleGroupIds: ["g1", "g2"])
        model.setChatFilter("g1")
        await settle(model)
        #expect(model.filters.normalizedGroupIdHex == "g1")
        #expect(model.results.count == 1)

        // Archiving or deleting g1 clears the active chat filter rather than leaving a phantom filter.
        model.handleVisibleChatsChanged(visibleGroupIds: ["g2"])
        await settle(model)
        #expect(model.filters.normalizedGroupIdHex == nil)
        #expect(!model.hasActiveFilters)
        #expect(model.results.isEmpty)

        // When a text query is also active, removing the filtered chat clears only the chat filter
        // and re-runs the search across remaining visible chats.
        model.query = "release"
        model.setChatFilter("g2")
        await settle(model)
        #expect(model.filters.normalizedGroupIdHex == "g2")

        model.handleVisibleChatsChanged(visibleGroupIds: ["g3"])
        await settle(model)
        #expect(model.filters.normalizedGroupIdHex == nil)
        #expect(model.query == "release")
        #expect(seenRequests.last?.filters.normalizedGroupIdHex == nil)
    }

    @Test func dateRangeUpperBoundSnapsToExactLocalMidnightAcrossMidnightSkippingDST() throws {
        // America/Havana (2026-03-08) and America/Santiago (2026-09-06) spring forward across
        // midnight (00:00 -> 01:00), so startOfDay on the transition day is 01:00 local time.
        let cases: [(tz: String, year: Int, month: Int, day: Int)] = [
            ("America/Havana", 2026, 3, 8),
            ("America/Santiago", 2026, 9, 6),
        ]

        for testCase in cases {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = try #require(TimeZone(identifier: testCase.tz))
            let dstDay = try #require(
                cal.date(from: DateComponents(year: testCase.year, month: testCase.month, day: testCase.day, hour: 12))
            )
            let nextDayMidnight = try #require(
                cal.date(
                    from: DateComponents(year: testCase.year, month: testCase.month, day: testCase.day + 1, hour: 0))
            )

            let bounds = MessageSearchDateRange(startDate: dstDay, endDate: dstDay).unixBounds(calendar: cal)
            #expect(!bounds.isEmptyWindow)
            #expect(bounds.since == UInt64(floor(cal.startOfDay(for: dstDay).timeIntervalSince1970)))
            // Must land on exact 00:00 of the next day, NOT 01:00.
            #expect(bounds.until == UInt64(floor(nextDayMidnight.timeIntervalSince1970)))
            let untilComponents = cal.dateComponents(
                [.hour, .minute, .second], from: Date(timeIntervalSince1970: Double(try #require(bounds.until))))
            #expect(untilComponents.hour == 0)
            #expect(untilComponents.minute == 0)
            #expect(untilComponents.second == 0)
        }
    }

    @Test func filterBarWrapsCleanlyAt300ptSidebarWidthAndDatePopoverUsesMonochromeCheckboxes() async throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let start = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 10)))
        let end = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17)))
        let bob = String(repeating: "b", count: 64)

        let model = SidebarGlobalSearchViewModel(debounce: .zero, filteredSearchRunner: nil, calendar: utc)
        model.setChatFilter("g1")
        model.setSenderFilter(bob)
        model.setDateRangeFilter(MessageSearchDateRange(startDate: start, endDate: end))

        let barHost = HostedViewWindow(
            SidebarMessageSearchFilterBar(
                model: model,
                chatOptions: [MessageSearchChatOption(groupIdHex: "g1", title: "Engineering Standup")],
                senderOptions: [MessageSearchSenderOption(accountIdHex: bob, displayName: "Alexander", isSelf: false)],
                isDatePopoverPresented: .constant(false),
                calendar: utc,
                now: { end }
            )
            .environment(\.locale, Locale(identifier: "en_US"))
            .padding(.horizontal, 12)
            .frame(width: 300),
            size: CGSize(width: 300, height: 80)
        )
        defer { barHost.close() }

        let renderedChips = await barHost.settleDrawing { rep in
            DrawnText.contains("Engineering Standup", in: rep)
                && DrawnText.contains("Alexander", in: rep)
                && DrawnText.contains("Dec 10", in: rep)
        }
        #expect(renderedChips != nil)

        var range: MessageSearchDateRange? = MessageSearchDateRange(startDate: start, endDate: end)
        let popoverHost = HostedViewWindow(
            SidebarMessageSearchDatePopover(
                dateRange: Binding(get: { range }, set: { range = $0 }),
                calendar: utc,
                now: { end }
            )
            .environment(\.locale, Locale(identifier: "en_US")),
            size: CGSize(width: 300, height: 260)
        )
        defer { popoverHost.close() }

        let renderedPopover = await popoverHost.settleDrawing { rep in
            DrawnText.contains("From", in: rep) && DrawnText.contains("To", in: rep)
        }
        #expect(renderedPopover != nil)
    }
}

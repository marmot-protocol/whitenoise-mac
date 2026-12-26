//
//  ChatListSearchTests.swift
//  whitenoise-macTests
//
//  Chat-list search runs in MDK: `chatListQueryIds` over `Any[Text, MessageText]` picks the
//  matches, a `GroupIds` window draws them, and Select All and bulk actions read the same query.
//

import Foundation
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

struct ChatListSearchTests: WorkspaceTestSupport {
    @MainActor
    @Test func typingAFilterNameKeepsTheWholePrefix() {
        let menu = ChatListFilterMorphModel(
            selection: .active, showsSearch: true, capsule: .zero, newChat: nil, menu: .zero)
        for letter in "unread" { menu.typeSelect(String(letter), locale: Locale(identifier: "en_US")) }
        #expect(menu.highlighted == .unread)

        let spanishMenu = ChatListFilterMorphModel(
            selection: .active, showsSearch: true, capsule: .zero, newChat: nil, menu: .zero)
        let spanish = Locale(identifier: "es")
        for letter in "chats" { spanishMenu.typeSelect(String(letter), locale: spanish) }
        #expect(spanishMenu.highlighted == .active)
        let continuesTyping = spanishMenu.extendPrefixWithSpace(locale: spanish)
        #expect(continuesTyping)
        for letter in "abandonados" { spanishMenu.typeSelect(String(letter), locale: spanish) }
        #expect(!spanishMenu.extendPrefixWithSpace(locale: spanish))
        #expect(spanishMenu.highlighted == .left)
    }

    @MainActor
    @Test func combinedSidebarRetriesMessageSearchAndOpensTheQueryThatMatched() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccount)
        let runtime = searchRuntime(groupIds: ["Design"])
        let chats = ChatListViewModel(account: account, runtime: runtime)
        let chatSearch = ChatListSearchViewModel(accountRef: account.id, runtime: runtime, debounce: .zero)
        let query = try #require(ChatListSearchQuery.matches(text: "review", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["Design"]
        let hit = GlobalMessageSearchResult(
            messageId: "m1", groupId: "elsewhere", chatTitle: "Plans",
            senderName: "Another display name", timelineAt: 1_760_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "Please ", match: "review", trailing: " the sketch"),
            senderId: account.accountIdHex)
        var attempts: [String] = []
        let pending = AsyncStream<Void>.makeStream()
        defer { pending.continuation.finish() }
        let messages = SidebarGlobalSearchViewModel(debounce: .zero) { text, _ in
            attempts.append(text)
            if attempts.count == 1 { throw URLError(.notConnectedToInternet) }
            if text == "updated" {
                for await _ in pending.stream { break }
                return []
            }
            return [hit]
        }
        var opened: (GlobalMessageSearchResult, String)?
        workspace.searchText = "review"
        let host = HostedViewWindow(
            ChatListDrawerView(
                model: chats, search: chatSearch, globalSearch: messages,
                onOpenGlobalSearchResult: { opened = ($0, $1) }
            )
            .environment(workspace).environment(\.locale, Locale(identifier: "en"))
            .frame(width: 420, height: 640),
            size: CGSize(width: 420, height: 640))
        defer { host.close() }

        #expect(await host.settle { messages.error != nil && chatSearch.phase == .ready })
        let failure = try #require(await host.settleDrawing { DrawnText.contains("Try Again", in: $0) })
        #expect(DrawnText.contains("Chat Design", in: failure))
        host.click(at: try #require(DrawnText.center(of: "Again", in: failure)))

        #expect(await host.settle { messages.results == [hit] })
        let matches = try #require(await host.settleDrawing { DrawnText.contains("the sketch", in: $0) })
        #expect(DrawnText.contains("Chat Design", in: matches))
        #expect(DrawnText.contains("Plans", in: matches))
        #expect(DrawnText.contains("By: You", in: matches))
        #expect(attempts == ["review", "review"])
        workspace.searchText = "updated"
        #expect(await host.settle { attempts.last == "updated" && messages.isSearching })
        let previousMatches = try #require(await host.settleDrawing { DrawnText.contains("the sketch", in: $0) })
        host.click(at: try #require(DrawnText.center(of: "sketch", in: previousMatches)))
        #expect(await host.settle { opened != nil })
        #expect(opened?.0 == hit)
        #expect(opened?.1 == "review")
    }

    // MARK: - Query construction

    @Test func aSearchMatchesTitlesAndMessageTextInTheBaseView() {
        let query = ChatListSearchQuery.matches(text: "  Book club \n", view: .archived)
        #expect(
            query
                == ChatListViewQueryFfi(
                    view: .archived,
                    filter: [.any(children: [1, 2]), .text(text: "Book club"), .messageText(text: "Book club")]
                ))
        #expect(ChatListSearchQuery.matches(text: "   ", view: .chats) == nil)
        #expect(ChatListSearchQuery.matches(text: "", view: .chats) == nil)
    }

    @MainActor
    @Test func everyDrawerTabSearchesItsOwnView() {
        #expect(ChatListFilter.active.chatListView == .chats)
        #expect(ChatListFilter.unread.chatListView == .unread)
        #expect(ChatListFilter.archived.chatListView == .archived)
        #expect(ChatListFilter.left.chatListView == .left)
        #expect(ChatListFilter.invites.chatListView == .chats)
    }

    /// MDK has no Invites view, so the tab is the inbox narrowed to `PendingInvite`; Select All
    /// and bulk actions read that query instead of the whole inbox.
    @MainActor
    @Test func theInvitesTabIsTheInboxNarrowedToPendingInvites() {
        #expect(ChatListFilter.invites.chatListCondition == .pendingInvite)
        #expect(
            ChatListFilter.invites.unfilteredQuery
                == ChatListViewQueryFfi(view: .chats, filter: [.condition(condition: .pendingInvite)]))
        for filter in [ChatListFilter.active, .unread, .archived, .left] {
            #expect(filter.chatListCondition == nil)
            #expect(filter.unfilteredQuery == ChatListSearchQuery.unfiltered(filter.chatListView))
        }
    }

    @Test func aSearchInTheInvitesTabStillRequiresAPendingInvite() {
        let query = ChatListSearchQuery.matches(text: " club ", view: .chats, condition: .pendingInvite)
        #expect(
            query
                == ChatListViewQueryFfi(
                    view: .chats,
                    filter: [
                        .all(children: [1, 2]), .condition(condition: .pendingInvite), .any(children: [3, 4]),
                        .text(text: "club"), .messageText(text: "club"),
                    ]
                ))
        #expect(ChatListSearchQuery.matches(text: " ", view: .chats, condition: .pendingInvite) == nil)
    }

    /// An invite accepted from the results stops meeting the condition, so it leaves the window.
    @Test func theInvitesResultsWindowKeepsTheCondition() {
        let window = ChatListSearchQuery.window(showing: ["a", "b"], view: .chats, condition: .pendingInvite)
        #expect(
            window.filter == [
                .all(children: [1, 2]), .condition(condition: .pendingInvite), .groupIds(groupIds: ["a", "b"]),
            ])
    }

    @MainActor
    @Test func invitesSelectAllCountsOnlyPendingInvites() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        for (groupIdHex, pending) in [("invite", true), ("chat", false)] {
            var group = messageGroup()
            group.groupIdHex = groupIdHex
            group.name = "Chat \(groupIdHex)"
            group.pendingConfirmation = pending
            runtime.installGroupDetailsRecord(GroupDetailsFfi(group: group, members: []))
        }
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime, refreshDelay: .zero)
        selection.updateVisibleChats(["invite"], query: ChatListFilter.invites.unfilteredQuery, isWindowed: true)
        selection.begin(with: "invite")
        await selection.viewIdsTask?.value

        #expect(selection.selectableIds == ["invite"])
    }

    /// The text appears twice, and MDK allows 1024 bytes across both nodes.
    @Test func searchTextIsCutToHalfOfMDKsTextBudgetOnACharacterBoundary() throws {
        let query = try #require(ChatListSearchQuery.matches(text: String(repeating: "é", count: 400), view: .chats))
        guard case .text(let text) = query.filter[1] else {
            Issue.record("Expected a Text node")
            return
        }
        #expect(text.utf8.count == 512)
        #expect(text == String(repeating: "é", count: 256))
    }

    @Test func theResultsWindowListsIdsAndNeverMessageText() {
        let ids = (0..<600).map { "g\($0)" }
        let window = ChatListSearchQuery.window(showing: ids, view: .unread)
        #expect(window.view == .unread)
        #expect(window.filter == [.groupIds(groupIds: Array(ids.prefix(500)))])
    }

    // MARK: - Search model

    @MainActor
    @Test func resultsAreTheIdsMDKMatchedNotAHostFilter() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        // Every fixture is titled "Chat …"; MDK picks only two, and only those are shown.
        runtime.chatListQueryIdsByQuery[query] = ["c", "a"]
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("chat", view: .chats)
        #expect(search.phase == .searching)
        await search.loadTask?.value

        #expect(search.phase == .ready)
        #expect(search.matchesQuery == query)
        #expect(search.matchIds == ["c", "a"])
        #expect(Set(search.rows.map(\.row.groupIdHex)) == ["a", "c"])
        #expect(runtime.chatListQueryIdsCalls == [query])
        #expect(
            runtime.openChatListQueryWindowCalls.map(\.query) == [
                ChatListSearchQuery.window(showing: ["c", "a"], view: .chats)
            ])
    }

    /// The old host filter matched a row's localized subtitle, so "direct" found every DM.
    @MainActor
    @Test func typingDirectNoLongerMatchesEveryDirectMessage() async throws {
        let runtime = searchRuntime(groupIds: ["dm-1", "dm-2"], isDirect: true)
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("direct", view: .chats)
        await search.loadTask?.value

        #expect(search.phase == .ready)
        #expect(search.matchIds.isEmpty)
        #expect(search.rows.isEmpty)
        #expect(runtime.openChatListQueryWindowCalls.isEmpty)
    }

    @MainActor
    @Test func blankTextEndsTheSearchWithoutAskingMDK() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("  ", view: .chats)

        #expect(search.phase == .inactive)
        #expect(search.matchesQuery == nil)
        #expect(runtime.chatListQueryIdsCalls.isEmpty)
    }

    @MainActor
    @Test func aSearchWaitsOutChatPresentationNotReadyWithoutShowingRows() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.chatListQueryErrors = [MarmotKitError.ChatPresentationNotReady]
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("chat", view: .chats)
        #expect(search.phase == .searching)
        #expect(search.rows.isEmpty)
        await search.loadTask?.value

        #expect(runtime.chatListQueryIdsCalls.count == 2)
        #expect(search.phase == .ready)
        #expect(search.rows.map(\.row.groupIdHex) == ["a"])
    }

    /// Presentation that never becomes ready must end in a failure the user can act on, not a
    /// spinner that never stops.
    @Test func waitingOutChatPresentationNotReadyIsBounded() async throws {
        var attempts = 0
        do {
            _ = try await ChatListNotReadyRetry.run(initialDelay: .zero) { () async throws -> [String] in
                attempts += 1
                throw MarmotKitError.ChatPresentationNotReady
            }
            Issue.record("Expected the retry to give up")
        } catch MarmotKitError.ChatPresentationNotReady {
            // The last refusal is what the caller reports.
        }
        #expect(attempts == ChatListNotReadyRetry.defaultMaxAttempts)
    }

    @MainActor
    @Test func aRefusedQueryFailsTheSearchInsteadOfShowingNothingAsAResult() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        runtime.chatListQueryErrors = [MarmotKitError.InvalidChatListQuery(reason: .textTooLong)]
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("chat", view: .chats)
        await search.loadTask?.value

        #expect(search.phase == .failed)
        #expect(search.rows.isEmpty)
    }

    @MainActor
    @Test func aFailedSearchCanBeRunAgainWithTheSameText() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.chatListQueryErrors = [MarmotKitError.Io(details: "disk")]
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("chat", view: .chats)
        await search.loadTask?.value
        #expect(search.phase == .failed)

        search.search("chat", view: .chats)
        await search.loadTask?.value

        #expect(runtime.chatListQueryIdsCalls == [query, query])
        #expect(search.phase == .ready)
        #expect(search.rows.map(\.row.groupIdHex) == ["a"])
    }

    /// A locked store clears on its own; the first open of the results window is tried again
    /// rather than failing the search with the query unchanged.
    @MainActor
    @Test func aBusyStoreWhileOpeningTheResultsWindowIsTriedAgain() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.openChatListQueryWindowErrors = [
            MarmotKitError.StorageBusy(details: "locked"), MarmotKitError.StorageBusy(details: "locked"),
        ]
        let search = ChatListSearchViewModel(
            accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)

        search.search("chat", view: .chats)
        await search.loadTask?.value

        #expect(runtime.openChatListQueryWindowCalls.count == 3)
        #expect(search.phase == .ready)
        #expect(search.rows.map(\.row.groupIdHex) == ["a"])
    }

    @MainActor
    @Test func aRefusedResultsWindowFailsTheSearchWithoutRetrying() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.openChatListQueryWindowErrors = [MarmotKitError.InvalidChatListQuery(reason: .tooManyGroupIds)]
        let search = ChatListSearchViewModel(
            accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)

        search.search("chat", view: .chats)
        await search.loadTask?.value

        #expect(runtime.openChatListQueryWindowCalls.count == 1)
        #expect(search.phase == .failed)
    }

    @MainActor
    @Test func aResultsWindowThatStaysBusyFailsAfterABoundedNumberOfAttempts() async throws {
        let runtime = searchRuntime(groupIds: ["a"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.openChatListQueryWindowErrors = Array(
            repeating: MarmotKitError.StorageBusy(details: "locked"), count: ChatListWindowRetry.maxOpenAttempts + 1)
        let search = ChatListSearchViewModel(
            accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)

        search.search("chat", view: .chats)
        await search.loadTask?.value

        #expect(runtime.openChatListQueryWindowCalls.count == ChatListWindowRetry.maxOpenAttempts)
        #expect(search.phase == .failed)
    }

    /// MDK takes at most 500 ids in a `GroupIds` node: the window shows the first 500 in display
    /// order and flags the rest, while Select All still reaches every match.
    @MainActor
    @Test func pastFiveHundredMatchesTheWindowShowsTheFirstFiveHundredAndSaysSo() async throws {
        let ids = (0..<600).map { "g\($0)" }
        let runtime = searchRuntime(groupIds: Array(ids.prefix(3)))
        let query = try #require(ChatListSearchQuery.matches(text: "g", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ids
        let search = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero)

        search.search("g", view: .chats)
        await search.loadTask?.value

        #expect(search.phase == .ready)
        #expect(search.isTruncated)
        #expect(search.matchIds.count == 600)
        let window = try #require(runtime.openChatListQueryWindowCalls.first?.query)
        #expect(window.filter == [.groupIds(groupIds: Array(ids.prefix(500)))])

        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(search.rows.map(\.row.groupIdHex), query: query, isWindowed: true)
        selection.begin(with: "g0")
        await selection.viewIdsTask?.value
        selection.selectAll()
        #expect(selection.orderedSelection.count == 600)
    }

    // MARK: - Paging the results window

    /// MDK retains at most 200 rows around the visible anchor. Paging forward follows the anchor
    /// the rows on screen set, every command runs on the sequence the one before it installed,
    /// and the rows the window let go of page back in from the top.
    @MainActor
    @Test func pagingFollowsTheVisibleAnchorOneCommandAtATime() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowPages = [
                pagedSnapshot(sequence: 3, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false),
                pagedSnapshot(sequence: 4, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            ]
        }
        #expect(search.model.hasMoreRows)
        // Nothing comes before the first page, so its first row appearing asks for nothing.
        search.model.pageBackward()

        search.model.setVisibleAnchor(groupIdHex: "b")
        search.model.pageForward()
        // A second appearance of the last row while the page is queued asks for nothing more.
        search.model.pageForward()
        await search.model.windowCommandTask?.value

        #expect(search.window.commands == [.anchor("b", sequence: 1), .page(.forward, sequence: 2)])
        #expect(search.model.rows.map(\.row.groupIdHex) == ["b", "c"])
        #expect(!search.model.hasMoreRows)

        search.model.pageBackward()
        await search.model.windowCommandTask?.value
        #expect(search.window.commands.last == .page(.backward, sequence: 3))
        #expect(search.model.rows.map(\.row.groupIdHex) == ["a", "b"])
    }

    @MainActor
    @Test func anAnchorOutsideTheWindowIsNeverSent() async throws {
        let search = try await pagedSearch()

        search.model.setVisibleAnchor(groupIdHex: "c")
        await search.model.windowCommandTask?.value

        #expect(search.window.commands.isEmpty)
    }

    /// The last row's `onAppear` does not fire again while it stays on screen, so a page that
    /// failed once and was dropped would leave the later matches unreachable.
    @MainActor
    @Test func aFailedPageIsTriedAgainUntilItLands() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowPageErrors = [
                MarmotKitError.AccountWorkerBusy, MarmotKitError.ChatWindowStale,
            ]
            runtime.chatListQueryWindowPages = [
                pagedSnapshot(sequence: 2, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false)
            ]
        }

        search.model.pageForward()
        await search.model.windowCommandTask?.value

        #expect(search.window.commands == Array(repeating: .page(.forward, sequence: 1), count: 3))
        #expect(search.model.rows.map(\.row.groupIdHex) == ["b", "c"])
    }

    @MainActor
    @Test func aPageThatKeepsFailingStopsAfterABoundedNumberOfAttempts() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowPageErrors = Array(
                repeating: MarmotKitError.Io(details: "disk"), count: ChatListWindowRetry.maxPageAttempts + 1)
        }

        search.model.pageForward()
        await search.model.windowCommandTask?.value

        #expect(search.window.commands.count == ChatListWindowRetry.maxPageAttempts)
        #expect(search.model.rows.map(\.row.groupIdHex) == ["a", "b"])
    }

    /// MDK refuses a malformed page the same way every time, so it is not retried, and the next
    /// appearance of the last row may still ask again.
    @MainActor
    @Test func aRefusedPageIsNotRetriedButCanBeAskedForAgain() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowPageErrors = [MarmotKitError.ChatWindowInvalidLimit]
        }

        search.model.pageForward()
        await search.model.windowCommandTask?.value
        #expect(search.window.commands == [.page(.forward, sequence: 1)])

        search.model.pageForward()
        await search.model.windowCommandTask?.value
        #expect(search.window.commands == [.page(.forward, sequence: 1), .page(.forward, sequence: 1)])
    }

    // MARK: - Observing the results window

    /// A transient read failure used to end observation for the rest of the query, so the rows
    /// shown stopped following archives and renames. The same window is reopened instead.
    @MainActor
    @Test func aRetryableWindowReadFailureReopensTheSameWindow() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowNextErrors = [MarmotKitError.Io(details: "disk")]
            runtime.chatListQueryWindowEndsWhenExhausted = true
        }

        await search.model.windowTask?.value

        let opened = search.runtime.openChatListQueryWindowCalls.map(\.query)
        #expect(opened.count == 2)
        #expect(Set(opened).count == 1)
        #expect(search.model.phase == .ready)
        #expect(search.model.rows.map(\.row.groupIdHex) == ["a", "b"])
        // Commands now go to the reopened window.
        search.model.pageForward()
        await search.model.windowCommandTask?.value
        #expect(search.window.commands.isEmpty)
        #expect(search.runtime.chatListQueryWindows.last?.commands == [.page(.forward, sequence: 1)])
    }

    @MainActor
    @Test func aRefusedWindowReadStopsObservingAndKeepsTheRowsShown() async throws {
        let search = try await pagedSearch { runtime in
            runtime.chatListQueryWindowNextErrors = [MarmotKitError.ChatWindowQuery(details: "refused")]
        }

        await search.model.windowTask?.value

        #expect(search.runtime.openChatListQueryWindowCalls.count == 1)
        #expect(search.model.phase == .ready)
        #expect(search.model.rows.map(\.row.groupIdHex) == ["a", "b"])
    }

    /// Cancelling the search cancels every queued Swift window-command task (so a chained follow-up
    /// command never starts) and lets the active fake command witness cancellation. Already-submitted
    /// Rust commands survive caller cancellation in MDK, so this guards host queue/task teardown.
    @MainActor
    @Test func cancellingASearchCancelsAllQueuedWindowCommandsNotOnlyTheLast() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b", "c"]

        let anchorGate = AsyncFfiGate()
        anchorGate.isEnabled = true
        defer { anchorGate.release() }
        let anchorCancelled = OSAllocatedUnfairLock(initialState: false)
        let window = FakeChatListWindowSubscription(
            initial: pagedSnapshot(sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            advancesSequence: true,
            anchorGate: anchorGate,
            onAnchorCancelled: { anchorCancelled.withLock { $0 = true } }
        )
        runtime.scriptedChatListQueryWindows = [window]

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("chat", view: .chats)
        await model.loadTask?.value

        // Queue an anchor command (which parks) followed by a page command chained behind it.
        model.setVisibleAnchor(groupIdHex: "b")
        await anchorGate.waitUntilReached()
        model.pageForward()
        let queuedTail = try #require(model.windowCommandTask)

        model.stop()
        anchorGate.release()
        await queuedTail.value

        #expect(anchorCancelled.withLock { $0 })
        #expect(window.commands == [.anchor("b", sequence: 1)])
        #expect(model.phase == .inactive)
    }

    @MainActor
    @Test func cancelledEarlierPageCommandCannotClearNewerQueryPagingLock() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let firstQuery = try #require(ChatListSearchQuery.matches(text: "first", view: .chats))
        let secondQuery = try #require(ChatListSearchQuery.matches(text: "second", view: .chats))
        runtime.chatListQueryIdsByQuery[firstQuery] = ["a", "b", "c"]
        runtime.chatListQueryIdsByQuery[secondQuery] = ["a", "b", "c"]

        let firstPageGate = AsyncFfiGate()
        firstPageGate.isEnabled = true
        let secondPageGate = AsyncFfiGate()
        secondPageGate.isEnabled = true
        defer {
            firstPageGate.release()
            secondPageGate.release()
        }

        let firstWindow = FakeChatListWindowSubscription(
            initial: pagedSnapshot(
                generation: "query-1", sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            pages: [
                pagedSnapshot(
                    generation: "query-1", sequence: 2, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false)
            ],
            pageGate: firstPageGate
        )
        let secondWindow = FakeChatListWindowSubscription(
            initial: pagedSnapshot(
                generation: "query-2", sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            pages: [
                pagedSnapshot(
                    generation: "query-2", sequence: 2, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false)
            ],
            pageGate: secondPageGate
        )
        runtime.scriptedChatListQueryWindows = [firstWindow, secondWindow]

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("first", view: .chats)
        await model.loadTask?.value
        model.pageForward()
        let firstCommand = try #require(model.windowCommandTask)
        await firstPageGate.waitUntilReached()

        // Switch to a second query and start paging forward on its window while the first page is still parked.
        model.search("second", view: .chats)
        await model.loadTask?.value
        model.pageForward()
        let secondCommand = try #require(model.windowCommandTask)
        await secondPageGate.waitUntilReached()

        // Let the cancelled first query's page command unwind completely; it must not clear the
        // second query's forward-paging lock.
        firstPageGate.release()
        await firstCommand.value

        model.pageForward()
        secondPageGate.release()
        await secondCommand.value
        await model.windowCommandTask?.value

        #expect(secondWindow.commands == [.page(.forward, sequence: 1)])
        #expect(model.rows.map(\.row.groupIdHex) == ["b", "c"])
        model.stop()
    }

    @MainActor
    @Test func equalSequenceAndWrongGenerationSnapshotsAreIgnored() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b", "c"]

        let nextGate = AsyncFfiGate()
        nextGate.isEnabled = true
        defer { nextGate.release() }
        let window = FakeChatListWindowSubscription(
            initial: pagedSnapshot(
                generation: "gen-1", sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            updates: [
                // Equal-sequence stream echo with stale rows arriving after `pageForward` installed seq 2.
                pagedSnapshot(
                    generation: "gen-1", sequence: 2, rows: ["a"], hasMoreBefore: false, hasMoreAfter: true),
                // Mismatched generation snapshot with higher sequence.
                pagedSnapshot(
                    generation: "gen-2", sequence: 99, rows: ["c"], hasMoreBefore: false, hasMoreAfter: false),
            ],
            pages: [
                pagedSnapshot(
                    generation: "gen-1", sequence: 2, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false)
            ],
            endsWhenExhausted: true,
            nextGate: nextGate
        )
        runtime.scriptedChatListQueryWindows = [window]

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("chat", view: .chats)
        await model.loadTask?.value
        await nextGate.waitUntilReached()

        model.pageForward()
        await model.windowCommandTask?.value
        #expect(model.rows.map(\.row.groupIdHex) == ["b", "c"])

        nextGate.release()
        await model.windowTask?.value

        #expect(model.rows.map(\.row.groupIdHex) == ["b", "c"])
        #expect(!model.hasMoreRows)
        model.stop()
    }

    @MainActor
    @Test func reopeningAWindowCancelsOldCommandsAndAllowsFreshPaging() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b", "c"]

        let firstPageGate = AsyncFfiGate()
        firstPageGate.isEnabled = true
        let nextErrorGate = AsyncFfiGate()
        nextErrorGate.isEnabled = true
        defer {
            firstPageGate.release()
            nextErrorGate.release()
        }

        let firstWindow = FakeChatListWindowSubscription(
            initial: pagedSnapshot(
                generation: "gen-1", sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            pages: [
                pagedSnapshot(
                    generation: "gen-1", sequence: 2, rows: ["a"], hasMoreBefore: false, hasMoreAfter: true)
            ],
            nextErrors: [MarmotKitError.Io(details: "disk")],
            nextGate: nextErrorGate,
            pageGate: firstPageGate
        )
        let reopenedWindow = FakeChatListWindowSubscription(
            initial: pagedSnapshot(
                generation: "gen-2", sequence: 1, rows: ["a", "b"], hasMoreBefore: false, hasMoreAfter: true),
            pages: [
                pagedSnapshot(
                    generation: "gen-2", sequence: 2, rows: ["b", "c"], hasMoreBefore: true, hasMoreAfter: false)
            ],
            endsWhenExhausted: true
        )
        runtime.scriptedChatListQueryWindows = [firstWindow, reopenedWindow]

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("chat", view: .chats)
        await model.loadTask?.value
        await nextErrorGate.waitUntilReached()

        // Park a forward page on the first window, then trigger a retryable read error so
        // `observeWindow` reopens `reopenedWindow` while the old page is still in flight.
        model.pageForward()
        let stalePageCommand = try #require(model.windowCommandTask)
        await firstPageGate.waitUntilReached()

        nextErrorGate.release()
        await model.windowTask?.value
        #expect(runtime.openChatListQueryWindowCalls.count == 2)

        // The reopened window must accept a fresh forward page immediately, even before the dead
        // window's page call unwinds. Bound waiting so a regression fails fast instead of blocking
        // behind `firstPageGate`.
        model.pageForward()
        await Self.waitUntil(timeout: .seconds(2)) {
            reopenedWindow.commands == [.page(.forward, sequence: 1)]
                && model.rows.map(\.row.groupIdHex) == ["b", "c"]
        }
        #expect(reopenedWindow.commands == [.page(.forward, sequence: 1)])
        #expect(model.rows.map(\.row.groupIdHex) == ["b", "c"])

        firstPageGate.release()
        await stalePageCommand.value
        #expect(model.rows.map(\.row.groupIdHex) == ["b", "c"])
        model.stop()
    }

    @MainActor
    @Test func newerQueryWinsOverOutOfOrderEarlierQuery() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        let firstQuery = try #require(ChatListSearchQuery.matches(text: "first", view: .chats))
        let secondQuery = try #require(ChatListSearchQuery.matches(text: "second", view: .chats))

        let firstQueryGate = AsyncFfiGate()
        firstQueryGate.isEnabled = true
        defer { firstQueryGate.release() }
        runtime.chatListQueryIdsHandler = { query in
            if query == firstQuery {
                await firstQueryGate.passIfArmed()
                return ["a"]
            }
            return ["b"]
        }

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("first", view: .chats)
        let firstLoad = try #require(model.loadTask)
        await firstQueryGate.waitUntilReached()

        model.search("second", view: .chats)
        await model.loadTask?.value
        #expect(model.phase == .ready)
        #expect(model.matchesQuery == secondQuery)
        #expect(model.rows.map(\.row.groupIdHex) == ["b"])

        firstQueryGate.release()
        await firstLoad.value
        #expect(model.phase == .ready)
        #expect(model.matchesQuery == secondQuery)
        #expect(model.rows.map(\.row.groupIdHex) == ["b"])
        model.stop()
    }

    @MainActor
    @Test func nilInitialWindowSnapshotFailsCleanly() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        let query = try #require(ChatListSearchQuery.matches(text: "missing", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a"]
        runtime.scriptedChatListQueryWindows = [FakeChatListWindowSubscription(initial: nil)]

        let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
        model.search("missing", view: .chats)
        await model.loadTask?.value

        #expect(model.matchesQuery == query)
        #expect(model.phase == .failed)
        #expect(model.matchIds.isEmpty)
        model.stop()
    }

    // MARK: - Selection during a search

    @MainActor
    @Test func selectAllDuringASearchCountsEveryMatchMDKReports() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c", "d"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b", "d"]
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        // Only the window's first rows are on screen.
        selection.updateVisibleChats(["a", "b"], query: query, isWindowed: true)

        selection.begin(with: "a")
        await selection.viewIdsTask?.value
        selection.selectAll()

        #expect(runtime.chatListQueryIdsCalls == [query])
        #expect(runtime.chatListIdsCallCount == 0)
        #expect(selection.selectedIds == ["a", "b", "d"])
        #expect(selection.orderedSelection == ["a", "b", "d"])
    }

    /// Selecting chats, typing a search that matches none of them, then erasing it used to come
    /// back to an empty selection: the no-match list reconciled every pick away.
    @MainActor
    @Test func erasingASearchThatMatchedNothingRestoresTheSelection() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let inbox = ChatListSearchQuery.unfiltered(.chats)
        let noMatch = try #require(ChatListSearchQuery.matches(text: "zzz", view: .chats))
        runtime.chatListQueryIdsByQuery[noMatch] = []
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a", "b", "c"], query: inbox, isWindowed: true)
        selection.begin(with: "a")
        selection.toggle("b")
        await selection.viewIdsTask?.value
        #expect(selection.selectedIds == ["a", "b"])

        selection.updateVisibleChats([], query: noMatch, isWindowed: true)
        await selection.viewIdsTask?.value
        // Nothing on screen is selected, so no count or batch reaches the hidden chats.
        #expect(selection.selectedIds.isEmpty)
        #expect(selection.orderedSelection.isEmpty)
        #expect(selection.isActive)

        selection.updateVisibleChats(["a", "b", "c"], query: inbox, isWindowed: true)
        await selection.viewIdsTask?.value

        #expect(selection.selectedIds == ["a", "b"])
        #expect(selection.selectionHiddenBySearch.isEmpty)
    }

    @MainActor
    @Test func erasingASearchRestoresTheSelectedChatsItDidNotMatch() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let inbox = ChatListSearchQuery.unfiltered(.chats)
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["b", "c"]
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a", "b", "c"], query: inbox, isWindowed: true)
        selection.begin(with: "a")
        selection.toggle("b")
        await selection.viewIdsTask?.value

        selection.updateVisibleChats(["b", "c"], query: query, isWindowed: true)
        await selection.viewIdsTask?.value
        #expect(selection.selectedIds == ["b"])
        selection.toggle("c")

        selection.updateVisibleChats(["a", "b", "c"], query: inbox, isWindowed: true)
        await selection.viewIdsTask?.value

        #expect(selection.selectedIds == ["a", "b", "c"])
    }

    @MainActor
    @Test func endingSelectionDuringASearchForgetsTheChatsItHid() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        let inbox = ChatListSearchQuery.unfiltered(.chats)
        let noMatch = try #require(ChatListSearchQuery.matches(text: "zzz", view: .chats))
        runtime.chatListQueryIdsByQuery[noMatch] = []
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a", "b"], query: inbox, isWindowed: true)
        selection.begin(with: "a")
        await selection.viewIdsTask?.value
        selection.updateVisibleChats([], query: noMatch, isWindowed: true)
        await selection.viewIdsTask?.value

        selection.end()
        selection.updateVisibleChats(["a", "b"], query: inbox, isWindowed: true)
        selection.begin(with: "b")
        await selection.viewIdsTask?.value

        #expect(selection.selectedIds == ["b"])
    }

    @MainActor
    @Test func aBulkActionDuringASearchRevalidatesWithTheSameQueryAndDropsVanishedChats() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b"]
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a", "b"], query: query, isWindowed: true)
        selection.begin(with: "a")
        selection.toggle("b")
        await selection.viewIdsTask?.value
        // "a" stopped matching between the pick and the click.
        runtime.chatListQueryIdsByQuery[query] = ["b"]

        await selection.setArchived(true, groupIds: selection.orderedSelection)?.value

        #expect(runtime.revalidateChatListQueryIdsCalls.map(\.query) == [query])
        #expect(runtime.revalidateChatListQueryIdsCalls.first?.groupIds == ["a", "b"])
        #expect(runtime.revalidateChatListIdsCalls.isEmpty)
        #expect(runtime.setGroupArchivedCallCount == 1)
        #expect(!selection.isActive)
    }

    /// The window's rows change on every message, reorder and page. Reading the whole view again
    /// for each, cancelling the read before, kept Select All waiting on a busy account.
    @MainActor
    @Test func rowsChangingUnderTheSameQueryReadTheViewOnceTheySettle() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b", "c"])
        let query = ChatListSearchQuery.unfiltered(.chats)
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime, refreshDelay: .zero)
        selection.updateVisibleChats(["a", "b"], query: query, isWindowed: true)
        selection.begin(with: "a")
        await selection.viewIdsTask?.value
        #expect(runtime.chatListIdsCallCount == 1)

        selection.updateVisibleChats(["b", "a"], query: query, isWindowed: true)
        selection.updateVisibleChats(["c", "b", "a"], query: query, isWindowed: true)
        // The ids already read stay in use while the refresh waits.
        #expect(selection.isScopeReady)
        await selection.viewIdsTask?.value

        #expect(runtime.chatListIdsCallCount == 2)

        // A new query reads again.
        selection.updateVisibleChats(["a"], query: ChatListSearchQuery.unfiltered(.unread), isWindowed: true)
        await selection.viewIdsTask?.value
        #expect(runtime.chatListIdsCallCount == 3)
    }

    /// The first read is not restarted by every row change, so it can finish on a busy account.
    @MainActor
    @Test func rowChangesLeaveTheFirstViewReadRunning() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        runtime.chatListIdsErrors = [MarmotKitError.ChatPresentationNotReady]
        let query = ChatListSearchQuery.unfiltered(.chats)
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime, refreshDelay: .zero)
        selection.updateVisibleChats(["a"], query: query, isWindowed: true)
        selection.begin(with: "a")
        let firstRead = try #require(selection.viewIdsTask)

        selection.updateVisibleChats(["b", "a"], query: query, isWindowed: true)
        selection.updateVisibleChats(["a", "b"], query: query, isWindowed: true)
        await firstRead.value
        // The rows changed while it ran, so one more read follows it (and only one).
        await selection.viewIdsTask?.value

        #expect(!firstRead.isCancelled)
        // The not-ready retry, then the follow-up.
        #expect(runtime.chatListIdsCallCount == 3)
        #expect(selection.viewIds == ["a", "b"])
    }

    @MainActor
    @Test func aFailedViewReadIsTriedAgainOnTheNextRowChange() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        runtime.chatListIdsErrors = [MarmotKitError.Io(details: "disk")]
        let query = ChatListSearchQuery.unfiltered(.chats)
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a", "b"], query: query, isWindowed: true)
        selection.begin(with: "a")
        await selection.viewIdsTask?.value
        #expect(!selection.isScopeReady)

        selection.updateVisibleChats(["b", "a"], query: query, isWindowed: true)
        await selection.viewIdsTask?.value

        #expect(runtime.chatListIdsCallCount == 2)
        #expect(selection.isScopeReady)
    }

    @MainActor
    @Test func bulkActionsStayDisabledUntilTheSearchsMatchesAreReady() async throws {
        let runtime = searchRuntime(groupIds: ["a", "b"])
        let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
        runtime.chatListQueryIdsByQuery[query] = ["a", "b"]
        runtime.chatListQueryErrors = [MarmotKitError.ChatPresentationNotReady]
        let selection = ChatListSelectionViewModel(accountRef: "account", runtime: runtime)
        selection.updateVisibleChats(["a"], query: query, isWindowed: true)

        selection.begin(with: "a")
        #expect(!selection.isScopeReady)
        #expect(!selection.canToggleAll)

        await selection.viewIdsTask?.value
        #expect(runtime.chatListQueryIdsCalls.count == 2)
        #expect(selection.isScopeReady)
        #expect(selection.canToggleAll)
    }
}

// MARK: - Fixtures

/// A search over "a", "b" and "c" whose window shows the first two, with MDK's sequence moving
/// on every command. `configure` scripts the runtime before the window opens.
@MainActor
private func pagedSearch(
    configure: (FakeMarmotRuntime) -> Void = { _ in }
) async throws -> (model: ChatListSearchViewModel, runtime: FakeMarmotRuntime, window: FakeChatListWindowSubscription) {
    let runtime = searchRuntime(groupIds: ["a", "b", "c"])
    let query = try #require(ChatListSearchQuery.matches(text: "chat", view: .chats))
    runtime.chatListQueryIdsByQuery[query] = ["a", "b", "c"]
    runtime.chatListQueryWindowRowLimit = 2
    runtime.chatListQueryWindowAdvancesSequence = true
    configure(runtime)
    let model = ChatListSearchViewModel(accountRef: "account", runtime: runtime, debounce: .zero, retryDelay: .zero)
    model.search("chat", view: .chats)
    await model.loadTask?.value
    #expect(model.rows.map(\.row.groupIdHex) == ["a", "b"])
    // The first window, even if the observer already reopened one before this resumed.
    let window = try #require(runtime.chatListQueryWindows.first)
    return (model, runtime, window)
}

/// A results-window snapshot drawing `rows` from the fixture groups.
@MainActor
private func pagedSnapshot(
    generation: String = "query-window-1",
    sequence: UInt64,
    rows ids: [String],
    hasMoreBefore: Bool,
    hasMoreAfter: Bool
) -> ChatListWindowSnapshotFfi {
    ChatListWindowSnapshotFfi(
        subscriptionGeneration: generation,
        sequence: sequence,
        view: .chats,
        rows: searchRuntime(groupIds: ids).presentedChatRows(groupIds: ids),
        hasMoreBefore: hasMoreBefore,
        hasMoreAfter: hasMoreAfter,
        anchor: .top
    )
}

/// Groups titled "Chat <id>" the fake lists in every view they belong to.
@MainActor
private func searchRuntime(groupIds: [String], isDirect: Bool = false) -> FakeMarmotRuntime {
    let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
    for groupIdHex in groupIds {
        var group = messageGroup()
        group.groupIdHex = groupIdHex
        group.name = isDirect ? "" : "Chat \(groupIdHex)"
        runtime.installGroupDetailsRecord(GroupDetailsFfi(group: group, members: []))
    }
    return runtime
}

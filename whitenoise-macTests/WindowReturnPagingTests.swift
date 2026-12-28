import AppKit
import Foundation
import MarmotKit
import Testing
import os

@testable import whitenoise_mac

/// MarmotKit's conversation window over a stored chat, with its placement rules: every command
/// answers with one contiguous slice of at most 200 rows, a page grows it by 50, an anchor
/// outside it is refused, and a return to the latest starts again from the opening size.
private nonisolated final class BoundedConversationWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var limit = 50
    private var slice = 0..<0
    private var anchor: Int?
    private var sequence: UInt64 = 0
    private let template: ConversationWindowSnapshotFfi
    private var rows: [ConversationMessageFfi]
    private var rowCount: Int { rows.count }

    init(rows: [ConversationMessageFfi], template: ConversationWindowSnapshotFfi) {
        self.rows = rows
        self.template = template
    }

    /// Opens a retained slice starting at `slice` (for testing historical/capped retained windows).
    func openRetained(slice initialSlice: Range<Int>, anchor initialAnchor: Int) -> ConversationWindowSnapshotFfi {
        lock.lock()
        defer { lock.unlock() }
        limit = initialSlice.count
        return place(anchor: initialAnchor, before: initialAnchor - initialSlice.lowerBound)
    }

    /// Appends a live message and extends the current slice to include it (simulating a live
    /// arrival landing at the tail during an older page without evicting the previous tail).
    func appendLiveRowIntoSlice(_ row: ConversationMessageFfi) -> ConversationWindowSnapshotFfi {
        lock.lock()
        defer { lock.unlock() }
        rows.append(row)
        slice = slice.lowerBound..<rowCount
        sequence += 1
        var snapshot = template
        snapshot.revision = ConversationWindowRevisionFfi(generation: "bounded", sequence: sequence)
        snapshot.messages = Array(rows[slice])
        let anchorIndex = anchor ?? (slice.upperBound - 1)
        snapshot.anchor = ConversationAnchorOutcomeFfi(
            kind: anchor == nil ? .latest : .retained,
            index: UInt32(max(0, anchorIndex - slice.lowerBound))
        )
        snapshot.hasMoreBefore = slice.lowerBound > 0
        snapshot.hasMoreAfter = slice.upperBound < rowCount
        return snapshot
    }

    /// Appends a live message past the retained window's end without moving `slice`, returning a
    /// fresh snapshot with `hasMoreAfter == true` ready to push on the subscription stream.
    func appendLiveRow(_ row: ConversationMessageFfi) -> ConversationWindowSnapshotFfi {
        lock.lock()
        defer { lock.unlock() }
        rows.append(row)
        sequence += 1
        var snapshot = template
        snapshot.revision = ConversationWindowRevisionFfi(generation: "bounded", sequence: sequence)
        snapshot.messages = Array(rows[slice])
        let anchorIndex = anchor ?? (slice.upperBound - 1)
        snapshot.anchor = ConversationAnchorOutcomeFfi(
            kind: anchor == nil ? .latest : .retained,
            index: UInt32(max(0, anchorIndex - slice.lowerBound))
        )
        snapshot.hasMoreBefore = slice.lowerBound > 0
        snapshot.hasMoreAfter = slice.upperBound < rowCount
        return snapshot
    }

    func answer(_ command: String) throws -> ConversationWindowSnapshotFfi {
        lock.lock()
        defer { lock.unlock() }
        switch command {
        case "latest":
            limit = 50
            return place(anchor: nil, before: 0)
        case "page:older":
            let from = anchor ?? slice.upperBound - 1
            limit = min(limit + 50, 200)
            return place(anchor: from, before: min(from - slice.lowerBound + 50, limit - 1))
        case "page:newer":
            let from = anchor ?? slice.upperBound - 1
            let asked = limit + 50
            limit = min(asked, 200)
            return place(anchor: from, before: max(from - slice.lowerBound - (asked - limit), 0))
        default:
            let id = command.dropFirst("anchor:".count)
            guard let index = rows.firstIndex(where: { $0.timeline.messageIdHex == id }), slice.contains(index) else {
                throw MarmotKitError.ConversationWindowAnchorOutside
            }
            return place(anchor: index, before: index - slice.lowerBound)
        }
    }

    private func place(anchor: Int?, before: Int) -> ConversationWindowSnapshotFfi {
        let start = max(anchor.map { $0 - before } ?? rowCount - limit, 0)
        let end = min(start + limit, rowCount)
        self.anchor = anchor
        slice = max(end - limit, 0)..<end
        sequence += 1
        var snapshot = template
        snapshot.revision = ConversationWindowRevisionFfi(generation: "bounded", sequence: sequence)
        snapshot.messages = Array(rows[slice])
        snapshot.anchor = ConversationAnchorOutcomeFfi(
            kind: anchor == nil ? .latest : .retained, index: UInt32((anchor ?? end - 1) - slice.lowerBound))
        snapshot.hasMoreBefore = slice.lowerBound > 0
        snapshot.hasMoreAfter = end < rowCount
        return snapshot
    }
}

@MainActor
@Suite(.serialized)
struct WindowReturnPagingTests {
    private static func sparseRows(
        count: Int = 300, oneIn: Int, groupIdHex: String = AgentPreviewFixtures.groupIdHex
    ) -> [ConversationMessageFfi] {
        typealias F = AgentPreviewFixtures
        return (1...count).map { number in
            var row = ProjectionMigrationTests.conversationMessage(
                number.isMultiple(of: oneIn)
                    ? F.words(id: F.eventId(number), text: "Message \(number)", turn: nil, at: UInt64(number))
                    : F.record(
                        id: F.eventId(number),
                        event: [
                            "type": "turn", "state": "done", "title": "Working", "text": "", "turn": "t\(number)",
                            "body": ["started_by": "user"],
                        ], at: UInt64(number)))
            row.timeline.groupIdHex = groupIdHex
            return row
        }
    }

    private static func transcriptTableView(in host: HostedViewWindow) -> NSTableView? {
        func search(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView,
                table.identifier?.rawValue == "conversation.transcript" || table.numberOfRows > 5
            {
                return table
            }
            for subview in view.subviews {
                if let found = search(subview) { return found }
            }
            return nil
        }
        guard let root = host.window.contentView else { return nil }
        return search(root)
    }

    private static func scrollTranscriptByReader(_ tableView: NSTableView, toY y: CGFloat) {
        guard let scrollView = tableView.enclosingScrollView else { return }
        let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        let clamped = min(max(0, y), maxY)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: clamped))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Most rows of a chat with an agent are not drawn in the main chat, so the opening rows may
    /// not even fill the window.
    @Test(arguments: [2, 3, 5, 7, 10])
    func aChatThatDrawsFewOfItsRowsStopsPagingOnceTheyAreLoaded(oneIn: Int) async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: oneIn)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            let newestDrawnNumber = (300 / oneIn) * oneIn
            let landed = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(newestDrawnNumber))
            }
            #expect(landed)
            _ = await chat.host.settle(timeout: .seconds(2)) { false }
            let commands = subscription.commands
            let pageCountBefore = commands.filter { $0.hasPrefix("page:") }.count
            _ = await chat.host.settle(timeout: .seconds(2)) { false }
            let pageCountAfter = subscription.commands.filter { $0.hasPrefix("page:") }.count
            #expect(
                subscription.commands == commands,
                "still paging (oneIn=\(oneIn)): pages grew from \(pageCountBefore) to \(pageCountAfter)")
            #expect(pageCountAfter <= 4, "expected bounded initial fill (oneIn=\(oneIn)), got \(pageCountAfter) pages")
            #expect(chat.model.visibleMessageIds.contains(F.eventId(newestDrawnNumber)))
        }
    }

    @Test func genuineScrollingUpAndDownResumesPagingAndStopsAgainWhenStationary() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 10)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            let landed = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(landed)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let afterInitialFill = subscription.commands
            let initialOlderCount = afterInitialFill.filter { $0 == "page:older" }.count
            #expect(initialOlderCount >= 1)
            #expect(afterInitialFill.filter { $0 == "page:newer" }.isEmpty)

            // Scroll up as a real reader: should load one older page and then rest without bouncing newer.
            let tableView = try #require(Self.transcriptTableView(in: chat.host))
            Self.scrollTranscriptByReader(tableView, toY: 0)
            let pagedOlder = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.filter { $0 == "page:older" }.count > initialOlderCount
            }
            #expect(pagedOlder)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let afterScrollUp = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == afterScrollUp)
            #expect(afterScrollUp.filter { $0 == "page:newer" }.isEmpty)

            // If we haven't evicted newer yet (window grew from 150 to 200), scroll up once more so the
            // 200-row cap slides off the newest rows and sets `hasMoreAfter = true`.
            if !chat.workspace.transcript.paging.hasMoreAfter {
                let olderBeforeSlide = subscription.commands.filter { $0 == "page:older" }.count
                Self.scrollTranscriptByReader(tableView, toY: 0)
                let slidOlder = await chat.host.settle(timeout: .seconds(10)) {
                    subscription.commands.filter { $0 == "page:older" }.count > olderBeforeSlide
                }
                #expect(slidOlder)
                _ = await chat.host.settle(timeout: .seconds(1)) { false }
                let afterSlide = subscription.commands
                _ = await chat.host.settle(timeout: .seconds(1)) { false }
                #expect(subscription.commands == afterSlide)
                #expect(afterSlide.filter { $0 == "page:newer" }.isEmpty)
            }
            #expect(chat.workspace.transcript.paging.hasMoreAfter)

            // Now scroll down to the foot as a real reader: should load newer and rest quietly.
            let newerBefore = subscription.commands.filter { $0 == "page:newer" }.count
            let maxY = max(0, tableView.bounds.height - (tableView.enclosingScrollView?.contentView.bounds.height ?? 0))
            Self.scrollTranscriptByReader(tableView, toY: maxY)
            let pagedNewer = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.filter { $0 == "page:newer" }.count > newerBefore
            }
            #expect(pagedNewer)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let afterScrollDown = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == afterScrollDown)
        }
    }

    @Test func returnToLatestAndWindowReplacementResetPagingStateWithoutLooping() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 10)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            let landed = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(landed)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }

            // Returning to latest shrinks back to the opening 50-row slice; the view should refill
            // its viewport cleanly and then settle quiet again without oscillating.
            await chat.model.returnToLatest()
            let settledAfterReturn = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(settledAfterReturn)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let afterReturn = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == afterReturn)
            #expect(afterReturn.contains("latest"))
        }
    }

    @Test func switchingBetweenSparseConversationsResetsPagingAndStopsEachChatCleanly() async throws {
        typealias F = AgentPreviewFixtures
        let secondGroupId = String(repeating: "bb", count: 32)
        let firstRows = Self.sparseRows(oneIn: 10, groupIdHex: F.groupIdHex)
        let secondRows = Self.sparseRows(oneIn: 7, groupIdHex: secondGroupId)
        let firstWindow = BoundedConversationWindow(
            rows: firstRows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        let secondTemplate = ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Second")
        let secondWindow = BoundedConversationWindow(rows: secondRows, template: secondTemplate)

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 2),
            showing: try firstWindow.answer("latest")
        ) { chat in
            let firstSubscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            firstSubscription.answers = firstWindow.answer
            let landedFirst = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(landedFirst)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let firstQuiet = firstSubscription.commands

            // Add and switch to a second sparse conversation.
            let account = try #require(chat.workspace.activeAccount)
            chat.runtime.conversationWindowInitialSnapshots[secondGroupId] = try secondWindow.answer("latest")
            await chat.workspace.applyChatRows(
                [
                    chatListRow(
                        groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 2),
                    chatListRow(
                        groupIdHex: secondGroupId, title: "Second", preview: "", sender: F.agent, timelineAt: 1),
                ], account: account)
            chat.workspace.selection = .chat(secondGroupId)
            await chat.synchronize()
            let secondSubscription = try #require(chat.runtime.openedConversationWindows[secondGroupId])
            secondSubscription.answers = secondWindow.answer

            let landedSecond = await chat.host.settle(timeout: .seconds(20)) {
                chat.scope.selectedConversationModel?.visibleMessageIds.contains(F.eventId(294)) == true
            }
            #expect(landedSecond)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let secondQuiet = secondSubscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(secondSubscription.commands == secondQuiet)
            #expect(firstSubscription.commands == firstQuiet)
        }
    }

    @Test func stationarySparseWindowEvictingOppositeEdgeStopsInsteadOfOscillating() {
        var state = TimelinePaginationEdgeState()
        let idsBefore = (10..<30).map { "m\($0)" }
        let visible = Set((15..<30).map { "m\($0)" })

        // First arrival near the older edge fires one `.older` page.
        let first = state.nextRequest(
            visibleMessageIds: visible,
            messageIDs: idsBefore,
            hasMoreBefore: true,
            hasMoreAfter: false
        )
        #expect(first == TimelinePageRequest(direction: .older, visibleAnchorMessageId: "m15"))

        // Window hit its 200-row cap and slid: both edges changed (evicting the newest rows).
        let idsAfter = (5..<25).map { "m\($0)" }
        let rawAfter = (50..<250).map { "raw-\($0)" }
        let action = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-100",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: rawAfter,
            hasMoreAfter: true,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: idsBefore,
            drawnMessageIDsAfter: idsAfter,
            visibleMessageIds: Set((15..<25).map { "m\($0)" }),
            succeeded: true
        )
        #expect(action == .none)
        #expect(state.didEvictNewerOnLastPage)

        // Even though `hasMoreAfter` is now true and the visible rows sit near BOTH edges,
        // a stationary reader must NOT bounce to `.newer` (including via foot-check).
        let bounce = state.nextRequest(
            visibleMessageIds: Set((15..<25).map { "m\($0)" }),
            messageIDs: idsAfter,
            hasMoreBefore: true,
            hasMoreAfter: true,
            allowFootLoadNewer: true
        )
        #expect(bounce == nil)
    }

    @Test func repeatedDirectionChangesFollowReaderScrollInShortDualEdgeWindow() {
        var state = TimelinePaginationEdgeState()
        // 20 drawn rows, 15 visible -> both first < 15 and last >= 5 are true simultaneously.
        let ids = (0..<20).map { "m\($0)" }
        let visible = Set((5..<20).map { "m\($0)" })

        state.readerScrolled(toward: .older)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: true
            ) == TimelinePageRequest(direction: .older, visibleAnchorMessageId: "m5"))
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: true
            ) == nil)

        state.readerScrolled(toward: .newer)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: true
            ) == TimelinePageRequest(direction: .newer, visibleAnchorMessageId: "m5"))
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: true
            ) == nil)

        state.readerScrolled(toward: .older)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: true
            ) == TimelinePageRequest(direction: .older, visibleAnchorMessageId: "m5"))
    }

    @Test func failedPageAndNoProgressStayLatchedUntilReaderMovesOrWindowResets() {
        var state = TimelinePaginationEdgeState()
        let ids = (0..<10).map { "m\($0)" }
        let visible = Set(ids)

        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            )?.direction == .older)

        // Failed page: must NOT immediately retry while stationary.
        let retryAfterFailure = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-250",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (250..<300).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: true,
            isAtBottom: true,
            wasUnfilledBeforePage: true,
            drawnMessageIDsBefore: ids,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: false
        )
        #expect(retryAfterFailure == .none)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            ) == nil)

        // Window replacement (`reset`) or genuine reader scroll re-arms cleanly.
        state.reset()
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            )?.direction == .older)
    }

    @Test func liveArrivalAtFootLoadsNewerWhenPreviousPageDidNotEvictNewer() {
        var state = TimelinePaginationEdgeState()
        let ids = (0..<20).map { "m\($0)" }
        let visible = Set((5..<20).map { "m\($0)" })

        // Initial non-evicting `.older` page latches paging.
        _ = state.nextRequest(
            visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false)
        _ = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-200",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (150..<300).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: (10..<20).map { "m\($0)" },
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(!state.didEvictNewerOnLastPage)

        // A live arrival flips `hasMoreAfter` to true while the reader is at the foot.
        let request = state.nextRequest(
            visibleMessageIds: visible,
            messageIDs: ids,
            hasMoreBefore: true,
            hasMoreAfter: true,
            allowFootLoadNewer: true
        )
        #expect(request == TimelinePageRequest(direction: .newer, visibleAnchorMessageId: "m5"))
    }

    @Test func unfilledViewportWithZeroNewDrawnRowsContinuesFillingUntilDrawnRowsAppear() {
        var state = TimelinePaginationEdgeState()
        let ids = ["m290", "m300"]
        let visible = Set(ids)

        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            )?.direction == .older)

        // Raw window grew by 50 hidden agent rows (0 new drawn rows): must continue filling.
        let action = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-250",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (200..<300).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: true,
            drawnMessageIDsBefore: ids,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(action == .continueFill)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            )?.direction == .older)
    }

    @Test func initialViewportFillStopsAtWindowCapWithoutEvictingLiveEdge() {
        var state = TimelinePaginationEdgeState()
        let ids = ["m200", "m300"]
        let visible = Set(ids)

        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            )?.direction == .older)

        // Window reached its 200-row cap while every drawn row still fits onscreen: stop automatic
        // filling so the next `.older` page does not slide off and evict the newest row.
        let action = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-150",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (100..<300).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: true,
            drawnMessageIDsBefore: ids,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(action == .none)
        #expect(!state.didEvictNewerOnLastPage)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            ) == nil)
    }

    @Test func footNewerPagingContinuesThroughHiddenRowsOnCappedWindowAndStopsOnNoProgress() {
        var state = TimelinePaginationEdgeState()
        let drawn = (1..<25).map { "m\($0)" }
        let visible = Set((10..<25).map { "m\($0)" })

        #expect(
            state.nextRequest(
                visibleMessageIds: visible,
                messageIDs: drawn,
                hasMoreBefore: true,
                hasMoreAfter: true,
                allowFootLoadNewer: true
            )?.direction == .newer)

        // Capped 200-row window advanced raw tail through hidden rows (0 new drawn tail rows)
        // while more newer rows remain ahead and reader is still at the foot.
        let continueAction = state.pageCompleted(
            direction: .newer,
            rawFirstBefore: "raw-0",
            rawLastBefore: "raw-199",
            rawMessageIDsAfter: (50..<250).map { "raw-\($0)" },
            hasMoreAfter: true,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: drawn,
            drawnMessageIDsAfter: drawn,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(continueAction == .continueFootNewer)
        // `.older` remains latched (`awaitingReaderMove == true`), while `.newer` foot load advances.
        #expect(state.awaitingReaderMove)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible,
                messageIDs: drawn,
                hasMoreBefore: true,
                hasMoreAfter: true,
                allowFootLoadNewer: false
            ) == nil)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible,
                messageIDs: drawn,
                hasMoreBefore: true,
                hasMoreAfter: true,
                allowFootLoadNewer: true
            )?.direction == .newer)

        // No raw progress on the next `.newer` page must latch and stop cleanly.
        let stalledAction = state.pageCompleted(
            direction: .newer,
            rawFirstBefore: "raw-50",
            rawLastBefore: "raw-249",
            rawMessageIDsAfter: (50..<250).map { "raw-\($0)" },
            hasMoreAfter: true,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: drawn,
            drawnMessageIDsAfter: drawn,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(stalledAction == .none)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible,
                messageIDs: drawn,
                hasMoreBefore: true,
                hasMoreAfter: true,
                allowFootLoadNewer: true
            ) == nil)
    }

    @Test func finalNewerPageAtFootRequestsReturnToLatestWithoutExtraScroll() {
        var state = TimelinePaginationEdgeState()
        let drawn = (1..<25).map { "m\($0)" }
        let visible = Set((10..<25).map { "m\($0)" })

        // Case 1: final newer page adds only hidden rows at the tail -> return to latest immediately.
        let immediate = state.pageCompleted(
            direction: .newer,
            rawFirstBefore: "raw-100",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (150..<350).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: drawn,
            drawnMessageIDsAfter: drawn,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(immediate == .returnToLatest)

        // Case 2: final newer page adds visible rows at the tail -> defer until post-layout bottom check.
        let deferred = state.pageCompleted(
            direction: .newer,
            rawFirstBefore: "raw-100",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (150..<350).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: drawn,
            drawnMessageIDsAfter: drawn + ["m25"],
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(deferred == .none)
        let consumedAtBottom = state.consumePendingReturnToLatest(isAtBottom: true)
        #expect(consumedAtBottom)
        let consumedAgain = state.consumePendingReturnToLatest(isAtBottom: true)
        #expect(!consumedAgain)

        // If layout pushed the bottom offscreen, consume returns false (do not yank the reader).
        _ = state.pageCompleted(
            direction: .newer,
            rawFirstBefore: "raw-100",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: (150..<350).map { "raw-\($0)" },
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: drawn,
            drawnMessageIDsAfter: drawn + ["m25"],
            visibleMessageIds: visible,
            succeeded: true
        )
        let consumedOffBottom = state.consumePendingReturnToLatest(isAtBottom: false)
        #expect(!consumedOffBottom)
    }

    @Test func liveArrivalAppendedDuringOlderPageIsNotMisclassifiedAsNewerEviction() {
        var state = TimelinePaginationEdgeState()
        let ids = (10..<30).map { "m\($0)" }
        let visible = Set((15..<30).map { "m\($0)" })

        _ = state.nextRequest(
            visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false)

        // A live row `raw-300` was appended at the tail during the `.older` page, so
        // `rawMessageIDsAfter.last != "raw-299"`, but `"raw-299"` is still present (not evicted).
        let rawAfter = (150..<301).map { "raw-\($0)" }
        _ = state.pageCompleted(
            direction: .older,
            rawFirstBefore: "raw-200",
            rawLastBefore: "raw-299",
            rawMessageIDsAfter: rawAfter,
            hasMoreAfter: false,
            isFollowingTail: false,
            isAtBottom: true,
            wasUnfilledBeforePage: false,
            drawnMessageIDsBefore: ids,
            drawnMessageIDsAfter: ids + ["m30"],
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(!state.didEvictNewerOnLastPage)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible,
                messageIDs: ids + ["m30"],
                hasMoreBefore: true,
                hasMoreAfter: true,
                allowFootLoadNewer: true
            )?.direction == .newer)
    }

    @Test func elasticOverscrollReboundIsIgnoredWhileIntentionalScrollsKeepDirection() {
        // Normal scroll inside 0...200.
        #expect(timelineReaderScrollDeltaY(from: 50, to: 10, maxY: 200) == -40)
        #expect(timelineReaderScrollDeltaY(from: 10, to: 50, maxY: 200) == 40)

        // Pulling into top overscroll reports older; rebounding back to 0 is ignored.
        #expect(timelineReaderScrollDeltaY(from: 10, to: -15, maxY: 200) == -10)
        #expect(timelineReaderScrollDeltaY(from: -15, to: -25, maxY: 200) == -10)
        #expect(timelineReaderScrollDeltaY(from: -25, to: 0, maxY: 200) == nil)
        #expect(timelineReaderScrollDeltaY(from: -10, to: -2, maxY: 200) == nil)

        // Pulling into bottom overscroll reports newer; rebounding back to maxY is ignored.
        #expect(timelineReaderScrollDeltaY(from: 190, to: 215, maxY: 200) == 10)
        #expect(timelineReaderScrollDeltaY(from: 215, to: 225, maxY: 200) == 10)
        #expect(timelineReaderScrollDeltaY(from: 225, to: 200, maxY: 200) == nil)
        #expect(timelineReaderScrollDeltaY(from: 210, to: 202, maxY: 200) == nil)

        // Short table (maxY == 0): pulls count, rebounds do not.
        #expect(timelineReaderScrollDeltaY(from: 0, to: -10, maxY: 0) == -10)
        #expect(timelineReaderScrollDeltaY(from: -10, to: 0, maxY: 0) == nil)
        #expect(timelineReaderScrollDeltaY(from: 0, to: 10, maxY: 0) == 10)
        #expect(timelineReaderScrollDeltaY(from: 10, to: 0, maxY: 0) == nil)
    }

    @Test func ultraSparseChatStopsAutoFillAtWindowCapAndKeepsNewestRowVisible() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 100)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            let filledToCap = await chat.host.settle(timeout: .seconds(20)) {
                chat.workspace.transcript.messageIDs.count == TimelinePaginationEdgeState.maxAutoFillWindowRows
            }
            #expect(filledToCap)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let quietCommands = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == quietCommands)
            #expect(quietCommands.filter { $0 == "page:older" }.count == 3)
            #expect(quietCommands.filter { $0 == "page:newer" }.isEmpty)
            #expect(!chat.workspace.transcript.paging.hasMoreAfter)
            #expect(chat.model.visibleMessageIds.contains(F.eventId(300)))
        }
    }

    @Test func streamBeforeReplyFillReplaysDeferredViewportDecision() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 20)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        let firstReplyGate = AsyncFfiGate()
        firstReplyGate.isEnabled = true
        defer { firstReplyGate.release() }

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            subscription.echoesCommandsOnStream = true
            let gatedOnce = OSAllocatedUnfairLock(initialState: false)
            subscription.beforePageReply = { direction, _ in
                guard direction == .older else { return }
                let shouldGate = gatedOnce.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldGate {
                    await firstReplyGate.passIfArmed()
                }
            }

            // Wait until page 1's echoed stream snapshot has already been laid out while
            // `model.isPaging` is still true (so `viewportChanged` ran and was deferred).
            await firstReplyGate.waitUntilReached()
            let echoedLaidOut = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.isPaging
                    && chat.model.visibleMessageIds.contains(F.eventId(220))
                    && chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(echoedLaidOut)

            // Release the command reply: `install` drops the duplicate sequence and the table
            // emits no new viewport change, so only the deferred replay can continue filling.
            firstReplyGate.release()
            let continuedFilling = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.filter { $0 == "page:older" }.count >= 2
            }
            #expect(continuedFilling)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let quietCommands = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == quietCommands)
            #expect(quietCommands.filter { $0 == "page:newer" }.isEmpty)
            #expect(chat.model.visibleMessageIds.contains(F.eventId(300)))
        }
    }

    @Test func liveArrivalDuringInFlightOlderPageReplaysFootCheckOnCompletion() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 10)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        let firstReplyGate = AsyncFfiGate()
        firstReplyGate.isEnabled = true
        defer { firstReplyGate.release() }

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            subscription.echoesCommandsOnStream = true
            let gatedOnce = OSAllocatedUnfairLock(initialState: false)
            subscription.beforePageReply = { direction, _ in
                guard direction == .older else { return }
                let shouldGate = gatedOnce.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldGate {
                    await firstReplyGate.passIfArmed()
                }
            }

            await firstReplyGate.waitUntilReached()
            let echoedInstalled = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.isPaging && chat.workspace.transcript.messageIDs.count == 100
            }
            #expect(echoedInstalled)

            // A live message arrives while the non-evicting `.older` page is still in flight,
            // flipping `hasMoreAfter = true` while the reader stays at the foot.
            var liveRow = ProjectionMigrationTests.conversationMessage(
                F.words(id: F.eventId(301), text: "Message 301", turn: nil, at: 301))
            liveRow.timeline.groupIdHex = F.groupIdHex
            subscription.push(window.appendLiveRow(liveRow))
            let flippedHasMoreAfter = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.isPaging && chat.workspace.transcript.paging.hasMoreAfter
            }
            #expect(flippedHasMoreAfter)

            // Releasing the `.older` reply must replay the skipped foot check and load `.newer`.
            firstReplyGate.release()
            let loadedLiveRow = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.contains("page:newer")
                    && chat.workspace.transcript.containsMessage(id: F.eventId(301))
            }
            #expect(loadedLiveRow)
        }
    }

    @Test func failedFootNewerPageStaysLatchedWithoutLooping() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 10)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        let failNewer = OSAllocatedUnfairLock(initialState: false)

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = { command in
                if command == "page:newer", failNewer.withLock({ $0 }) {
                    throw MarmotKitError.StorageBusy(details: "busy")
                }
                return try window.answer(command)
            }
            let landed = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(landed)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }

            // Push a live row so `hasMoreAfter` becomes true while the reader sits at the foot,
            // and make `page:newer` fail immediately.
            failNewer.withLock { $0 = true }
            var liveRow = ProjectionMigrationTests.conversationMessage(
                F.words(id: F.eventId(301), text: "Message 301", turn: nil, at: 301))
            liveRow.timeline.groupIdHex = F.groupIdHex
            subscription.push(window.appendLiveRow(liveRow))

            // Trigger one reader scroll at the foot to request `page:newer`.
            let tableView = try #require(Self.transcriptTableView(in: chat.host))
            let maxY = max(0, tableView.bounds.height - (tableView.enclosingScrollView?.contentView.bounds.height ?? 0))
            Self.scrollTranscriptByReader(tableView, toY: max(0, maxY - 20))
            _ = await chat.host.settle(timeout: .milliseconds(200)) { false }
            Self.scrollTranscriptByReader(tableView, toY: maxY)

            let attemptedOnce = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.contains("page:newer")
            }
            #expect(attemptedOnce)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let afterFailure = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == afterFailure)
            #expect(afterFailure.filter { $0 == "page:newer" }.count == 1)
            #expect(chat.workspace.transcript.paging.hasMoreAfter)
        }
    }

    @Test func largeDownwardScrollFromOlderEdgePagesNewerWithUpdatedViewport() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 5)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            let landed = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.visibleMessageIds.contains(F.eventId(300))
            }
            #expect(landed)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }

            // Scroll up until the 200-row window slides off the newest rows (`hasMoreAfter == true`)
            // and the reader sits near the older edge.
            let tableView = try #require(Self.transcriptTableView(in: chat.host))
            for _ in 0..<4 where !chat.workspace.transcript.paging.hasMoreAfter {
                let olderBefore = subscription.commands.filter { $0 == "page:older" }.count
                Self.scrollTranscriptByReader(tableView, toY: 0)
                let paged = await chat.host.settle(timeout: .seconds(10)) {
                    subscription.commands.filter { $0 == "page:older" }.count > olderBefore
                }
                #expect(paged)
                _ = await chat.host.settle(timeout: .milliseconds(300)) { false }
            }
            #expect(chat.workspace.transcript.paging.hasMoreAfter)
            #expect(chat.workspace.transcript.paging.hasMoreBefore)

            // Wait at the top of the capped window so the previous visible set is at the older edge.
            Self.scrollTranscriptByReader(tableView, toY: 0)
            _ = await chat.host.settle(timeout: .milliseconds(500)) { false }
            let staleTopVisible = chat.model.visibleMessageIds
            let commandsBeforeJump = subscription.commands
            let olderBeforeJump = commandsBeforeJump.filter { $0 == "page:older" }.count

            // One large downward jump straight to the foot must evaluate the NEW bottom viewport,
            // page `.newer`, and never submit a stale `.older` page.
            let maxY = max(0, tableView.bounds.height - (tableView.enclosingScrollView?.contentView.bounds.height ?? 0))
            #expect(maxY > 0)
            Self.scrollTranscriptByReader(tableView, toY: maxY)

            let pagedNewer = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.count > commandsBeforeJump.count
                    && subscription.commands.dropFirst(commandsBeforeJump.count).contains("page:newer")
            }
            #expect(pagedNewer)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let newCommands = Array(subscription.commands.dropFirst(commandsBeforeJump.count))
            #expect(subscription.commands.filter { $0 == "page:older" }.count == olderBeforeJump)
            #expect(newCommands.contains("page:newer"))
            if let anchorCommand = newCommands.first(where: { $0.hasPrefix("anchor:") }) {
                let anchorId = String(anchorCommand.dropFirst("anchor:".count))
                #expect(!staleTopVisible.contains(anchorId))
            }
        }
    }

    @Test func footNewerPagingAdvancesThroughHiddenBatchesToVisibleAnswerAndReattachesToLatest() async throws {
        typealias F = AgentPreviewFixtures
        // 350 rows:
        // - 1...200: drawn messages every 2 rows (fills the viewport while keeping the top visible
        //   row close enough to row 200 that a 200-row window can still reach row 350)
        // - 201...299: 99 hidden agent work rows (2 hidden-only newer pages)
        // - 300: visible answer
        // - 301...350: 50 hidden agent work rows to the end of the chat
        let rows: [ConversationMessageFfi] = (1...350).map { number in
            let isDrawn = (number <= 200 && number.isMultiple(of: 2)) || number == 300
            var row = ProjectionMigrationTests.conversationMessage(
                isDrawn
                    ? F.words(id: F.eventId(number), text: "Message \(number)", turn: nil, at: UInt64(number))
                    : F.record(
                        id: F.eventId(number),
                        event: [
                            "type": "turn", "state": "done", "title": "Working", "text": "", "turn": "t\(number)",
                            "body": ["started_by": "user"],
                        ], at: UInt64(number)))
            row.timeline.groupIdHex = F.groupIdHex
            return row
        }
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        // Start retained at the capped 200-row slice 0..<200 (`hasMoreAfter == true`, `isFollowingTail == false`).
        let initialRetained = window.openRetained(slice: 0..<200, anchor: 199)

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: initialRetained
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer

            // Wait for the initial retained window to land and advance through the hidden-only
            // pages until visible row 300 is loaded into the transcript.
            let reachedAnswer = await chat.host.settle(timeout: .seconds(20)) {
                chat.workspace.transcript.containsMessage(id: F.eventId(300)) && !chat.model.isPaging
            }
            #expect(reachedAnswer)
            #expect(subscription.commands.filter { $0 == "page:newer" }.count >= 2)
            #expect(subscription.commands.filter { $0 == "page:older" }.isEmpty)

            // Wait for row 300 to lay out below the retained viewport, then scroll once to the
            // new foot: the final hidden-only newer page reaches `hasMoreAfter == false` while
            // staying at the foot and must automatically re-attach to latest without an extra scroll.
            let tableView = try #require(Self.transcriptTableView(in: chat.host))
            let laidOutAnswer = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.isFollowingTail
                    || tableView.bounds.height - (tableView.enclosingScrollView?.contentView.bounds.maxY ?? 0) > 2
            }
            #expect(laidOutAnswer)
            if !chat.model.isFollowingTail {
                let maxY = max(
                    0, tableView.bounds.height - (tableView.enclosingScrollView?.contentView.bounds.height ?? 0))
                Self.scrollTranscriptByReader(tableView, toY: maxY)
            }

            let reattached = await chat.host.settle(timeout: .seconds(20)) {
                subscription.commands.contains("latest") && chat.model.isFollowingTail
            }
            #expect(reattached)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands.filter { $0 == "latest" }.count == 1)
        }
    }

    @Test func locallyHiddenRowsStillCountTowardAutoFillWindowCap() async throws {
        typealias F = AgentPreviewFixtures
        let rows = Self.sparseRows(oneIn: 100)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let account = try #require(chat.workspace.activeAccount)
            // Locally hide one row inside the opening slice so presentation-filtered
            // `workspace.transcript.messageIDs.count` is 199 when the raw MarmotKit window hits 200.
            chat.workspace.hideMessageLocally(
                accountId: account.id, groupIdHex: F.groupIdHex, messageIds: [F.eventId(299)])
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer

            let reachedRawCap = await chat.host.settle(timeout: .seconds(20)) {
                chat.model.snapshot?.messages.count == TimelinePaginationEdgeState.maxAutoFillWindowRows
                    && chat.workspace.transcript.messageIDs.count
                        == TimelinePaginationEdgeState.maxAutoFillWindowRows - 1
            }
            #expect(reachedRawCap)
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            let quietCommands = subscription.commands
            _ = await chat.host.settle(timeout: .seconds(1)) { false }
            #expect(subscription.commands == quietCommands)
            #expect(quietCommands.filter { $0 == "page:older" }.count == 3)
            #expect(quietCommands.filter { $0 == "page:newer" }.isEmpty)
            #expect(!chat.workspace.transcript.paging.hasMoreAfter)
            #expect(chat.model.visibleMessageIds.contains(F.eventId(300)))
        }
    }

    @Test func liveArrivalDuringInFlightOlderPageIsNotMisclassifiedAsEviction() async throws {
        typealias F = AgentPreviewFixtures
        // Sparse chat (`oneIn: 100`) keeps the viewport unfilled so appending live row 301 at the
        // tail leaves the reader at the foot while changing `rawLastAfter` without evicting 300.
        let rows = Self.sparseRows(oneIn: 100)
        let window = BoundedConversationWindow(
            rows: rows, template: ProjectionMigrationTests.conversationSnapshot(sequence: 0, title: "Codex"))
        let firstReplyGate = AsyncFfiGate()
        firstReplyGate.isEnabled = true
        defer { firstReplyGate.release() }

        try await HostedConversation.with(
            chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1),
            showing: try window.answer("latest")
        ) { chat in
            let subscription = try #require(chat.runtime.openedConversationWindows[F.groupIdHex])
            subscription.answers = window.answer
            subscription.echoesCommandsOnStream = true
            let gatedOnce = OSAllocatedUnfairLock(initialState: false)
            subscription.beforePageReply = { direction, _ in
                guard direction == .older else { return }
                let shouldGate = gatedOnce.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                if shouldGate {
                    await firstReplyGate.passIfArmed()
                }
            }

            await firstReplyGate.waitUntilReached()
            let echoedInstalled = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.isPaging && chat.model.snapshot?.messages.count == 100
            }
            #expect(echoedInstalled)

            // Live row 301 lands at the tail of the slice while the `.older` page is still in
            // flight (changing `rawLastAfter` without evicting `rawLastBefore`), followed by live
            // row 302 past the retained tail flipping `hasMoreAfter = true`.
            var row301 = ProjectionMigrationTests.conversationMessage(
                F.words(id: F.eventId(301), text: "Message 301", turn: nil, at: 301))
            row301.timeline.groupIdHex = F.groupIdHex
            subscription.push(window.appendLiveRowIntoSlice(row301))
            let installed301 = await chat.host.settle(timeout: .seconds(10)) {
                chat.model.snapshot?.messages.last?.timeline.messageIdHex == F.eventId(301)
            }
            #expect(installed301)

            var row302 = ProjectionMigrationTests.conversationMessage(
                F.words(id: F.eventId(302), text: "Message 302", turn: nil, at: 302))
            row302.timeline.groupIdHex = F.groupIdHex
            subscription.push(window.appendLiveRow(row302))
            let flippedAfter = await chat.host.settle(timeout: .seconds(10)) {
                chat.workspace.transcript.paging.hasMoreAfter
            }
            #expect(flippedAfter)

            // Releasing the `.older` page must NOT classify row 301 as newer eviction and must
            // proceed to load row 302 via `page:newer`.
            firstReplyGate.release()
            let loaded302 = await chat.host.settle(timeout: .seconds(10)) {
                subscription.commands.contains("page:newer")
                    && chat.workspace.transcript.containsMessage(id: F.eventId(302))
            }
            #expect(loaded302)
        }
    }
}

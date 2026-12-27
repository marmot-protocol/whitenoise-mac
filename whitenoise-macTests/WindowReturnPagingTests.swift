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
        let shouldContinue = state.pageCompleted(
            direction: .older,
            edgesBefore: ["raw-100", "raw-299"],
            edgesAfter: ["raw-50", "raw-249"],
            rawCountAfter: 200,
            wasUnfilledBeforePage: false,
            drawnCountBefore: idsBefore.count,
            drawnMessageIDsAfter: idsAfter,
            visibleMessageIds: Set((15..<25).map { "m\($0)" }),
            succeeded: true
        )
        #expect(!shouldContinue)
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
            edgesBefore: ["raw-250", "raw-299"],
            edgesAfter: ["raw-250", "raw-299"],
            rawCountAfter: 50,
            wasUnfilledBeforePage: true,
            drawnCountBefore: ids.count,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: false
        )
        #expect(!retryAfterFailure)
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
            edgesBefore: ["raw-200", "raw-299"],
            edgesAfter: ["raw-150", "raw-299"],
            rawCountAfter: 150,
            wasUnfilledBeforePage: false,
            drawnCountBefore: 10,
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
        let shouldContinue = state.pageCompleted(
            direction: .older,
            edgesBefore: ["raw-250", "raw-299"],
            edgesAfter: ["raw-200", "raw-299"],
            rawCountAfter: 100,
            wasUnfilledBeforePage: true,
            drawnCountBefore: 2,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(shouldContinue)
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
        let shouldContinue = state.pageCompleted(
            direction: .older,
            edgesBefore: ["raw-150", "raw-299"],
            edgesAfter: ["raw-100", "raw-299"],
            rawCountAfter: TimelinePaginationEdgeState.maxAutoFillWindowRows,
            wasUnfilledBeforePage: true,
            drawnCountBefore: 2,
            drawnMessageIDsAfter: ids,
            visibleMessageIds: visible,
            succeeded: true
        )
        #expect(!shouldContinue)
        #expect(!state.didEvictNewerOnLastPage)
        #expect(
            state.nextRequest(
                visibleMessageIds: visible, messageIDs: ids, hasMoreBefore: true, hasMoreAfter: false
            ) == nil)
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
}

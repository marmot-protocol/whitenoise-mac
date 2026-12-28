//
//  TranscriptTableViewTests.swift
//  whitenoise-macTests
//

import AppKit
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

/// The transcript table's contract, exercised in a real offscreen window: whatever happens to the
/// rows, the row the reader is looking at stays exactly where it was on screen, unless they are
/// following the live edge, where the foot stays pinned. These are the guarantees the SwiftUI
/// lazy stack could not give, and the reason the transcript is a table view.
@Suite(.serialized)
@MainActor
struct TranscriptTableViewTests {
    /// A cell draws from more than its row (the conversation's download policy, which accepting
    /// an invitation lifts), so a change to that redraws the cells on screen though no row changed.
    @Test func aChangeToWhatEveryCellDrawsFromRedrawsTheCellsOnScreen() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<3))
        let before = harness.height(of: "row-0")

        harness.model.contextLines = 2
        harness.settle()

        #expect(before.flatMap { old in harness.height(of: "row-0").map { $0 > old } } == true)
    }

    @Test func olderRowsInsertedAboveLeaveTheReadersRowInPlace() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(100..<160))
        harness.request(.top(id: "row-120", inset: 0))
        let before = harness.offset(of: "row-120")

        harness.set(rows: TableTestRow.range(50..<160))

        #expect(before.map { abs($0) <= 0.5 } == true)
        #expect(harness.offset(of: "row-120") != nil)
        #expect(harness.offset(of: "row-120") == before)
    }

    @Test func aGrowingRowAboveLeavesTheReadersRowInPlace() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-50", inset: 0))
        let before = harness.offset(of: "row-50")

        harness.set(rows: TableTestRow.range(0..<80).map { $0.index == 40 ? $0.growing(by: 6) : $0 })

        #expect(before != nil)
        #expect(harness.offset(of: "row-50") == before)
    }

    @Test func anArrivalWhileFollowingKeepsTheFootPinned() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<60), followsBottom: true)
        harness.request(.bottom)
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)

        harness.set(rows: TableTestRow.range(0..<61))
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)

        harness.set(rows: TableTestRow.range(0..<61).map { $0.index == 60 ? $0.growing(by: 10) : $0 })
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    @Test func anArrivalWhileReadingHigherUpLeavesTheReadersRowInPlace() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<60), followsBottom: true)
        harness.request(.top(id: "row-20", inset: 0))
        let before = harness.offset(of: "row-20")

        harness.set(rows: TableTestRow.range(0..<61))

        #expect(before != nil)
        #expect(harness.offset(of: "row-20") == before)
    }

    /// Messages come and go around the ones on screen. Those keep their views, and with them what
    /// the views hold: typed or selected text, an open picker, a playing GIF.
    @Test(arguments: TranscriptRowChange.allCases)
    func rowsThatStayOnScreenAreLeftAlone(change: TranscriptRowChange) {
        let harness = TranscriptTableHarness(rows: TranscriptRowChange.before, followsBottom: true)
        harness.request(.bottom)
        let staying = Set(harness.cellRowIds).intersection(change.after.map(\.id))
        harness.model.startedRows = []

        harness.set(rows: change.after)

        #expect(staying.contains("row-59"))
        #expect(harness.model.startedRows.filter(staying.contains).isEmpty)
        #expect(harness.model.startedRows.filter { $0 == "row-60" }.count == (change.bringsAMessage ? 1 : 0))
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
        let rebuilt = TranscriptTableHarness(rows: change.after, followsBottom: true)
        #expect(harness.tableRows == rebuilt.tableRows)
    }

    /// Whatever happens to the rows, one change after another, the table shows what a table made
    /// for the result would.
    @Test func aSeriesOfChangesEndsWhereANewTableStarts() {
        var rows = TableTestRow.range(0..<30)
        let harness = TranscriptTableHarness(rows: rows, followsBottom: true)
        harness.request(.bottom)
        for step in 0..<12 {
            rows.removeAll { ($0.index * 5 + step) % 9 == 0 }
            rows = rows.map { ($0.index * 7 + step) % 6 == 0 ? $0.growing(by: 1) : $0 }
            for arrival in 0..<(1 + step % 4) {
                let index = 30 + step * 4 + arrival
                rows.insert(contentsOf: TableTestRow.range(index..<(index + 1)), at: index * 11 % (rows.count + 1))
            }
            harness.set(rows: rows)
            #expect(harness.cellsMatchRows)
        }
        #expect(harness.tableRows == TranscriptTableHarness(rows: rows, followsBottom: true).tableRows)
    }

    /// Measuring a message lays it out off screen, so a conversation with many of them loaded must
    /// measure only the ones that changed.
    @Test func aConversationMeasuresOnlyTheMessagesThatChanged() async throws {
        let newcomer = String(repeating: "c", count: 64)
        func snapshot(messages count: Int, mentionIn mentioning: Int? = nil) -> ConversationWindowSnapshotFfi {
            var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: UInt64(count), title: "Team")
            snapshot.messages = (1...count).map { number in
                ProjectionMigrationTests.conversationMessage(
                    timelineMessage(
                        id: "message-\(number)", groupIdHex: "group", sender: number.isMultiple(of: 2) ? "a" : "b",
                        plaintext: number == mentioning ? "Ask nostr:npub1\(newcomer.prefix(12))" : "Message \(number)",
                        recordedAt: UInt64(number)),
                    mentions: number == mentioning ? [newcomer] : [])
            }
            snapshot.identities = [
                ConversationIdentityFfi(
                    accountIdHex: newcomer, displayName: "Sam",
                    avatar: .placeholder(stableSeed: newcomer, source: .groupFallback), hasCachedProfile: true,
                    avatarAsset: nil)
            ]
            return snapshot
        }
        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "a", timelineAt: 1),
            showing: snapshot(messages: 30)
        ) { chat in
            _ = await chat.host.steadyDrawing()
            let table = try #require(HeightRequests.table(in: chat.host.window.contentView))
            let requests = try #require(HeightRequests(of: table))
            _ = await chat.host.steadyDrawing()
            requests.rows = []

            chat.model.search.activate()
            _ = await chat.host.steadyDrawing()
            #expect(requests.rows == [])
            chat.model.search.end()
            _ = await chat.host.steadyDrawing()
            #expect(requests.rows == [])

            await chat.show(snapshot(messages: 31))
            _ = await chat.host.steadyDrawing()
            #expect(requests.rows == [31])
            requests.rows = []

            await chat.show(snapshot(messages: 32, mentionIn: 32))
            _ = await chat.host.steadyDrawing()
            #expect(requests.rows == [32])
        }
    }

    /// A chat with sixty messages, of which the last thirty are unread.
    private func halfReadChat() -> ConversationWindowSnapshotFfi {
        var snapshot = ProjectionMigrationTests.conversationSnapshot(
            sequence: 1, title: "Team", unreadCount: 30, firstUnreadMessageIdHex: "message-31",
            anchorKind: .firstUnread)
        snapshot.messages = (1...60).map { number in
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "message-\(number)", groupIdHex: "group", sender: "a", plaintext: "Message \(number)",
                    recordedAt: UInt64(number)))
        }
        snapshot.header.avatarAsset = AvatarAssetFfi(
            target: "group", reference: "picture", availability: .ready, acquisition: nil, contentRevision: 1,
            byteCount: 1)
        return snapshot
    }

    /// On a profile switch a chat is brought in twice, the second time before the first has put its
    /// messages in. It opens at the first unread message all the same.
    @Test func aChatBroughtInTwiceOpensAtTheFirstUnreadMessage() async throws {
        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "a", timelineAt: 1),
            showing: halfReadChat()
        ) { chat in
            chat.workspace.selection = nil
            await chat.synchronize()

            // Each pass reads the chat's picture before it puts the messages in: hold both there.
            let passes = [AsyncFfiGate(), AsyncFfiGate()]
            passes.forEach { $0.isEnabled = true }
            let reads = OSAllocatedUnfairLock(initialState: 0)
            chat.runtime.readAvatarAssetsHandler = { _ in
                let read = reads.withLock { reads in
                    defer { reads += 1 }
                    return reads
                }
                if read < passes.count { await passes[read].passIfArmed() }
                return []
            }
            chat.workspace.selection = .chat("group")
            let first = Task { await chat.synchronize() }
            await passes[0].waitUntilReached()
            let second = Task { await chat.synchronize() }
            await passes[1].waitUntilReached()
            let model = try #require(chat.scope.selectedConversationModel)

            passes[0].release()
            #expect(await chat.host.settle(until: { model.hasPresentedWindow }))
            // Time for the window to choose where to open, while there are no messages yet.
            _ = await chat.host.settle(timeout: .milliseconds(300), until: { false })
            #expect(!chat.workspace.transcript.isLoaded)
            passes[1].release()
            await first.value
            await second.value

            #expect(
                await chat.host.settle(
                    timeout: .seconds(20), until: { model.visibleMessageIds.contains("message-31") }))
            #expect(!model.visibleMessageIds.contains("message-60"))
        }
    }

    /// Going to another chat and back before the window redraws empties the transcript, but the
    /// window never sees another chat that would bring the messages in.
    @Test func aChatLeftAndReopenedAtOnceShowsItsMessages() async throws {
        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "a", timelineAt: 1),
            showing: halfReadChat()
        ) { chat in
            #expect(await chat.host.settle(until: { chat.model.visibleMessageIds.contains("message-31") }))

            chat.workspace.selection = nil
            chat.workspace.selection = .chat("group")
            // The chat keeps its model. Forget what the transcript reported before it was emptied.
            chat.model.setVisibleMessageIds([], isAtBottom: false)

            #expect(await chat.host.settle(until: { chat.workspace.transcript.messages.count == 60 }))
            #expect(await chat.host.settle(until: { chat.model.visibleMessageIds.contains("message-31") }))
            #expect(!chat.model.visibleMessageIds.contains("message-60"))
        }
    }

    /// An older page lands below the loading row at the top. Holding that row still would move
    /// every message under it by a page; the reader's message must stay put instead.
    @Test func anOlderPageBelowTheLoadingRowLeavesTheReadersMessageInPlace() {
        let harness = TranscriptTableHarness(rows: [.loadingOlder] + TableTestRow.range(100..<160))
        harness.request(.top(id: "loading-older", inset: 0))
        let before = harness.offset(of: "row-101")

        harness.set(rows: [.loadingOlder] + TableTestRow.range(50..<160))

        #expect(before != nil)
        #expect(harness.offset(of: "row-101") == before)
    }

    /// A row resized from inside (a GIF adopting its decoded aspect ratio) changes no row value, so
    /// the cell's own reported height must reach the table, with the reader's row held still.
    @Test func aRowGrowingFromInsideGetsItsNewHeight() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let before = harness.offset(of: "row-20")
        let heightBefore = harness.height(of: "row-22")

        harness.model.innerGrowth["row-22"] = 120
        // The cell reports its new height after it re-renders, and the table re-heights the row
        // on the turn after that.
        harness.settle(until: { harness.height(of: "row-22") != heightBefore })

        #expect(before != nil)
        #expect(harness.height(of: "row-22").map { $0 - (heightBefore ?? 0) } == 120)
        #expect(harness.offset(of: "row-20") == before)
    }

    /// Hosted media decides when to download from its cell's visibility, which SwiftUI cannot
    /// supply inside an AppKit scroll view; the table must report it for every hosted cell.
    /// A width change must not replace a visible row's live height with the sizing host's, which
    /// lacks the cell's own state (a decoded GIF would snap back to its placeholder).
    @Test func aVisibleRowKeepsItsLiveHeightAcrossAWidthChange() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let measured = harness.height(of: "row-22")
        harness.model.liveOnlyGrowth = ["row-22"]
        harness.settle(until: { harness.height(of: "row-22") != measured })
        let live = harness.height(of: "row-22")

        harness.resize(width: 440)

        #expect(live.map { $0 - (measured ?? 0) } == 50)
        #expect(harness.height(of: "row-22") == live)
    }

    @Test func resizingAfterAPreviewLoadsKeepsItsHeight() throws {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let id = "row-22"
        let initialHeight = try #require(harness.height(of: id))

        // Like a preview store, this content is visible to both the live cell and the sizing host.
        harness.model.innerGrowth[id] = 120
        harness.settle(until: { harness.height(of: id) == initialHeight + 120 })
        #expect(harness.height(of: id) == initialHeight + 120)

        harness.resize(width: 440)

        #expect(harness.height(of: id) == initialHeight + 120)
    }

    @Test func aVisibleMessageRewrapsWhileKeepingItsLoadedPreview() throws {
        var rows = TableTestRow.range(0..<80)
        rows[22] = TableTestRow(
            index: 22, lines: 1, message: String(repeating: "A conversation with a loaded preview. ", count: 8))
        let harness = TranscriptTableHarness(rows: rows)
        harness.request(.top(id: "row-22", inset: 0))
        let id = rows[22].id
        let wide = try #require(harness.height(of: id))
        harness.model.liveOnlyGrowth = [id]
        harness.settle(until: { harness.height(of: id) == wide + 50 })

        harness.resize(width: 360)
        let narrow = try #require(harness.height(of: id))
        #expect(narrow > wide + 50)
        harness.model.liveOnlyGrowth.remove(id)
        harness.settle(until: { harness.height(of: id) == narrow - 50 })
        #expect(harness.height(of: id) == narrow - 50)
        harness.resize(width: 520)
        #expect(harness.height(of: id) == wide)
    }

    @Test func aSecondResizeKeepsTheHeightWhenAPreviewReplacesItsPlaceholder() throws {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let id = "row-22"
        let initial = try #require(harness.height(of: id))

        harness.model.liveOnlyGrowth = [id]
        let expanded = initial + 50
        harness.settle(until: { harness.height(of: id) == expanded })
        harness.resize(width: 440)
        #expect(harness.height(of: id) == expanded)

        // Replace the cell's placeholder with equally tall content that the sizing host also sees.
        harness.model.innerGrowth[id] = 50
        harness.model.liveOnlyGrowth.remove(id)
        harness.settle()
        harness.resize(width: 400)

        #expect(harness.height(of: id) == expanded)
    }

    /// A row value change that does not resize the content (a delivery tick, a reaction count on
    /// another row's message, selection mode) must not swap a live cell's height for the sizing
    /// host's: the cell's natural height is unchanged, so it would never report the correction.
    @Test func aVisibleRowKeepsItsLiveHeightAcrossAValueChange() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let measured = harness.height(of: "row-22")
        harness.model.liveOnlyGrowth = ["row-22"]
        harness.settle(until: { harness.height(of: "row-22") != measured })
        let live = harness.height(of: "row-22")

        harness.set(rows: TableTestRow.range(0..<80).map { $0.index == 22 ? $0.touched() : $0 })

        #expect(live.map { $0 - (measured ?? 0) } == 50)
        #expect(harness.height(of: "row-22") == live)
    }

    /// A value change that does resize a live row reaches the table through the cell's report.
    @Test func aVisibleRowValueChangeThatResizesItIsAdopted() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        let before = harness.offset(of: "row-20")
        let heightBefore = harness.height(of: "row-22")

        harness.set(rows: TableTestRow.range(0..<80).map { $0.index == 22 ? $0.growing(by: 3) : $0 })
        harness.settle(until: { harness.height(of: "row-22") != heightBefore })

        #expect(harness.height(of: "row-22").map { $0 > (heightBefore ?? 0) } == true)
        #expect(harness.offset(of: "row-20") == before)
    }

    /// Read more on the newest message, at the foot: the message grows downward from where its top
    /// is, rather than the foot staying pinned and pushing the start of the message up out of view.
    /// (Without the hold the foot stays pinned: `anArrivalWhileFollowingKeepsTheFootPinned`.)
    @Test func aRowOpenedAtTheFootGrowsDownwardFromItsTop() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<60), followsBottom: true)
        harness.model.growthHoldsTop = true
        harness.request(.bottom)
        let before = harness.offset(of: "row-59")
        let heightBefore = harness.height(of: "row-59")

        harness.set(rows: TableTestRow.range(0..<60).map { $0.index == 59 ? $0.growing(by: 30) : $0 })
        harness.settle(until: { harness.height(of: "row-59") != heightBefore })

        #expect(harness.height(of: "row-59").map { $0 > (heightBefore ?? 0) } == true)
        #expect(before != nil)
        #expect(harness.offset(of: "row-59") == before)
        #expect(harness.distanceFromBottom.map { $0 > 100 } == true)
    }

    /// Once the opened row has its height, the transcript is back to normal: the reader scrolling
    /// to the foot pins it again for the next arrival.
    @Test func afterOpeningARowReachingTheFootPinsItAgain() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<60), followsBottom: true)
        harness.model.growthHoldsTop = true
        harness.request(.bottom)
        let heightBefore = harness.height(of: "row-59")
        let opened = TableTestRow.range(0..<60).map { $0.index == 59 ? $0.growing(by: 30) : $0 }
        harness.set(rows: opened)
        harness.settle(until: { harness.height(of: "row-59") != heightBefore })

        harness.scrollByReaderToBottom()
        harness.set(rows: opened + [TableTestRow(index: 60, lines: 2)])

        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    @Test func searchCentersAShortMessageAndShowsTheStartOfATallMessageBelowTheToolbar() throws {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        let toolbar: CGFloat = 60
        let composer: CGFloat = 120
        harness.model.bottomObscuredHeight = composer
        let id = "row-40"
        harness.model.topObscuredHeight = toolbar
        harness.request(.center(id: id))
        let viewportHeight = try #require(harness.tableView?.enclosingScrollView?.contentView.bounds.height)
        let shortHeight = try #require(harness.height(of: id))
        let shortOffset = try #require(harness.offset(of: id))
        #expect(abs(shortOffset + shortHeight / 2 - (toolbar + viewportHeight - composer) / 2) <= 1)

        // The message fits the whole window but is taller than the part below its toolbar.
        let tallHeight = viewportHeight - toolbar / 2
        harness.model.innerGrowth[id] = tallHeight - shortHeight
        harness.settle(until: { harness.height(of: id).map { abs($0 - tallHeight) <= 0.5 } == true })
        let measuredHeight = try #require(harness.height(of: id))
        #expect(abs(measuredHeight - tallHeight) <= 0.5)
        harness.request(.center(id: id))
        let tallOffset = try #require(harness.offset(of: id))
        #expect(abs(tallOffset - toolbar) <= 1)
    }

    @Test func theToolbarCoversRowsBeforeTheyEnterTheReadableViewport() async throws {
        let harness = TranscriptTableHarness(rows: (0..<80).map { TableTestRow(index: $0, lines: 1) })
        harness.model.topObscuredHeight = 60
        harness.request(.top(id: "row-20", inset: 0))
        let targetOffset = try #require(harness.offset(of: "row-20"))
        #expect(abs(targetOffset - 60) <= 1)

        harness.scrollByReader(toTopOf: "row-20")
        await harness.deliverReports()
        let obscuredTop = try #require(harness.offset(of: "row-20"))
        let obscuredHeight = try #require(harness.height(of: "row-20"))
        #expect(abs(obscuredTop) <= 1 && obscuredTop + obscuredHeight < 60)
        let viewport = try #require(harness.model.lastViewport)
        #expect(!viewport.visibleRowIds.contains("row-20"))
        #expect(viewport.visibleRowIds.contains("row-22"))
    }

    @Test func theComposerExcludesCoveredRowsWhileKeepingThePartlyVisibleRow() async throws {
        let rows = (0..<80).map { TableTestRow(index: $0, lines: 1) }
        let harness = TranscriptTableHarness(rows: rows)
        harness.scrollByReader(toTopOf: "row-20")
        let clip = try #require(harness.tableView?.enclosingScrollView?.contentView)
        let top = try #require(harness.offset(of: "row-22"))
        let height = try #require(harness.height(of: "row-22"))
        harness.model.bottomObscuredHeight = clip.bounds.height - top - height / 2
        harness.settle()
        await harness.deliverReports()
        let viewport = try #require(harness.model.lastViewport)
        #expect(viewport.visibleRowIds.last == "row-22")
        #expect(!viewport.isAtBottom)

        // The conversation's footer row supplies clearance for the composer at the foot.
        harness.model.bottomObscuredHeight = 2.5 * height
        let footer = (80..<83).map { TableTestRow(index: $0, lines: 1) }
        harness.set(rows: rows + footer)
        harness.scrollByReaderToBottom()
        await harness.deliverReports()
        let foot = try #require(harness.model.lastViewport)
        #expect(foot.isAtBottom)
        #expect(foot.visibleRowIds.contains("row-79"))
    }

    @Test func changingTheTopRowsContentUpdatesTheFloatingDateInput() async throws {
        let rows = TableTestRow.range(0..<80)
        let harness = TranscriptTableHarness(rows: rows)
        harness.scrollByReader(toTopOf: "row-20")
        await harness.deliverReports()
        let old = try #require(harness.model.topRow)
        harness.set(rows: rows.map { $0.id == old.id ? $0.touched() : $0 })
        await harness.deliverReports()
        #expect(harness.model.topRow == old.touched())
    }

    @Test func cellsReportWhetherTheyAreOnScreen() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<120))
        harness.request(.bottom)
        #expect(harness.cellVisibilityMatchesViewport)

        harness.request(.top(id: "row-10", inset: 0))
        #expect(harness.cellVisibilityMatchesViewport)
    }

    /// The conversation mounts the table in the same update that carries the opening request (the
    /// first window and its starting position arrive together), before AppKit has given the table
    /// a size. The request must land once the table is laid out, not against a zero-size viewport.
    /// Not following yet: the conversation pins the foot only once the open has landed, so the
    /// request alone has to put the reader there.
    ///
    /// The foot also lands without the held request: performed at zero size it scrolls to the
    /// table's full height, which the clip clamps to the real foot once it is sized. This guards
    /// the foot path of the open; the unread-divider test below is the one the held request fixes.
    @Test func anOpeningAtTheFootLandsWhenTheTableMountsWithIt() {
        let harness = TranscriptTableHarness(rows: [])
        harness.mount(rows: TableTestRow.range(0..<60), request: .bottom)

        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    @Test func anOpeningAtTheUnreadDividerLandsWhenTheTableMountsWithIt() {
        let harness = TranscriptTableHarness(rows: [])
        harness.mount(rows: TableTestRow.range(0..<60), request: .top(id: "row-30", inset: 8))

        #expect(harness.offset(of: "row-30").map { abs($0 - 8) <= 0.5 } == true)
    }

    /// Rows settle their heights after the open lands (a GIF decoding, an image resolving) and
    /// before the conversation starts following the foot. The open's foot must survive that.
    @Test func anOpeningAtTheFootStaysThereWhileAVisibleRowSettles() {
        let harness = TranscriptTableHarness(rows: [])
        harness.mount(rows: TableTestRow.range(0..<60), request: .bottom)
        let heightBefore = harness.height(of: "row-58")

        harness.model.innerGrowth["row-58"] = 120
        harness.settle(until: { harness.height(of: "row-58") != heightBefore })

        #expect(harness.height(of: "row-58").map { $0 - (heightBefore ?? 0) } == 120)
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    /// Once the reader scrolls, the requested position is theirs to leave: a row settling above
    /// holds their row still rather than pulling them back to the request.
    @Test func theReadersScrollReleasesTheRequestedPosition() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        harness.scrollByReader(toTopOf: "row-40")
        let before = harness.offset(of: "row-40")

        harness.set(rows: TableTestRow.range(0..<80).map { $0.index == 30 ? $0.growing(by: 6) : $0 })

        #expect(before.map { abs($0) <= 0.5 } == true)
        #expect(harness.offset(of: "row-40") == before)
    }

    /// A resize that leaves the scroll origin in place (the composer growing under a held unread
    /// divider) posts no bounds change. The reader's next scroll must still count as theirs.
    @Test func theReadersScrollAfterAResizeReleasesTheRequestedPosition() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<80))
        harness.request(.top(id: "row-20", inset: 0))
        harness.resize(height: 500)
        harness.scrollByReader(toTopOf: "row-40")
        let before = harness.offset(of: "row-40")

        harness.set(rows: TableTestRow.range(0..<80).map { $0.index == 30 ? $0.growing(by: 6) : $0 })

        #expect(before.map { abs($0) <= 0.5 } == true)
        #expect(harness.offset(of: "row-40") == before)
    }

    /// The conversation lands its open when the table confirms the opening request, and reads and
    /// pages from the viewport from then on, so confirmation waits for a viewport with a size.
    @Test func aRequestIsConfirmedOnlyOnceTheViewportHasASize() async throws {
        let harness = TranscriptTableHarness(rows: [], height: 0)
        harness.mount(rows: TableTestRow.range(0..<60), request: .bottom)
        let opening = try #require(harness.model.request?.id)
        await harness.deliverReports()

        #expect(harness.model.appliedRequestIds.isEmpty)

        harness.resize(height: 600)
        await harness.deliverReports()

        #expect(harness.window.isVisible)
        #expect(!NSScreen.screens.contains { $0.frame.intersects(harness.window.frame) })
        #expect(harness.model.appliedRequestIds == [opening])
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    /// A request that replaces the opening one before the table has a size (a send in that first
    /// moment) must not swallow the opening's confirmation, or the chat never lands.
    @Test func aRequestSupersededBeforeTheViewportHasASizeIsStillConfirmed() async throws {
        let harness = TranscriptTableHarness(rows: [], height: 0)
        harness.mount(rows: TableTestRow.range(0..<60), request: .top(id: "row-30", inset: 8))
        let opening = try #require(harness.model.request?.id)
        harness.request(.bottom)
        let later = try #require(harness.model.request?.id)

        harness.resize(height: 600)
        await harness.deliverReports()

        #expect(harness.model.appliedRequestIds == [opening, later])
        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
    }

    /// A held foot covers rows settling, not rows arriving: a newer page in a window that does not
    /// follow the tail keeps the reader's row still instead of carrying them to the new foot, which
    /// would page again.
    @Test func aNewerPageReleasesAHeldFootInAWindowThatDoesNotFollow() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<60))
        harness.request(.bottom)
        let before = harness.offset(of: "row-58")

        harness.set(rows: TableTestRow.range(0..<80))

        #expect(before != nil)
        #expect(harness.offset(of: "row-58") == before)
        #expect(harness.distanceFromBottom.map { $0 > 100 } == true)
    }

    /// A held row that leaves the window stops holding: when it comes back, the reader's row stays
    /// still rather than the old request reclaiming the viewport.
    @Test func aHeldRowThatLeavesTheWindowStopsHolding() {
        let rows = TableTestRow.range(0..<80)
        let harness = TranscriptTableHarness(rows: rows)
        harness.request(.top(id: "row-20", inset: 200))
        let before = harness.offset(of: "row-19")

        harness.set(rows: rows.filter { $0.index != 20 })
        harness.set(rows: rows.map { $0.index == 19 ? $0.growing(by: 4) : $0 })

        #expect(before.map { $0 > 0 } == true)
        #expect(harness.offset(of: "row-19") == before)
    }

    @Test func aTemporaryInspectorHideFinishesBeforeAQueuedReopenCanNarrowTheTranscript() async throws {
        let size = CGSize(width: 960, height: 640)
        let host = HostedViewWindow(Color.clear, size: size)
        defer { host.close() }
        let transcript = NSViewController()
        transcript.view = NSView()
        let info = NSViewController()
        info.view = NSView()
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.addSplitViewItem(NSSplitViewItem(viewController: transcript))
        let inspector = NSSplitViewItem(inspectorWithViewController: info)
        split.addSplitViewItem(inspector)
        host.window.contentViewController = split
        host.window.setContentSize(size)
        split.splitView.setPosition(620, ofDividerAt: 0)
        try #require(await host.settle { info.view.bounds.width > 200 && !inspector.isCollapsed })
        let originalWidth = transcript.view.bounds.width

        let workspace = WorkspaceState.preview()
        workspace.isGroupDetailsPresented = true
        let presentation = ConversationInspectorPresentation()
        presentation.update(from: true, to: true, in: host.window)
        // Message selection temporarily hides the requested inspector. Escape can reopen it
        // before the next main-queue turn, even if no conversation destination has changed.
        presentation.update(from: true, to: false, in: host.window)
        #expect(!presentation.isShown)
        #expect(inspector.isCollapsed)
        #expect(transcript.view.bounds.width > originalWidth + 200)
        presentation.update(from: false, to: true, in: host.window)
        #expect(!presentation.isShown)
        // The split can report its old collapse while the inspector is still hidden.
        presentation.dismissVisibleInspector(in: host.window, workspace: workspace)
        #expect(workspace.isGroupDetailsPresented)
        #expect(await host.settle { presentation.isShown })
        #expect(abs(transcript.view.bounds.width - split.splitView.bounds.width) <= 1)

        // A fresh dismissal after the reveal still closes the requested destination.
        inspector.isCollapsed = false
        presentation.dismissVisibleInspector(in: host.window, workspace: workspace)
        #expect(!workspace.isGroupDetailsPresented)
        #expect(inspector.isCollapsed)
    }

    @Test func resizingAfterAnImmediateInspectorCloseKeepsTheTranscriptInsideTheViewport() async throws {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<8))
        let table = try #require(harness.tableView)
        let column = try #require(table.tableColumns.first)
        let clip = try #require(table.enclosingScrollView?.contentView)

        harness.model.trailingPaneWidth = 120
        harness.settle()
        harness.resize(width: 400)
        await harness.deliverReports()
        // The native item collapses before SwiftUI reports that the inspector is hidden.
        harness.resize(width: 520)
        harness.model.trailingPaneWidth = 0
        harness.settle()
        harness.resize(width: 560)
        #expect(abs(column.width - clip.bounds.width) <= 1)
    }

    @Test func aShortTranscriptSitsAtTheFoot() {
        let harness = TranscriptTableHarness(rows: TableTestRow.range(0..<2))

        #expect(harness.distanceFromBottom.map { $0 <= 0.5 } == true)
        #expect(harness.offset(of: "row-0").map { $0 > 200 } == true)
    }

    /// The footer accessory is as tall as the footer laid out at the pane's width. A reply quote
    /// that wraps there used to be measured unwrapped, so the accessory came out a line short and
    /// every line the draft grew pushed the composer further out of it.
    @Test func theFooterAccessoryFitsAFooterThatWrapsAtThePanesWidth() throws {
        guard #available(macOS 26, *) else { return }
        let harness = TranscriptFooterHarness()
        let accessory = try #require(harness.accessoryHost)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: .body))

        for draftHeight: CGFloat in [20, 37, 54] {
            harness.model.draftHeight = draftHeight
            harness.settle()
            #expect(harness.model.quoteHeight > 1.5 * lineHeight, "The quote should wrap at the pane's width.")
            #expect(
                abs(accessory.frame.height - harness.requiredAccessoryHeight) <= 1,
                "Accessory \(accessory.frame.height) pt for a footer needing \(harness.requiredAccessoryHeight) pt"
            )
        }

        // Narrower, the footer is measured again at the new width: one still laid out at the old
        // width would match its own stale height.
        harness.resize(width: 360)
        #expect(abs(harness.model.laidOutWidth - accessory.frame.width) <= 1)
        #expect(abs(accessory.frame.height - harness.requiredAccessoryHeight) <= 1)
    }
}

@MainActor
@Observable
final class TranscriptFooterHarnessModel {
    var draftHeight: CGFloat = 20
    /// The footer's height laid out at the width it is given, whatever height it is offered.
    var neededHeight: CGFloat = 0
    /// The width the footer is laid out at, which is the width it was measured at.
    var laidOutWidth: CGFloat = 0
    var quoteHeight: CGFloat = 0
}

/// A footer shaped like the composer with a reply: a quote that wraps with the pane's width above
/// a draft of a given height.
struct TranscriptFooterHarnessFooter: View {
    let model: TranscriptFooterHarnessModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(repeating: "A quoted message long enough to wrap in the pane. ", count: 4))
                .lineLimit(2)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    model.quoteHeight = $0
                }
            Color.clear.frame(height: model.draftHeight)
        }
        .padding(16)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            model.neededHeight = $0.height
            model.laidOutWidth = $0.width
        }
    }
}

struct TranscriptFooterHarnessView: View {
    let model: TranscriptFooterHarnessModel

    var body: some View {
        TranscriptTableView(
            rows: TableTestRow.range(0..<3),
            scrollRequest: nil,
            followsBottom: true,
            onViewportChanged: { _ in },
            onLiveScrollChanged: { _ in },
            onScrollRequestApplied: { _ in },
            bottomBar: AnyView(TranscriptFooterHarnessFooter(model: model)),
            anchorsPosition: { _ in true },
            onTopRowChanged: { _, _ in },
            holdsTop: { _, _ in false },
            cellContext: 0,
            cell: { row in Text("Row \(row.index)").padding(8) }
        )
    }
}

@MainActor
final class TranscriptFooterHarness {
    let model = TranscriptFooterHarnessModel()
    let window: OffscreenTestWindow
    let host: NSHostingView<TranscriptFooterHarnessView>

    init() {
        host = NSHostingView(rootView: TranscriptFooterHarnessView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 600)
        window = OffscreenTestWindow(size: host.frame.size, styleMask: [.titled])
        window.contentView = host
        window.orderTranscriptWindow()
        settle()
    }

    /// The footer's own `NSHostingView`, in the split item's bottom accessory (the cells' hosts
    /// are the same type, inside the scroll view).
    var accessoryHost: NSView? {
        Self.find(in: host) { $0 is NSHostingView<AnyView> && $0.enclosingScrollView == nil }
    }

    var requiredAccessoryHeight: CGFloat {
        model.neededHeight + TranscriptTableView<TableTestRow, Text>.footerShadowAllowance
    }

    func settle() {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func resize(width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: host.frame.height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: host.frame.height)
        settle()
    }

    private static func find(in view: NSView, where matches: (NSView) -> Bool) -> NSView? {
        if matches(view) { return view }
        for subview in view.subviews {
            if let found = find(in: subview, where: matches) { return found }
        }
        return nil
    }
}

/// Stands in front of a table's delegate and notes the message rows whose height the table asks for:
/// the ones that have to be measured. Row 0 is the filler above the messages.
@MainActor
private final class HeightRequests: NSObject, NSTableViewDelegate {
    var rows: Set<Int> = []
    private let delegate: any NSTableViewDelegate

    init?(of table: NSTableView) {
        guard let delegate = table.delegate else { return nil }
        self.delegate = delegate
        super.init()
        table.delegate = self
    }

    static func table(in view: NSView?) -> NSTableView? {
        view as? NSTableView ?? view?.subviews.lazy.compactMap { table(in: $0) }.first
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row > 0 { rows.insert(row) }
        return delegate.tableView?(tableView, heightOfRow: row) ?? tableView.rowHeight
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || delegate.responds(to: selector)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { delegate }
}

/// What can happen to the messages around the ones on screen, for a reader at the foot.
enum TranscriptRowChange: CaseIterable {
    case arrival, arrivalChangingTheMessageBefore, olderPage, slidingWindow, deletion, lateMessage

    static let before = [.loadingOlder] + TableTestRow.range(20..<60)

    var after: [TableTestRow] {
        let before = Self.before
        return switch self {
        case .arrival: before + TableTestRow.range(60..<61)
        case .arrivalChangingTheMessageBefore:
            before.map { $0.index == 59 ? $0.growing(by: 2) : $0 } + TableTestRow.range(60..<61)
        case .olderPage: [.loadingOlder] + TableTestRow.range(0..<60)
        case .slidingWindow: [.loadingOlder] + TableTestRow.range(21..<61)
        case .deletion: before.filter { $0.index != 58 }
        case .lateMessage: before.flatMap { $0.index == 58 ? TableTestRow.range(60..<61) + [$0] : [$0] }
        }
    }

    /// Whether `row-60` is new on screen.
    var bringsAMessage: Bool { after.contains { $0.index == 60 } }
}

struct TableTestRow: Identifiable, Equatable {
    let index: Int
    let lines: Int
    var isChrome = false
    /// Changes the row's value without changing what it draws.
    var revision = 0
    var message: String?
    var id: String { isChrome ? "loading-older" : "row-\(index)" }

    static let loadingOlder = TableTestRow(index: -1, lines: 1, isChrome: true)

    func growing(by extraLines: Int) -> TableTestRow {
        TableTestRow(index: index, lines: lines + extraLines, isChrome: isChrome, revision: revision, message: message)
    }

    func touched() -> TableTestRow {
        TableTestRow(index: index, lines: lines, isChrome: isChrome, revision: revision + 1, message: message)
    }

    static func range(_ range: Range<Int>) -> [TableTestRow] {
        range.map { TableTestRow(index: $0, lines: 1 + $0 % 5) }
    }
}

@MainActor
@Observable
final class TranscriptTableHarnessModel {
    var rows: [TableTestRow]
    var request: TranscriptScrollRequest?
    var topObscuredHeight: CGFloat = 0
    var bottomObscuredHeight: CGFloat = 0
    var topRow: TableTestRow?
    var trailingPaneWidth: CGFloat = 0
    var lastViewport: TranscriptViewport?
    /// Extra height a row's content grows by from inside, without its row value changing.
    var innerGrowth: [String: CGFloat] = [:]
    /// Lines every cell adds, handed to the cells as a plain value (as the conversation hands them
    /// its download policy) rather than observed by them.
    var contextLines = 0
    var liveOnlyGrowth: Set<String> = []
    /// Every request id the table has confirmed, in order.
    var appliedRequestIds: [UUID] = []
    /// The rows whose content was built from nothing in a cell, in order: a view that starts over
    /// has lost what it held (typed text, a selection, an open picker, a playing GIF).
    @ObservationIgnored var startedRows: [String] = []
    let followsBottom: Bool
    /// A row that grows holds its top, as a message opened with Read more does.
    var growthHoldsTop = false

    init(rows: [TableTestRow], followsBottom: Bool) {
        self.rows = rows
        self.followsBottom = followsBottom
    }
}

struct TranscriptTableHarnessView: View {
    let model: TranscriptTableHarnessModel

    var body: some View {
        // Mounted only once there are rows, as the conversation shows a placeholder until its
        // first window arrives.
        if model.rows.isEmpty {
            Color.clear
        } else {
            TranscriptTableView(
                rows: model.rows,
                scrollRequest: model.request,
                followsBottom: model.followsBottom,
                onViewportChanged: { model.lastViewport = $0 },
                onLiveScrollChanged: { _ in },
                onScrollRequestApplied: { model.appliedRequestIds.append($0) },
                topObscuredHeight: model.topObscuredHeight,
                bottomObscuredHeight: model.bottomObscuredHeight,
                trailingPaneWidth: model.trailingPaneWidth,
                anchorsPosition: { !$0.isChrome },
                onTopRowChanged: { row, _ in model.topRow = row },
                holdsTop: { old, new in model.growthHoldsTop && new.lines > old.lines },
                cellContext: model.contextLines,
                cell: { [contextLines = model.contextLines] row in
                    HarnessRowContent(model: model, row: row, contextLines: contextLines)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            )
        }
    }
}

/// Reads the inner growth in its own body, as a GIF's state lives inside its view, so the hosted
/// row observes it and resizes without its row value changing.
struct HarnessRowContent: View {
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    let model: TranscriptTableHarnessModel
    let row: TableTestRow
    var contextLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<(row.lines + contextLines), id: \.self) { line in
                Text(row.message ?? "Row \(row.index), line \(line)")
            }
            Color.clear.frame(height: model.innerGrowth[row.id] ?? 0)
        }
        // Height only a live cell has, as a GIF's decoded aspect lives in the hosted view's state
        // and never reaches the off-screen sizing host.
        .padding(.bottom, cellVisibility != nil && model.liveOnlyGrowth.contains(row.id) ? 50 : 0)
        .onAppear { if cellVisibility != nil { model.startedRows.append(row.id) } }
    }
}

@MainActor
final class TranscriptTableHarness {
    let model: TranscriptTableHarnessModel
    let window: OffscreenTestWindow
    let host: NSHostingView<TranscriptTableHarnessView>

    /// `height` 0 mounts the table in a window that has not been given a size yet.
    init(rows: [TableTestRow], followsBottom: Bool = false, height: CGFloat = 600) {
        model = TranscriptTableHarnessModel(rows: rows, followsBottom: followsBottom)
        host = NSHostingView(rootView: TranscriptTableHarnessView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: height)
        window = OffscreenTestWindow(size: host.frame.size, styleMask: [.titled])
        window.contentView = host
        window.orderTranscriptWindow()
        settle()
    }

    func set(rows: [TableTestRow]) {
        model.rows = rows
        settle()
    }

    /// Delivers the first rows and the opening request in one update, as the conversation does.
    func mount(rows: [TableTestRow], request target: TranscriptScrollTarget) {
        model.rows = rows
        model.request = TranscriptScrollRequest(target: target)
        settle()
    }

    /// Moves the viewport the way the reader does, outside any request.
    func scrollByReader(toTopOf id: String) {
        guard let tableView, let scrollView = tableView.enclosingScrollView,
            let index = model.rows.firstIndex(where: { $0.id == id })
        else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: tableView.rect(ofRow: index + 1).minY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        settle()
    }

    /// Moves the viewport to the foot the way the reader does.
    func scrollByReaderToBottom() {
        guard let tableView, let scrollView = tableView.enclosingScrollView else { return }
        let y = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        settle()
    }

    func request(_ target: TranscriptScrollTarget) {
        model.request = TranscriptScrollRequest(target: target)
        settle()
    }

    var tableView: NSTableView? {
        Self.find(NSTableView.self, in: host)
    }

    func height(of id: String) -> CGFloat? {
        guard let tableView, let index = model.rows.firstIndex(where: { $0.id == id }) else { return nil }
        return tableView.rect(ofRow: index + 1).height
    }

    /// Every row the table lays out, filler included, by its height.
    var tableRows: [CGFloat] {
        guard let tableView else { return [] }
        return (0..<tableView.numberOfRows).map { tableView.rect(ofRow: $0).height }
    }

    /// The messages that have a cell, in the table's order.
    var cellRowIds: [String] {
        var ids: [(row: Int, id: String?)] = []
        tableView?.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptHostingCell else { return }
            ids.append((row, cell.rowId))
        }
        return ids.sorted { $0.row < $1.row }.compactMap(\.id)
    }

    /// Whether the table has a place for every message, and its cells show consecutive ones.
    var cellsMatchRows: Bool {
        let ids = cellRowIds
        guard let first = ids.first, let start = model.rows.firstIndex(where: { $0.id == first }) else { return false }
        return tableView?.numberOfRows == model.rows.count + 1
            && ids == model.rows[start...].prefix(ids.count).map(\.id)
    }

    /// Whether each hosted cell's visibility matches whether its row is in the viewport.
    var cellVisibilityMatchesViewport: Bool {
        guard let tableView, let clip = tableView.enclosingScrollView?.contentView else { return false }
        let visible = tableView.rows(in: clip.bounds)
        var matches = true
        var checked = 0
        tableView.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptHostingCell else { return }
            checked += 1
            if cell.visibility.isVisible != NSLocationInRange(row, visible) { matches = false }
        }
        return matches && checked > 0
    }

    /// The row's top edge relative to the viewport's top edge.
    func offset(of id: String) -> CGFloat? {
        guard let tableView, let clip = tableView.enclosingScrollView?.contentView,
            let index = model.rows.firstIndex(where: { $0.id == id })
        else { return nil }
        return tableView.rect(ofRow: index + 1).minY - clip.bounds.minY
    }

    var distanceFromBottom: CGFloat? {
        guard let tableView, let clip = tableView.enclosingScrollView?.contentView else { return nil }
        return tableView.bounds.height - clip.bounds.maxY
    }

    func settle() {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func resize(width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: host.frame.height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: host.frame.height)
        settle()
    }

    /// Lets the table's reports reach the model. The table sends them on the main queue, which does
    /// not drain while the test runs on it, only once the test suspends; this block queues behind
    /// every report already sent.
    func deliverReports() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func resize(height: CGFloat) {
        window.setContentSize(NSSize(width: host.frame.width, height: height))
        host.frame = NSRect(x: 0, y: 0, width: host.frame.width, height: height)
        settle()
    }

    /// Settles until `condition` holds, for at most about two seconds.
    func settle(until condition: () -> Bool) {
        for _ in 0..<100 where !condition() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        settle()
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }
}

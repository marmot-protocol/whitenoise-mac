import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// "Read more" on long message bubbles: the budgets ported from White Noise for iOS, the collapsed
/// excerpt, and the expansion kept on the transcript's rows.
@Suite struct MessageBodyCollapseTests {
    // MARK: requiresReader (iOS's byte budget)

    @Test func requiresReaderStopsAtTheWeightedByteBudget() {
        // Two-byte characters, so the inline limit (8,000 characters) is not what decides.
        #expect(!MessageBodyCollapse.requiresReader(String(repeating: "é", count: 4096)))
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "é", count: 4097)))
    }

    @Test func requiresReaderStopsPastTheInlineLimit() {
        #expect(!MessageBodyCollapse.requiresReader(String(repeating: "a", count: 8000)))
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "a", count: 8001)))
    }

    @Test func requiresReaderWeighsEachLineBreakAsSixteenBytes() {
        // 512 breaks reach the budget exactly; one more crosses it.
        #expect(!MessageBodyCollapse.requiresReader(String(repeating: "\n", count: 512)))
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "\n", count: 513)))
    }

    @Test func requiresReaderCountsACRLFPairAsOneLineBreak() {
        #expect(!MessageBodyCollapse.requiresReader(String(repeating: "\r\n", count: 512)))
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "\r\n", count: 513)))
        // A lone CR still breaks a line.
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "\r", count: 513)))
    }

    @Test func requiresReaderCountsBytesNotCharacters() {
        // 2,049 four-byte emoji are 8,196 bytes in far fewer characters.
        #expect(MessageBodyCollapse.requiresReader(String(repeating: "😀", count: 2049)))
        #expect(!MessageBodyCollapse.requiresReader(String(repeating: "😀", count: 2048)))
    }

    @Test func aShortMessageNeedsNoReader() {
        #expect(!MessageBodyCollapse.requiresReader(""))
        #expect(!MessageBodyCollapse.requiresReader("See you at noon"))
    }

    // MARK: Line and character budget

    @Test func aMessageWithinTheBudgetIsDrawnWhole() {
        #expect(MessageBodyCollapse.snippet(String(repeating: "a", count: 900)) == nil)
        #expect(MessageBodyCollapse.snippet(Array(repeating: "line", count: 12).joined(separator: "\n")) == nil)
        #expect(MessageBodyCollapse.collapsedPrefix("See you at noon") == nil)
    }

    @Test func theSnippetStopsAtNineHundredCharacters() {
        let text = String(repeating: "a", count: 901)
        #expect(MessageBodyCollapse.snippet(text) == String(repeating: "a", count: 900))
        #expect(MessageBodyCollapse.collapsedPrefix(text) != nil)
    }

    @Test func theSnippetStopsAtTheTwelfthLineBreak() {
        let lines = (1...13).map { "line \($0)" }
        let snippet = MessageBodyCollapse.snippet(lines.joined(separator: "\n"))
        #expect(snippet == lines.prefix(12).joined(separator: "\n"))
    }

    @Test func aCRLFPairStartsOneLine() {
        let text = (1...12).map { "line \($0)" }.joined(separator: "\r\n")
        #expect(MessageBodyCollapse.snippet(text) == nil)
    }

    @Test func aMessageOfFewHeavyCharactersCollapsesOnTheByteBudget() throws {
        // 400 family emoji (25 bytes each): few characters and no lines, but past the byte budget.
        let family = "👨‍👩‍👧‍👦"
        let text = String(repeating: family, count: 400)
        #expect(MessageBodyCollapse.snippet(text) == nil)
        #expect(MessageBodyCollapse.requiresReader(text))
        let prefix = try #require(MessageBodyCollapse.collapsedPrefix(text))
        #expect(prefix.utf8.count <= MessageBodyCollapse.maxCollapsedBytes)
        #expect(!prefix.isEmpty && text.hasPrefix(prefix))
    }

    // MARK: Excerpt

    @Test func aPlainMessageCollapsesToItsSnippetAndAnEllipsis() throws {
        let message = MessageItem(
            id: "a", senderName: "Ana", body: String(repeating: "word ", count: 400), sentAt: Date(),
            isOutgoing: false)
        guard case .plain(let text) = try #require(MessageBodyCollapse.excerpt(for: message)) else {
            Issue.record("expected a plain excerpt")
            return
        }
        #expect(text.hasSuffix("…"))
        #expect(text.count <= MessageBodyCollapse.maxCollapsedCharacters + 1)
    }

    @Test func aShortMessageHasNoExcerpt() {
        let message = MessageItem(id: "a", senderName: "Ana", body: "Hi", sentAt: Date(), isOutgoing: false)
        #expect(MessageBodyCollapse.excerpt(for: message) == nil)
    }

    // MARK: What the bubble draws

    @Test func aLongMessageIsDrawnCollapsedUntilItIsOpened() {
        let message = Self.longMessage()
        #expect(MessageBodyCollapse.excerpt(for: message, isExpanded: false, isSearchMatch: false) != nil)
        #expect(MessageBodyCollapse.excerpt(for: message, isExpanded: true, isSearchMatch: false) == nil)
    }

    @Test func theCurrentSearchMatchIsDrawnWhole() {
        #expect(MessageBodyCollapse.excerpt(for: Self.longMessage(), isExpanded: false, isSearchMatch: true) == nil)
    }

    @Test func aDeletedLongMessageIsNeverCollapsed() {
        let message = MessageItem(
            id: "a", senderName: "Ana", body: String(repeating: "word ", count: 400), sentAt: Date(),
            isDeleted: true, isOutgoing: false)
        #expect(MessageBodyCollapse.excerpt(for: message, isExpanded: false, isSearchMatch: false) == nil)
    }

    @MainActor @Test func theBubbleMemoFollowsTheMessageAndTheReader() {
        let memo = MessageBodyCollapseMemo()
        let long = Self.longMessage()
        #expect(memo.excerpt(for: long, isExpanded: false, isSearchMatch: false) != nil)
        // The same message again is the same answer; opening it, or an edit that shortens it,
        // is a new one.
        #expect(memo.excerpt(for: long, isExpanded: false, isSearchMatch: false) != nil)
        #expect(memo.excerpt(for: long, isExpanded: true, isSearchMatch: false) == nil)
        let short = MessageItem(id: "a", senderName: "Ana", body: "Hi", sentAt: Date(), isOutgoing: false)
        #expect(memo.excerpt(for: short, isExpanded: false, isSearchMatch: false) == nil)
        #expect(memo.excerpt(for: long, isExpanded: false, isSearchMatch: false) != nil)
    }

    private static func longMessage() -> MessageItem {
        MessageItem(
            id: "a", senderName: "Ana", body: String(repeating: "word ", count: 400), sentAt: Date(),
            isOutgoing: false)
    }

    @Test func theDocumentExcerptKeepsWholeBlocksAndCutsTheOneAtTheBudget() {
        let document = MarkdownDisplayDocument(
            blocks: [
                MarkdownDisplayBlockNode(id: 0, block: .heading(level: 1, text: AttributedString("Title"))),
                MarkdownDisplayBlockNode(id: 1, block: .paragraph(AttributedString("abcdefghij"))),
                MarkdownDisplayBlockNode(id: 2, block: .paragraph(AttributedString("never shown"))),
            ],
            truncated: false
        )
        // "Title" (5) + break (1) + "abcd" (4).
        let excerpt = MessageBodyCollapse.excerpt(of: document, characterBudget: 10)
        #expect(excerpt.blocks.map(\.id) == [0, 1])
        guard case .heading(1, let title) = excerpt.blocks[0].block,
            case .paragraph(let body) = excerpt.blocks[1].block
        else {
            Issue.record("expected the heading and a cut paragraph")
            return
        }
        #expect(String(title.characters) == "Title")
        #expect(String(body.characters) == "abcd…")
    }

    @Test func theDocumentExcerptCutsInsideAList() {
        let items = (0..<4).map { index in
            MarkdownDisplayListItem(
                id: index, marker: .text("•"),
                blocks: [MarkdownDisplayBlockNode(id: 0, block: .paragraph(AttributedString("item \(index)")))])
        }
        let document = MarkdownDisplayDocument(
            blocks: [MarkdownDisplayBlockNode(id: 0, block: .list(items: items))], truncated: false)
        // Two whole items (6 + 1 + 6) and two characters of the third.
        let excerpt = MessageBodyCollapse.excerpt(of: document, characterBudget: 16)
        guard case .list(let kept) = excerpt.blocks.first?.block else {
            Issue.record("expected a list")
            return
        }
        #expect(kept.map(\.id) == [0, 1, 2])
        guard case .paragraph(let last) = kept[2].blocks.first?.block else {
            Issue.record("expected a paragraph")
            return
        }
        #expect(String(last.characters) == "it…")
    }

    @Test func aCutSingleParagraphStaysAnInlineParagraph() {
        let document = MarkdownDisplayDocument(
            blocks: [MarkdownDisplayBlockNode(id: 0, block: .paragraph(AttributedString("**bold** text")))],
            truncated: true
        )
        let excerpt = MessageBodyCollapse.excerpt(of: document, characterBudget: 4)
        #expect(excerpt.inlineParagraph.map { String($0.characters) } == "**bo…")
    }

    // MARK: Expanded state on the transcript

    @Test func anOpenedMessageStaysOpenUnderItsId() {
        var bodies = ExpandedMessageBodies()
        bodies.insert("abc")
        bodies.insert("")
        #expect(bodies.contains("abc"))
        #expect(!bodies.contains("def"))
        #expect(!bodies.contains(""))
    }

    @Test func theTranscriptMarksOnlyTheOpenedRowExpanded() {
        var bodies = ExpandedMessageBodies()
        bodies.insert("b")
        let rows = Self.rows(ids: ["a", "b", "c"], expanded: bodies)
        let expanded = rows.compactMap { row -> Bool? in
            guard case .message(_, _, _, _, _, _, let isBodyExpanded) = row else { return nil }
            return isBodyExpanded
        }
        #expect(expanded == [false, true, false])
    }

    @Test func openingAMessageChangesItsRowAndHoldsItsTop() {
        var bodies = ExpandedMessageBodies()
        let collapsed = Self.rows(ids: ["a"], expanded: bodies)[0]
        bodies.insert("a")
        let opened = Self.rows(ids: ["a"], expanded: bodies)[0]
        // A changed value is what makes the table re-measure the row.
        #expect(collapsed != opened)
        #expect(collapsed.id == opened.id)
        #expect(TranscriptRow.holdsTop(from: collapsed, to: opened))
        #expect(!TranscriptRow.holdsTop(from: opened, to: opened))
        #expect(!TranscriptRow.holdsTop(from: opened, to: collapsed))
        #expect(!TranscriptRow.holdsTop(from: collapsed, to: collapsed))
    }

    @Test func aSearchMatchOpeningHoldsNoTop() throws {
        let highlight = try #require(MessageSearchHighlight(query: "body"))
        var bodies = ExpandedMessageBodies()
        let collapsed = Self.rows(ids: ["a"], expanded: bodies)[0]
        let matched = Self.rows(ids: ["a"], expanded: bodies, match: ("a", highlight))[0]
        bodies.insert("a")
        let openedMatch = Self.rows(ids: ["a"], expanded: bodies, match: ("a", highlight))[0]
        let openedAfterSearch = Self.rows(ids: ["a"], expanded: bodies)[0]
        // The search places its match on screen itself; holding the row's top would fight it.
        #expect(!TranscriptRow.holdsTop(from: collapsed, to: matched))
        #expect(!TranscriptRow.holdsTop(from: matched, to: openedMatch))
        #expect(!TranscriptRow.holdsTop(from: collapsed, to: openedMatch))
        #expect(!TranscriptRow.holdsTop(from: openedMatch, to: openedAfterSearch))
    }

    @MainActor @Test func aSearchMatchStaysOpenOnceTheSearchMovesOn() {
        let model = ConversationViewModel(
            account: AccountItem.samples[0], groupIdHex: "group", runtime: FakeMarmotRuntime(accounts: []))
        model.searchMatchDidChange(to: "a")
        model.searchMatchDidChange(to: "b")
        model.searchMatchDidChange(to: nil)
        #expect(model.expandedBodies.contains("a"))
        #expect(model.expandedBodies.contains("b"))
        let expanded = Self.rows(ids: ["a", "b", "c"], expanded: model.expandedBodies).compactMap { row -> Bool? in
            guard case .message(_, _, _, _, _, _, let isBodyExpanded) = row else { return nil }
            return isBodyExpanded
        }
        #expect(expanded == [true, true, false])
    }

    @Test func agentResponsesAutoExpandWhenUnreadOrArrivingLiveAndFoldWhenRevisited() {
        let local = AgentPreviewFixtures.person
        let agent = AgentPreviewFixtures.agent
        let human = String(repeating: "cc", count: 32)
        let session = AgentPreviewFixtures.record(
            id: AgentPreviewFixtures.eventId(1),
            event: ["type": "session", "state": "running", "title": "Session", "body": [:]],
            sender: agent,
            at: 10
        )
        let olderAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(2), text: "old", at: 20)
        let unreadHuman = timelineMessage(
            id: AgentPreviewFixtures.eventId(3),
            groupIdHex: AgentPreviewFixtures.groupIdHex,
            sender: human,
            plaintext: "human message",
            recordedAt: 30
        )
        let unreadAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(4), text: "unread", at: 40)

        // 1. Opening with unread messages expands only the unread agent response, not older
        //    already-viewed agent responses or human messages.
        var tracker = AgentAutoExpandTracker()
        let initial = Self.snapshot(
            sequence: 1,
            records: [session, olderAgent, unreadHuman, unreadAgent],
            unreadCount: 2,
            firstUnreadMessageIdHex: unreadHuman.messageIdHex
        )
        #expect(
            tracker.messageIdsToExpand(from: initial, localAccountIdHex: local, isHistoryNavigation: false)
                == [unreadAgent.messageIdHex]
        )

        // 2. While open, a live agent response at the tail expands automatically; a live human
        //    message does not.
        let liveHuman = timelineMessage(
            id: AgentPreviewFixtures.eventId(5),
            groupIdHex: AgentPreviewFixtures.groupIdHex,
            sender: human,
            plaintext: "another human",
            recordedAt: 50
        )
        let liveAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(6), text: "live", at: 60)
        let afterLive = Self.snapshot(
            sequence: 2,
            records: [session, olderAgent, unreadHuman, unreadAgent, liveHuman, liveAgent],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil
        )
        #expect(
            tracker.messageIdsToExpand(from: afterLive, localAccountIdHex: local, isHistoryNavigation: false)
                == [liveAgent.messageIdHex]
        )

        // 3. Same-second tie (response sorting before an already-seen reasoning item), clock skew,
        //    and local pending prompt replacement still expand live agent responses, while a row
        //    prepended above the oldest seen row stays folded.
        let pendingPrompt = timelineMessage(
            id: "local-pending-prompt",
            groupIdHex: AgentPreviewFixtures.groupIdHex,
            sender: local,
            plaintext: "write something long",
            recordedAt: 70
        )
        let reasoning = AgentPreviewFixtures.record(
            id: String(repeating: "ff", count: 32),
            event: ["type": "reasoning", "state": "done", "title": "Thinking", "text": "hmm", "body": [:]],
            sender: agent,
            at: 71
        )
        let afterPromptAndReasoning = Self.snapshot(
            sequence: 3,
            records: [session, olderAgent, unreadHuman, unreadAgent, liveHuman, liveAgent, pendingPrompt, reasoning],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil
        )
        #expect(
            tracker.messageIdsToExpand(
                from: afterPromptAndReasoning, localAccountIdHex: local, isHistoryNavigation: false
            ).isEmpty
        )
        let convergedPrompt = timelineMessage(
            id: AgentPreviewFixtures.eventId(8),
            groupIdHex: AgentPreviewFixtures.groupIdHex,
            sender: local,
            plaintext: "write something long",
            recordedAt: 70
        )
        let sameSecondReply = AgentPreviewFixtures.words(
            id: String(repeating: "11", count: 32), text: "same-second reply", at: 71)
        let skewedReply = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(9), text: "clock-skewed reply", at: 69)
        let backfilledOlder = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(10), text: "backfilled older", at: 5)
        let afterReplyBurst = Self.snapshot(
            sequence: 4,
            records: [
                backfilledOlder, session, olderAgent, unreadHuman, unreadAgent, liveHuman, liveAgent,
                skewedReply, convergedPrompt, sameSecondReply, reasoning,
            ],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil
        )
        #expect(
            tracker.messageIdsToExpand(from: afterReplyBurst, localAccountIdHex: local, isHistoryNavigation: false)
                == [skewedReply.messageIdHex, sameSecondReply.messageIdHex]
        )

        // 4. Jumping into older history and then paging newer through already-viewed history does
        //    not auto-expand old agent responses until the window reaches the live tail again.
        let ancientAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(7), text: "ancient", at: 1)
        let midHistoryAgent = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(11), text: "mid-history", at: 15)
        let afterJump = Self.snapshot(
            sequence: 5,
            records: [ancientAgent, session],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil,
            anchorKind: .message,
            hasMoreAfter: true
        )
        #expect(
            tracker.messageIdsToExpand(from: afterJump, localAccountIdHex: local, isHistoryNavigation: true).isEmpty
        )
        let afterNewerPageInHistory = Self.snapshot(
            sequence: 6,
            records: [ancientAgent, session, midHistoryAgent],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil,
            anchorKind: .message,
            hasMoreAfter: true
        )
        #expect(
            tracker.messageIdsToExpand(
                from: afterNewerPageInHistory, localAccountIdHex: local, isHistoryNavigation: false
            ).isEmpty
        )
        let backAtTail = Self.snapshot(
            sequence: 7,
            records: [session, olderAgent, unreadHuman, unreadAgent, liveHuman, liveAgent],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil,
            anchorKind: .latest,
            hasMoreAfter: false
        )
        #expect(
            tracker.messageIdsToExpand(from: backAtTail, localAccountIdHex: local, isHistoryNavigation: false).isEmpty
        )
        let brandNewAfterTail = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(12), text: "brand new", at: 80)
        let afterTailLive = Self.snapshot(
            sequence: 8,
            records: [session, olderAgent, unreadHuman, unreadAgent, liveHuman, liveAgent, brandNewAfterTail],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil,
            anchorKind: .latest,
            hasMoreAfter: false
        )
        #expect(
            tracker.messageIdsToExpand(from: afterTailLive, localAccountIdHex: local, isHistoryNavigation: false)
                == [brandNewAfterTail.messageIdHex]
        )

        // 5. Returning to the chat once everything has been read opens a fresh tracker with
        //    unreadCount == 0, so everything previously viewed folds automatically.
        var revisitTracker = AgentAutoExpandTracker()
        #expect(
            revisitTracker.messageIdsToExpand(from: afterLive, localAccountIdHex: local, isHistoryNavigation: false)
                .isEmpty
        )
    }

    @MainActor @Test func streamFirstJumpEchoSuppressesAgentAutoExpand() async throws {
        let local = AccountItem.samples[0].accountIdHex
        let agent = AgentPreviewFixtures.agent
        let session = AgentPreviewFixtures.record(
            id: AgentPreviewFixtures.eventId(1),
            event: ["type": "session", "state": "running", "title": "Session", "body": [:]],
            sender: agent,
            at: 10
        )
        let recentAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(2), text: "recent", at: 50)
        let ancientAgent = AgentPreviewFixtures.words(id: AgentPreviewFixtures.eventId(3), text: "ancient", at: 1)
        let midHistoryAgent = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(4), text: "mid-history", at: 20)

        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots[AgentPreviewFixtures.groupIdHex] = Self.snapshot(
            sequence: 1,
            records: [session, recentAgent],
            unreadCount: 0,
            firstUnreadMessageIdHex: nil,
            anchorKind: .latest,
            hasMoreAfter: false
        )
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: AgentPreviewFixtures.groupIdHex,
            runtime: runtime
        )
        await model.setSnapshotObserver { _ in }
        model.start()
        defer { model.stop() }
        #expect(await waitFor { model.hasPresentedWindow })
        let window = try #require(runtime.openedConversationWindows[AgentPreviewFixtures.groupIdHex])
        window.jumpGate.isEnabled = true

        let jump = Task { await model.jump(to: ancientAgent.messageIdHex) }
        await window.jumpGate.waitUntilReached()

        // Deliver the jump's snapshot via the subscription stream before the command reply resolves.
        window.push(
            Self.snapshot(
                sequence: 2,
                records: [ancientAgent],
                unreadCount: 0,
                firstUnreadMessageIdHex: nil,
                anchorKind: .message,
                hasMoreAfter: true
            )
        )
        #expect(await waitFor { model.snapshot?.revision.sequence == 2 })
        #expect(!model.expandedBodies.contains(ancientAgent.messageIdHex))

        window.jumpGate.release()
        let outcome = await jump.value
        #expect(outcome == .landed)
        #expect(!model.expandedBodies.contains(ancientAgent.messageIdHex))

        // Paging forward through older history after the stream-first jump still stays folded.
        window.push(
            Self.snapshot(
                sequence: 3,
                records: [ancientAgent, midHistoryAgent],
                unreadCount: 0,
                firstUnreadMessageIdHex: nil,
                anchorKind: .message,
                hasMoreAfter: true
            )
        )
        #expect(await waitFor { model.snapshot?.revision.sequence == 3 })
        #expect(!model.expandedBodies.contains(midHistoryAgent.messageIdHex))
    }

    private static func snapshot(
        sequence: UInt64,
        records: [TimelineMessageRecordFfi],
        unreadCount: UInt64,
        firstUnreadMessageIdHex: String?,
        anchorKind: ConversationAnchorKindFfi? = nil,
        hasMoreAfter: Bool = false
    ) -> ConversationWindowSnapshotFfi {
        let messages = records.map { record in
            ConversationMessageFfi(
                timeline: record,
                references: ConversationMessageReferencesFfi(
                    messageIdHex: record.messageIdHex,
                    sender: record.sender,
                    replyAuthor: nil,
                    mentions: [],
                    mentionsTruncated: false,
                    replyMentions: [],
                    replyMentionsTruncated: false,
                    system: nil,
                    reactions: ConversationReactionsFfi(totalCount: 0, totalKinds: 0, items: [], omittedKinds: 0)
                )
            )
        }
        let presentation = ConversationPresentationFfi(
            title: .literal(text: "Agent"),
            avatar: .placeholder(stableSeed: AgentPreviewFixtures.groupIdHex, source: .groupFallback),
            titleSource: .group,
            avatarSource: .groupFallback,
            peerId: nil,
            resolution: .cached
        )
        return ConversationWindowSnapshotFfi(
            revision: ConversationWindowRevisionFfi(generation: "g1", sequence: sequence),
            header: ConversationHeaderFfi(
                selected: presentation,
                memberCount: 3,
                archived: false,
                epoch: 1,
                lifecycle: .stable,
                disbanding: false,
                unrecoverable: false,
                capabilities: ConversationCapabilitiesFfi(
                    participation: .active,
                    isSelfAdmin: false,
                    isLastAdmin: false,
                    canSend: true,
                    canInvite: false,
                    canEditGroup: false,
                    canLeave: true,
                    requiresSelfDemoteBeforeLeave: false,
                    canCancelLeave: false,
                    canEnableDisbanding: false,
                    canDisband: false
                ),
                avatarAsset: nil
            ),
            messages: messages,
            identities: [],
            readState: ConversationOpenReadStateFfi(
                initialized: true,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                manuallyMarkedUnread: false,
                unreadCount: unreadCount,
                unreadMentionCount: 0,
                firstUnreadMessageIdHex: firstUnreadMessageIdHex
            ),
            draft: SelectedMessageDraftFfi(
                revision: MessageDraftRevisionFfi(noPointer: .init()),
                draft: nil
            ),
            pendingConfirmation: false,
            anchor: ConversationAnchorOutcomeFfi(
                kind: anchorKind ?? (firstUnreadMessageIdHex == nil ? .latest : .firstUnread),
                index: nil
            ),
            hasMoreBefore: false,
            hasMoreAfter: hasMoreAfter
        )
    }

    private static func rows(
        ids: [String], expanded: ExpandedMessageBodies, match: (id: String, highlight: MessageSearchHighlight)? = nil
    ) -> [TranscriptRow] {
        let items = ids.map { id in
            TimelineMessageDisplayItem(
                message: MessageItem(id: id, senderName: "Ana", body: "body", sentAt: Date(), isOutgoing: false),
                dayLabel: nil)
        }
        return TranscriptRow.rows(
            displayItems: items,
            paging: .empty,
            pendingOutgoingRows: [],
            unreadDividerMessageId: nil,
            searchMatchMessageId: match?.id,
            searchHighlight: match?.highlight,
            context: TranscriptRowContext(
                canVoteInPolls: true, showsDebugMetadata: false, isSelectionMode: false, localeIdentifier: "en",
                referenceDay: 0, isDirect: false),
            expandedBodies: expanded
        )
    }
}

import Foundation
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

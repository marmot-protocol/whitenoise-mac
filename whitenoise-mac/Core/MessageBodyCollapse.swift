import Foundation

/// When a long message bubble is drawn collapsed behind "Read more", and what the collapsed bubble
/// shows. A port of White Noise for iOS (`TranscriptMessagePreview.requiresReader` and
/// `MessageBodyCollapsePresentation`, #1357, #1389), with the same budgets, so one message
/// collapses at the same place on both clients.
///
/// iOS has two outcomes for a long message: past the line or character budget it expands in place,
/// and past the byte budget (`requiresReader`) "Read more" opens a separate reader sheet. The Mac
/// has no reader: every collapsed message expands in place, so both budgets only decide whether it
/// collapses.
///
/// The cut counts characters, not tokens, so it can fall inside a `:shortcode:`, a URL or a
/// `nostr:npub…` mention, which then reads as raw text until the message is opened. iOS cuts the
/// same way.
nonisolated enum MessageBodyCollapse {
    /// The collapsed bubble shows at most this many characters…
    static let maxCollapsedCharacters = 900
    /// …and at most this many lines, counting each typed line break.
    static let maxCollapsedLines = 12
    /// iOS's weighted byte budget past which a message needs its reader: each line break weighs
    /// 16 UTF-8 bytes, every other byte one.
    static let readerByteBudget = 8192
    /// iOS's inline rendering limit (`ContentSanitizer.maxMessageLength`), in UTF-8 bytes.
    static let inlineCharacterLimit = 8000
    /// Bound on what a collapsed bubble shows of a message that crosses only the byte budget: few
    /// characters, each of them many bytes (combining marks, long emoji sequences).
    static let maxCollapsedBytes = maxCollapsedCharacters * 4

    /// What a collapsed bubble draws in the message body's place.
    enum Excerpt {
        /// A Markdown document cut to the budget, keeping its blocks and inline styling.
        case document(MarkdownDisplayDocument)
        /// Plain text cut to the budget, ending in an ellipsis.
        case plain(String)
    }

    /// iOS's test for a message too long for the transcript: past the weighted byte budget, or past
    /// the inline rendering limit. Stops at the first exceeded budget.
    static func requiresReader(_ text: String) -> Bool {
        var estimate = 0
        var previousWasCR = false
        for byte in text.utf8 {
            if byte == 13 || byte == 10 {
                // A CR/LF pair is one line break.
                if byte == 13 || !previousWasCR { estimate += 16 }
            } else {
                estimate += 1
            }
            previousWasCR = byte == 13
            if estimate > readerByteBudget { return true }
        }
        return exceedsInlineLimit(text)
    }

    static func exceedsInlineLimit(_ text: String) -> Bool {
        text.utf8.count > inlineCharacterLimit
            && text.prefix(inlineCharacterLimit).endIndex != text.endIndex
    }

    /// The part of `text` a collapsed bubble shows, or nil when the whole message fits the line and
    /// character budget. A CR/LF pair is one Swift `Character` and starts a single new line.
    static func snippet(_ text: String) -> String? {
        var remainingLines = maxCollapsedLines
        for (offset, index) in text.indices.enumerated() {
            if offset == maxCollapsedCharacters { return String(text[..<index]) }
            if text[index].isNewline {
                remainingLines -= 1
                if remainingLines == 0 { return String(text[..<index]) }
            }
        }
        return nil
    }

    /// The collapsed prefix of `text`, or nil when the message is drawn whole. The line and
    /// character budget decides first; a message that passes it but crosses the byte budget is cut
    /// at `maxCollapsedBytes`.
    static func collapsedPrefix(_ text: String) -> String? {
        if let snippet = snippet(text) { return snippet }
        guard requiresReader(text) else { return nil }
        var bytes = 0
        for index in text.indices {
            bytes += text[index].utf8.count
            if bytes > maxCollapsedBytes { return String(text[..<index]) }
        }
        return nil
    }

    /// What the bubble draws of `message`: its collapsed body, or nil when it is drawn whole. A
    /// message the reader opened is drawn whole, and so is the current search match, so its marked
    /// words are on screen; a GIPHY envelope draws as its GIF, not as text.
    static func excerpt(for message: MessageItem, isExpanded: Bool, isSearchMatch: Bool) -> Excerpt? {
        guard !isExpanded, !isSearchMatch, message.remoteGiphyMedia == nil else { return nil }
        return excerpt(for: message)
    }

    /// The collapsed body of `message`, or nil when it is drawn whole.
    static func excerpt(for message: MessageItem) -> Excerpt? {
        guard !message.isDeleted else { return nil }
        if let document = message.contentMarkdown {
            // The blocks' own text, one field per line, as the bubble lays them out.
            let text = document.blocks.flatMap { $0.block.excerptFields }.joined(separator: "\n")
            guard let prefix = collapsedPrefix(text) else { return nil }
            return .document(excerpt(of: document, characterBudget: prefix.count))
        }
        let body = message.rawBubbleDisplayBody
        guard let prefix = collapsedPrefix(body) else { return nil }
        return .plain(prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…")
    }

    /// `document` cut after `characterBudget` characters of its text, counting one for each break
    /// between blocks, keeping block structure and inline styling up to the cut. The block that is
    /// cut ends in an ellipsis.
    static func excerpt(of document: MarkdownDisplayDocument, characterBudget: Int) -> MarkdownDisplayDocument {
        var cutter = MarkdownExcerptCutter(remaining: characterBudget)
        let blocks = cutter.prefix(document.blocks, hasFollowingBlock: false)
        return MarkdownDisplayDocument(
            blocks: blocks, truncated: false, timestamps: MarkdownTimestampContent(scanning: blocks))
    }
}

/// Walks a document's blocks in reading order, spending a character budget on their text.
nonisolated private struct MarkdownExcerptCutter {
    var remaining: Int
    private var hasText = false

    init(remaining: Int) {
        self.remaining = remaining
    }

    /// The line break between this field and the previous one costs a character.
    private mutating func beginField() {
        if hasText { remaining -= 1 }
        hasText = true
    }

    private mutating func consume(_ count: Int, hasFollowingBlock: Bool) {
        remaining -= count
        // One remaining separator cannot show any text from the next block.
        if remaining == 1, hasFollowingBlock { remaining = 0 }
    }

    mutating func prefix(_ text: AttributedString, hasFollowingBlock: Bool) -> AttributedString {
        beginField()
        let kept = text.characters.prefix(max(0, remaining))
        consume(kept.count, hasFollowingBlock: hasFollowingBlock)
        guard remaining <= 0 else { return text }
        return AttributedString(text[text.startIndex..<kept.endIndex]) + AttributedString("…")
    }

    mutating func prefix(_ text: String, hasFollowingBlock: Bool) -> String {
        beginField()
        let kept = text.prefix(max(0, remaining))
        consume(kept.count, hasFollowingBlock: hasFollowingBlock)
        guard remaining <= 0 else { return text }
        return String(kept) + "…"
    }

    mutating func prefix(_ nodes: [MarkdownDisplayBlockNode], hasFollowingBlock: Bool) -> [MarkdownDisplayBlockNode] {
        var result: [MarkdownDisplayBlockNode] = []
        for (index, node) in nodes.enumerated() {
            guard remaining > 0 else { break }
            let more = hasFollowingBlock || index + 1 < nodes.count
            result.append(MarkdownDisplayBlockNode(id: node.id, block: prefix(node.block, hasFollowingBlock: more)))
        }
        return result
    }

    private mutating func prefix(_ block: MarkdownDisplayBlock, hasFollowingBlock more: Bool) -> MarkdownDisplayBlock {
        switch block {
        case .paragraph(let text):
            return .paragraph(prefix(text, hasFollowingBlock: more))
        case .heading(let level, let text):
            return .heading(level: level, text: prefix(text, hasFollowingBlock: more))
        case .codeBlock(let code):
            return .codeBlock(prefix(code, hasFollowingBlock: more))
        case .mathBlock(let math):
            return .mathBlock(prefix(math, hasFollowingBlock: more))
        case .thematicBreak:
            beginField()
            consume(1, hasFollowingBlock: more)
            return block
        case .blockQuote(let nodes):
            return .blockQuote(prefix(nodes, hasFollowingBlock: more))
        case .list(let items):
            var kept: [MarkdownDisplayListItem] = []
            for (index, item) in items.enumerated() {
                guard remaining > 0 else { break }
                let blocks = prefix(item.blocks, hasFollowingBlock: more || index + 1 < items.count)
                kept.append(MarkdownDisplayListItem(id: item.id, marker: item.marker, blocks: blocks))
            }
            return .list(items: kept)
        case .table(let header, let rows):
            let cellCount = header.count + rows.reduce(0) { $0 + $1.cells.count }
            var seen = 0
            func cut(_ cells: [MarkdownDisplayTableCell]) -> [MarkdownDisplayTableCell] {
                var kept: [MarkdownDisplayTableCell] = []
                for cell in cells {
                    guard remaining > 0 else { break }
                    seen += 1
                    let text = prefix(cell.text, hasFollowingBlock: more || seen < cellCount)
                    kept.append(MarkdownDisplayTableCell(id: cell.id, text: text))
                }
                return kept
            }
            let keptHeader = cut(header)
            var keptRows: [MarkdownDisplayTableRow] = []
            for row in rows {
                guard remaining > 0 else { break }
                keptRows.append(MarkdownDisplayTableRow(id: row.id, cells: cut(row.cells)))
            }
            return .table(header: keptHeader, rows: keptRows)
        case .details(let summary, let isInitiallyOpen, let nodes):
            let keptSummary =
                summary.characters.isEmpty
                ? summary : prefix(summary, hasFollowingBlock: more || !nodes.isEmpty)
            let keptNodes = remaining > 0 ? prefix(nodes, hasFollowingBlock: more) : []
            return .details(summary: keptSummary, isInitiallyOpen: isInitiallyOpen, blocks: keptNodes)
        }
    }
}

extension MarkdownDisplayBlock {
    /// The block's text as the collapse budget counts it: one field per line of layout, and a
    /// placeholder character for a divider, which takes a line of its own. Mirrors iOS's
    /// `textFields(for: .excerpt)`.
    nonisolated var excerptFields: [String] {
        switch self {
        case .paragraph(let text), .heading(_, let text):
            [String(text.characters)]
        case .codeBlock(let text), .mathBlock(let text):
            [text]
        case .thematicBreak:
            ["\u{fffc}"]
        case .blockQuote(let nodes):
            nodes.flatMap { $0.block.excerptFields }
        case .list(let items):
            items.flatMap { $0.blocks.flatMap { $0.block.excerptFields } }
        case .table(let header, let rows):
            (header + rows.flatMap(\.cells)).map { String($0.text.characters) }
        case .details(let summary, _, let nodes):
            (summary.characters.isEmpty ? [] : [String(summary.characters)])
                + nodes.flatMap { $0.block.excerptFields }
        }
    }
}

/// The messages the reader opened with "Read more", by message id, for the life of the
/// conversation's transcript: a table cell is rebuilt when its row scrolls away and back, and an
/// opened message must stay open through that. It only grows, bounded by what the reader opens
/// (and the search matches they step through), and goes with the conversation's model.
nonisolated struct ExpandedMessageBodies: Equatable {
    private(set) var messageIds: Set<String> = []

    func contains(_ messageId: String) -> Bool {
        messageIds.contains(messageId)
    }

    mutating func insert(_ messageId: String) {
        guard !messageId.isEmpty else { return }
        messageIds.insert(messageId)
    }
}

/// The last answer of `MessageBodyCollapse.excerpt(for:isExpanded:isSearchMatch:)` for one bubble.
/// A bubble's body runs again on every hover, and deciding whether a Markdown message collapses
/// walks all of its text; this keeps that to once per new message value. A message that has not
/// changed is the same copy, so comparing it is the storage-identity check of its fields.
final class MessageBodyCollapseMemo {
    private struct Key: Equatable {
        let message: MessageItem
        let isExpanded: Bool
        let isSearchMatch: Bool
    }

    private var key: Key?
    private var excerpt: MessageBodyCollapse.Excerpt?

    func excerpt(for message: MessageItem, isExpanded: Bool, isSearchMatch: Bool) -> MessageBodyCollapse.Excerpt? {
        let key = Key(message: message, isExpanded: isExpanded, isSearchMatch: isSearchMatch)
        if key == self.key { return excerpt }
        excerpt = MessageBodyCollapse.excerpt(for: message, isExpanded: isExpanded, isSearchMatch: isSearchMatch)
        self.key = key
        return excerpt
    }
}

import Foundation
import MarmotKit
import SwiftUI

/// npub/nprofile bech32 → known display name, keyed as the entity carries it (`entity.bech32`).
/// Empty when no roster is loaded, in which case mentions keep their truncated-bech32 fallback.
/// Injected through the builder so the transformation stays pure and off-main.
typealias MarkdownMentionNames = [String: String]

// Pure FFI → display-model transformation (built off-main while mapping a timeline window,
// read on the main actor by the views). Marked `nonisolated` so it does not inherit the
// module's default main-actor isolation — otherwise constructing it from `MessageItem.init`
// (nonisolated) warns about calling a main-actor initializer from a nonisolated context.

nonisolated struct MarkdownDisplayDocument: Sendable {
    let blocks: [MarkdownDisplayBlockNode]
    let truncated: Bool
    /// Whether any run is a MarmotKit 0.13 `<t:…>` timestamp, so views only re-format documents
    /// that have one. See `MarkdownTimestampRefresh.swift`.
    let timestamps: MarkdownTimestampContent

    /// A single paragraph can share its final line with compact message metadata.
    /// More elaborate block layouts keep their own independent flow so lists,
    /// tables, and code blocks are never flattened just to save vertical space.
    var inlineParagraph: AttributedString? {
        guard !truncated,
            blocks.count == 1,
            case .paragraph(let text) = blocks[0].block
        else { return nil }
        return text
    }

    /// Block quotes, lists, and inline emphasis/link/image-alt all recurse over the
    /// `MarkdownDocumentFfi` AST, which is derived from untrusted peer message content.
    /// Bound the Swift-side recursion so attacker-chosen nesting cannot overflow the
    /// stack. 32 matches the media JSON traversal guard in `Core/MarmotMapping.swift`.
    /// Past the limit, the over-depth remainder collapses to empty safe display rather
    /// than preserving nested structure.
    fileprivate static let maxDepth = 32

    /// Upper bound on SwiftUI-producing display nodes per message (top-level and nested
    /// blocks, list items, table rows, and table cells). Inline AST nodes collapse into a
    /// single `AttributedString`/`Text` and do not consume slots. Prevents attacker-crafted
    /// wide tables or long lists from materializing thousands of non-lazy `Grid`/`ForEach`
    /// children in one bubble.
    static let maxDisplayNodes = 256

    /// Direct construction from an already-rendered block tree. Used only by the in-place mention
    /// relabel (`MarkdownMentionRelabeling`), which rewrites runs of an existing document rather
    /// than re-deriving one from the AST — there is no budget or depth to re-apply, both having
    /// been enforced when this document was first built.
    init(blocks: [MarkdownDisplayBlockNode], truncated: Bool, timestamps: MarkdownTimestampContent = .none) {
        self.blocks = blocks
        self.truncated = truncated
        self.timestamps = timestamps
    }

    init(
        document: MarkdownDocumentFfi,
        mentionNames: MarkdownMentionNames = [:]
    ) {
        var swiftTruncated = false
        var budget = MarkdownDisplayBudget(limit: Self.maxDisplayNodes)
        self.blocks = Self.makeBlocks(
            from: document.blocks,
            remainingDepth: Self.maxDepth,
            mentionNames: mentionNames,
            budget: &budget,
            truncated: &swiftTruncated
        )
        self.truncated = document.truncated || swiftTruncated || budget.didTruncate
        self.timestamps = MarkdownTimestampContent(scanning: blocks)
    }

    fileprivate static func makeBlocks(
        from blocks: [MarkdownBlockFfi],
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        budget: inout MarkdownDisplayBudget,
        truncated: inout Bool
    ) -> [MarkdownDisplayBlockNode] {
        guard remainingDepth > 0 else {
            truncated = truncated || !blocks.isEmpty
            return []
        }
        var result: [MarkdownDisplayBlockNode] = []
        for (index, block) in blocks.enumerated() {
            guard budget.takeOne() else { break }
            result.append(
                MarkdownDisplayBlockNode(
                    id: index,
                    block: MarkdownDisplayBlock(
                        block,
                        remainingDepth: remainingDepth,
                        mentionNames: mentionNames,
                        budget: &budget,
                        truncated: &truncated
                    )
                )
            )
        }
        return result
    }
}

nonisolated fileprivate struct MarkdownDisplayBudget {
    private(set) var remaining: Int
    private(set) var didTruncate = false

    init(limit: Int) {
        remaining = limit
    }

    /// Reserves up to `count` display-node slots; returns how many were granted.
    mutating func take(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        if remaining <= 0 {
            didTruncate = true
            return 0
        }
        let granted = min(count, remaining)
        remaining -= granted
        if granted < count {
            didTruncate = true
        }
        return granted
    }

    mutating func takeOne() -> Bool {
        take(1) == 1
    }
}

nonisolated struct MarkdownDisplayBlockNode: Identifiable, Sendable {
    let id: Int
    let block: MarkdownDisplayBlock
}

nonisolated enum MarkdownDisplayBlock: Sendable {
    case paragraph(AttributedString)
    case heading(level: UInt8, text: AttributedString)
    case thematicBreak
    case codeBlock(String)
    case blockQuote([MarkdownDisplayBlockNode])
    case list(items: [MarkdownDisplayListItem])
    case table(header: [MarkdownDisplayTableCell], rows: [MarkdownDisplayTableRow])
    case mathBlock(String)
    case details(summary: AttributedString, isInitiallyOpen: Bool, blocks: [MarkdownDisplayBlockNode])

    fileprivate init(
        _ block: MarkdownBlockFfi,
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        budget: inout MarkdownDisplayBudget,
        truncated: inout Bool
    ) {
        switch block {
        case .paragraph(let inlines):
            self = .paragraph(
                MarkdownDisplayInlineBuilder.attributedString(
                    from: inlines,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            )
        case .heading(let level, let inlines):
            self = .heading(
                level: level,
                text: MarkdownDisplayInlineBuilder.attributedString(
                    from: inlines,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            )
        case .thematicBreak:
            self = .thematicBreak
        case .codeBlock(_, _, let content):
            self = .codeBlock(Self.trimmingTrailingNewlines(PeerDisplayText.strippingBidiControls(content)))
        case .blockQuote(let blocks, _):
            self = .blockQuote(
                MarkdownDisplayDocument.makeBlocks(
                    from: blocks,
                    remainingDepth: remainingDepth - 1,
                    mentionNames: mentionNames,
                    budget: &budget,
                    truncated: &truncated
                )
            )
        case .listBlock(let kind, _, let items):
            self = .list(
                items: Self.listItems(
                    kind: kind,
                    items: items,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    budget: &budget,
                    truncated: &truncated
                )
            )
        case .table(_, let header, let rows):
            let headerCount = budget.take(header.count)
            let displayHeader = Self.tableCells(
                from: Array(header.prefix(headerCount)),
                remainingDepth: remainingDepth,
                mentionNames: mentionNames,
                truncated: &truncated
            )
            var displayRows: [MarkdownDisplayTableRow] = []
            for (rowIndex, row) in rows.enumerated() {
                guard budget.takeOne() else { break }
                let cellCount = budget.take(row.count)
                let cells = Self.tableCells(
                    from: Array(row.prefix(cellCount)),
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
                guard row.isEmpty || !cells.isEmpty else { break }
                displayRows.append(MarkdownDisplayTableRow(id: rowIndex, cells: cells))
            }
            self = .table(header: displayHeader, rows: displayRows)
        case .mathBlock(let content):
            self = .mathBlock(Self.trimmingTrailingNewlines(PeerDisplayText.strippingBidiControls(content)))
        case .details(let summary, let open, let body, _):
            let summaryText = MarkdownDisplayInlineBuilder.attributedString(
                from: summary,
                remainingDepth: remainingDepth,
                mentionNames: mentionNames,
                truncated: &truncated
            )
            let bodyBlocks = MarkdownDisplayDocument.makeBlocks(
                from: body,
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                budget: &budget,
                truncated: &truncated
            )
            self = .details(summary: summaryText, isInitiallyOpen: open, blocks: bodyBlocks)
        @unknown default:
            self = .paragraph(AttributedString())
        }
    }

    /// CommonMark fenced code blocks include a trailing newline from the line before the closing
    /// fence, which renders as an extra blank line at the bottom of the block (and would execute
    /// immediately if pasted into a terminal). Strip trailing newlines while keeping leading
    /// indentation and internal blank lines intact.
    private static func trimmingTrailingNewlines(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex {
            let prev = text.index(before: end)
            if text[prev].isNewline {
                end = prev
            } else {
                break
            }
        }
        return end == text.endIndex ? text : String(text[..<end])
    }

    private static func listItems(
        kind: MarkdownListKindFfi,
        items: [MarkdownListItemFfi],
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        budget: inout MarkdownDisplayBudget,
        truncated: inout Bool
    ) -> [MarkdownDisplayListItem] {
        var result: [MarkdownDisplayListItem] = []
        for (index, item) in items.enumerated() {
            guard budget.takeOne() else { break }
            let blocks = MarkdownDisplayDocument.makeBlocks(
                from: item.blocks,
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                budget: &budget,
                truncated: &truncated
            )
            guard item.blocks.isEmpty || !blocks.isEmpty else { break }
            result.append(
                MarkdownDisplayListItem(
                    id: index,
                    marker: listMarker(kind: kind, item: item, index: index),
                    blocks: blocks
                )
            )
        }
        return result
    }

    private static func listMarker(
        kind: MarkdownListKindFfi,
        item: MarkdownListItemFfi,
        index: Int
    ) -> MarkdownDisplayListMarker {
        if let checked = item.checked {
            return .checkbox(checked)
        }
        switch kind {
        case .ordered(let start, _):
            return .text("\(Int(start) + index).")
        case .bullet:
            return .text("•")
        @unknown default:
            return .text("•")
        }
    }

    private static func tableCells(
        from cells: [MarkdownTableCellFfi],
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        truncated: inout Bool
    ) -> [MarkdownDisplayTableCell] {
        cells.enumerated().map { index, cell in
            MarkdownDisplayTableCell(
                id: index,
                text: MarkdownDisplayInlineBuilder.attributedString(
                    from: cell.inlines,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            )
        }
    }
}

nonisolated struct MarkdownDisplayListItem: Identifiable, Sendable {
    let id: Int
    let marker: MarkdownDisplayListMarker
    let blocks: [MarkdownDisplayBlockNode]
}

nonisolated enum MarkdownDisplayListMarker: Sendable {
    case checkbox(Bool)
    case text(String)
}

nonisolated struct MarkdownDisplayTableCell: Identifiable, Sendable {
    let id: Int
    let text: AttributedString
}

nonisolated struct MarkdownDisplayTableRow: Identifiable, Sendable {
    let id: Int
    let cells: [MarkdownDisplayTableCell]
}

/// A profile mention keeps its identity when its label, color, or search highlighting changes.
nonisolated enum MarkdownMentionAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "whitenoise.markdownMention"
}

nonisolated fileprivate struct MarkdownDisplayLink {
    enum Presentation {
        case underlined
        case mention
    }

    let url: URL
    let presentation: Presentation
}

nonisolated enum MarkdownDisplayInlineBuilder {
    static func attributedString(
        from inlines: [MarkdownInlineFfi],
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames = [:]
    ) -> AttributedString {
        var truncated = false
        return attributedString(
            from: inlines,
            remainingDepth: remainingDepth,
            mentionNames: mentionNames,
            truncated: &truncated
        )
    }

    fileprivate static func attributedString(
        from inlines: [MarkdownInlineFfi],
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        truncated: inout Bool
    ) -> AttributedString {
        guard remainingDepth > 0 else {
            truncated = truncated || !inlines.isEmpty
            return AttributedString()
        }
        var result = AttributedString()
        for inline in inlines {
            result.append(
                render(
                    inline,
                    intent: [],
                    link: nil,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            )
        }
        return result
    }

    private static func render(
        _ inline: MarkdownInlineFfi,
        intent: InlinePresentationIntent,
        link: MarkdownDisplayLink?,
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        truncated: inout Bool
    ) -> AttributedString {
        switch inline {
        case .text(let content):
            return styled(content, intent: intent, link: link)
        // A typed newline is a line break in a chat message, as every chat app draws it. CommonMark
        // would join the lines with a space, which collapses a message written over several lines.
        case .softBreak:
            return styled("\n", intent: intent, link: link)
        case .hardBreak:
            return styled("\n", intent: intent, link: link)
        case .code(let content):
            return styled(content, intent: intent.union(.code), link: link)
        case .emph(let children):
            return concat(
                children,
                intent: intent.union(.emphasized),
                link: link,
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                truncated: &truncated
            )
        case .strong(let children):
            return concat(
                children,
                intent: intent.union(.stronglyEmphasized),
                link: link,
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                truncated: &truncated
            )
        case .strikethrough(let children):
            return concat(
                children,
                intent: intent.union(.strikethrough),
                link: link,
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                truncated: &truncated
            )
        case .link(_, _, let children, _, let verdict):
            return concat(
                children,
                intent: intent,
                link: actionableURL(from: verdict),
                remainingDepth: remainingDepth - 1,
                mentionNames: mentionNames,
                truncated: &truncated
            )
        case .image(_, let title, let alt, _):
            if !alt.isEmpty {
                return concat(
                    alt,
                    intent: intent,
                    link: link,
                    remainingDepth: remainingDepth - 1,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            }
            return styled(title ?? "", intent: intent, link: link)
        case .autolink(let url, _, _, let verdict):
            return styled(url, intent: intent, link: actionableURL(from: verdict))
        case .math(let content):
            return styled(content, intent: intent.union(.code), link: link)
        case .nostrMention(let entity), .nostrUri(let entity):
            return nostrEntity(entity, intent: intent, mentionNames: mentionNames)
        case .timestamp(let unixSeconds, let style):
            var text = styled(
                MarkdownTimestampFormatter.text(unixSeconds: unixSeconds, style: style),
                intent: intent,
                link: link
            )
            // Tagged so a view can re-format it for the current clock, locale and time zone.
            text[MarkdownTimestampAttribute.self] = MarkdownTimestampValue(unixSeconds: unixSeconds, style: style)
            return text
        @unknown default:
            return AttributedString()
        }
    }

    private static func actionableURL(
        from verdict: MarkdownLinkVerdictFfi
    ) -> MarkdownDisplayLink? {
        switch verdict {
        case .inert:
            return nil
        case .inApp(let urlString):
            guard let url = URL(string: urlString) else { return nil }
            return MarkdownDisplayLink(url: url, presentation: .underlined)
        case .external(let urlString, let displayHost, let confirmationReasons):
            guard let url = URL(string: urlString) else { return nil }
            let scheme = url.scheme?.lowercased()
            if scheme == "http" || scheme == "https" {
                guard MarkdownLinkPolicy.isAllowedExternalURL(url) else { return nil }
            } else if scheme != "mailto" {
                return nil
            }
            if !confirmationReasons.isEmpty {
                MarkdownLinkVerdictRegistry.shared.recordFlagged(
                    url: url,
                    displayHost: displayHost,
                    confirmationReasons: confirmationReasons
                )
            } else {
                MarkdownLinkVerdictRegistry.shared.recordClean(url: url)
            }
            return MarkdownDisplayLink(url: url, presentation: .underlined)
        @unknown default:
            return nil
        }
    }

    private static func concat(
        _ inlines: [MarkdownInlineFfi],
        intent: InlinePresentationIntent,
        link: MarkdownDisplayLink?,
        remainingDepth: Int,
        mentionNames: MarkdownMentionNames,
        truncated: inout Bool
    ) -> AttributedString {
        guard remainingDepth > 0 else {
            truncated = truncated || !inlines.isEmpty
            return AttributedString()
        }
        var result = AttributedString()
        for inline in inlines {
            result.append(
                render(
                    inline,
                    intent: intent,
                    link: link,
                    remainingDepth: remainingDepth,
                    mentionNames: mentionNames,
                    truncated: &truncated
                )
            )
        }
        return result
    }

    private static func concat(
        _ text: String,
        intent: InlinePresentationIntent,
        link: MarkdownDisplayLink?
    ) -> AttributedString {
        styled(text, intent: intent, link: link)
    }

    private static func styled(
        _ string: String,
        intent: InlinePresentationIntent,
        link: MarkdownDisplayLink?
    ) -> AttributedString {
        var attributed = AttributedString(PeerDisplayText.strippingBidiControls(string))
        if !intent.isEmpty {
            attributed.inlinePresentationIntent = intent
        }
        if let link {
            attributed.link = link.url
            // A link is the one run that keeps the app's blue; everything else in a bubble,
            // mentions included, takes the bubble's own content color through its tint.
            switch link.presentation {
            case .mention:
                attributed[MarkdownMentionAttribute.self] = true
            case .underlined:
                attributed.underlineStyle = .single
                attributed.foregroundColor = WNColor.intentionInfoContent
            }
        }
        return attributed
    }

    private static func nostrEntity(
        _ entity: MarkdownNostrEntityFfi,
        intent: InlinePresentationIntent,
        mentionNames: MarkdownMentionNames
    ) -> AttributedString {
        let shortReference = MarkdownMentionText.shortBech32(entity.bech32)
        let displayText: String
        let presentation: MarkdownDisplayLink.Presentation
        switch entity.hrp {
        case .npub, .nprofile:
            // A known group member renders as "@Display Name"; otherwise the truncated bech32
            // keeps the reference legible and tappable. One shared rule with the in-place
            // relabel, so a rename lands on exactly the text a re-projection would have produced.
            displayText = MarkdownMentionText.label(forBech32: entity.bech32, name: mentionNames[entity.bech32])
            presentation = .mention
        case .note, .nevent, .naddr, .nrelay:
            displayText = shortReference
            presentation = .underlined
        @unknown default:
            displayText = shortReference
            presentation = .underlined
        }
        let attributed = styled(
            displayText,
            intent: intent,
            link: MarkdownLinkPolicy.nostrURL(for: entity.bech32).map {
                MarkdownDisplayLink(url: $0, presentation: presentation)
            }
        )
        // A mention carries no color or underline of its own: `MessageLinkText` sets it semibold
        // on a pill in the bubble's content color, as on iOS — an `nprofile` included.
        return attributed
    }
}

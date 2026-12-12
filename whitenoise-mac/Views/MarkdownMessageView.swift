//
//  MarkdownMessageView.swift
//  whitenoise-mac
//
//  Renders the precomputed Markdown display model held by MessageItem. Inline
//  attributed strings and stable block ids are built when the message is mapped,
//  keeping SwiftUI body/layout passes cheap while the transcript scrolls.
//

import MarmotKit
import SwiftUI

struct MarkdownMessageView: View {
    let message: MessageItem
    /// What a collapsed long message shows in place of its body (`MessageBodyCollapse`); nil
    /// draws the whole message.
    var excerpt: MessageBodyCollapse.Excerpt?
    var trailingMetadata: Text?

    init(message: MessageItem, excerpt: MessageBodyCollapse.Excerpt? = nil, trailingMetadata: Text? = nil) {
        self.message = message
        self.excerpt = excerpt
        self.trailingMetadata = trailingMetadata
    }

    var body: some View {
        let document: MarkdownDisplayDocument? =
            switch excerpt {
            case .document(let cut): cut
            case .plain: nil
            case nil: message.contentMarkdown
            }
        let plainBody: String? =
            if case .plain(let text) = excerpt { text } else { nil }
        // Only documents with a `<t:…>` timestamp pay for re-formatting at draw time.
        if let document, document.timestamps != .none {
            MarkdownTimestampRefresher(document: document) { refreshed in
                MarkdownMessageContent(
                    message: message, document: refreshed, plainBody: plainBody, trailingMetadata: trailingMetadata)
            }
        } else {
            MarkdownMessageContent(
                message: message, document: document, plainBody: plainBody, trailingMetadata: trailingMetadata)
        }
    }
}

private struct MarkdownMessageContent: View {
    @Environment(\.customEmojiGlyphs) private var customEmoji
    @Environment(\.messageSearchHighlight) private var searchHighlight
    @Environment(\.messageBubblePolarity) private var bubblePolarity
    let message: MessageItem
    let document: MarkdownDisplayDocument?
    /// The untokenised text to draw instead of the whole body, for a collapsed message.
    var plainBody: String?
    let trailingMetadata: Text?

    var body: some View {
        if let inlineParagraph = document?.inlineParagraph {
            MessageLinkText(
                text: SearchMatchHighlightStyle.marking(inlineParagraph, with: searchHighlight),
                layoutID: "inline",
                trailing: trailingMetadata,
                glyphs: customEmoji
            )
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        } else if let document {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(document.blocks) { block in
                    MarkdownBlockView(block: block.block, layoutID: "\(block.id)")
                }
                if document.truncated {
                    Text(L10n.string("… (message truncated)"))
                        .font(MessageTypography.footer)
                        .foregroundStyle(MarkdownSecondaryContent.color(on: bubblePolarity))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            // Fallback for bubbles the core didn't tokenise (or non-Markdown rows).
            // NB: do not add `.textSelection` here (nor in the inline/code views below).
            // Selection is gated once, on hover, at the bubble level (MessageBubble's
            // `.textSelection(isSelectable ? …)`), so only the single active bubble is backed
            // by a selection NSView. Enabling it per-Text across the whole transcript backs
            // every Text with an NSView selection overlay, which destabilises the
            // ScrollView/LazyVStack scroll-anchor resolution into a multi-second main-thread
            // layout loop on send (Instruments: continuous SelectionOverlay.updateNSView /
            // ScrollViewAdjustedState.adjustOffsetIfNeeded). See whitenoise-mac#205.
            textWithMetadata(rawBody())
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The untokenised body, marked only while it is the current search match.
    private func rawBody() -> Text {
        let body = plainBody ?? message.rawBubbleDisplayBody
        guard let searchHighlight else {
            return CustomEmojiTextBuilder.text(body, glyphs: customEmoji)
        }
        return CustomEmojiTextBuilder.text(
            SearchMatchHighlightStyle.marking(body, with: searchHighlight),
            glyphs: customEmoji)
    }

    private func textWithMetadata(_ body: Text) -> Text {
        guard let trailingMetadata else { return body }
        return body + trailingMetadata
    }
}

/// Headings step up from the message's `.body` through Apple's own styles rather than fixed
/// sizes, so they keep their place in the hierarchy at any text size.
nonisolated enum MarkdownHeadingStyle {
    static func font(for level: UInt8) -> Font {
        switch level {
        case 1: return .title3.weight(.semibold)
        case 2: return .headline
        default: return MessageTypography.bodySemibold
        }
    }
}

/// Markdown's quieter runs — block quotes, list markers, the truncation note — in the secondary
/// role of the bubble they are drawn on, so a quote inside a sent bubble does not fall back to a
/// window color that only reads on the received one.
nonisolated enum MarkdownSecondaryContent {
    static func color(on polarity: MessageBubblePolarity?) -> Color {
        polarity?.secondaryContent ?? WNColor.backgroundContentSecondary
    }
}

private struct MarkdownBlockView: View {
    @Environment(\.messageBubblePolarity) private var bubblePolarity
    let block: MarkdownDisplayBlock
    /// This block's path from the top of the message, e.g. `2.l0.1` — see `MessageLinkText`.
    let layoutID: String

    var body: some View {
        switch block {
        case .paragraph(let text):
            MarkdownInlineText(text: text, layoutID: layoutID)

        case .heading(let level, let text):
            MarkdownInlineText(text: text, layoutID: layoutID)
                .font(MarkdownHeadingStyle.font(for: level))

        case .thematicBreak:
            Divider().padding(.vertical, 2)

        case .codeBlock(let content):
            MarkdownCodeBlock(content: content)

        case .blockQuote(let blocks):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(MarkdownSecondaryContent.color(on: bubblePolarity))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(blocks) { inner in
                        MarkdownBlockView(block: inner.block, layoutID: "\(layoutID).q\(inner.id)")
                    }
                }
                .foregroundStyle(MarkdownSecondaryContent.color(on: bubblePolarity))
            }

        case .list(let items):
            MarkdownListView(items: items, layoutID: layoutID)

        case .table(let header, let rows):
            MarkdownTableView(header: header, rows: rows, layoutID: layoutID)

        case .mathBlock(let content):
            MarkdownCodeBlock(content: content)

        case .details(let summary, let isInitiallyOpen, let blocks):
            MarkdownDetailsView(
                summary: summary,
                isInitiallyOpen: isInitiallyOpen,
                blocks: blocks,
                layoutID: layoutID
            )
        }
    }

}

private struct MarkdownDetailsView: View {
    @Environment(\.messageBubblePolarity) private var bubblePolarity
    private let summary: AttributedString
    private let blocks: [MarkdownDisplayBlockNode]
    private let layoutID: String
    @State private var isExpanded: Bool

    init(summary: AttributedString, isInitiallyOpen: Bool, blocks: [MarkdownDisplayBlockNode], layoutID: String) {
        self.summary = summary
        self.blocks = blocks
        self.layoutID = layoutID
        self._isExpanded = State(initialValue: isInitiallyOpen)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(blocks) { inner in
                    MarkdownBlockView(block: inner.block, layoutID: "\(layoutID).d\(inner.id)")
                }
            }
            .padding(.top, 4)
        } label: {
            if summary.characters.isEmpty {
                Text(L10n.string("Details"))
            } else {
                MarkdownInlineText(text: summary, layoutID: "\(layoutID).ds")
            }
        }
        .tint(MarkdownSecondaryContent.color(on: bubblePolarity))
    }
}

/// Renders a run of inline nodes as a single wrapping `Text`.
private struct MarkdownInlineText: View {
    @Environment(\.customEmojiGlyphs) private var customEmoji
    @Environment(\.messageSearchHighlight) private var searchHighlight
    let text: AttributedString
    let layoutID: String

    var body: some View {
        // No `.textSelection(.enabled)` — see the note in MarkdownMessageView.body.
        MessageLinkText(
            text: SearchMatchHighlightStyle.marking(text, with: searchHighlight), layoutID: layoutID,
            glyphs: customEmoji
        )
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The fenced-code and math-block pair, named so the contrast between the two can be asserted
/// against the same values the view draws.
nonisolated enum MarkdownCodeBlockPalette {
    /// `backgroundContentSecondary` as a *fill* looks odd written down, but it is what the other
    /// clients set behind code: the neutral `500`/`400` step is the one mid-gray that reads as a
    /// distinct block against the sent bubble and the received bubble alike, in both appearances. A
    /// wash keyed off `.primary` cannot, because it changes direction between them while the sent
    /// bubble does too.
    static let fill = WNColor.backgroundContentSecondary

    /// Named rather than inherited, for two reasons. A code block nested in a block quote inherits
    /// the quote's `backgroundContentSecondary` — the block's own fill — so its text was drawn in
    /// exactly the color behind it and disappeared. And the app-wide `backgroundContentPrimary` it
    /// inherits everywhere else only clears 2.52:1 on this mid-gray in dark appearance, where
    /// `fillContentPrimary` clears 7.85:1 (4.74:1 in light). One named token fixes both: the block
    /// reads the same whatever it is nested in.
    static let content = WNColor.fillContentPrimary

    /// The AppKit twins of the two above, so the contrast between them can be asserted on the
    /// dynamic colors themselves rather than on a snapshot frozen by `NSColor(someSwiftUIColor)` —
    /// see the note on that conversion in `WNNSColor`.
    static let nsFill = WNNSColor.backgroundContentSecondary
    static let nsContent = WNNSColor.fillContentPrimary
}

private struct MarkdownCodeBlock: View {
    @Environment(\.messageSearchHighlight) private var searchHighlight
    let content: String

    var body: some View {
        // No `.textSelection(.enabled)` — see the note in MarkdownMessageView.body.
        Text(SearchMatchHighlightStyle.marking(content, with: searchHighlight))
            .font(.system(.callout, design: .monospaced))
            .foregroundStyle(MarkdownCodeBlockPalette.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(
                MarkdownCodeBlockPalette.fill,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct MarkdownListView: View {
    @Environment(\.messageBubblePolarity) private var bubblePolarity
    let items: [MarkdownDisplayListItem]
    let layoutID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(item.marker)
                        .frame(minWidth: 16, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.blocks) { block in
                            MarkdownBlockView(
                                block: block.block, layoutID: "\(layoutID).l\(item.id).\(block.id)")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func marker(_ marker: MarkdownDisplayListMarker) -> some View {
        switch marker {
        case .checkbox(let checked):
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(
                    checked ? WNColor.intentionSuccessContent : MarkdownSecondaryContent.color(on: bubblePolarity)
                )
        case .text(let text):
            Text(text).foregroundStyle(MarkdownSecondaryContent.color(on: bubblePolarity))
        }
    }
}

private struct MarkdownTableView: View {
    let header: [MarkdownDisplayTableCell]
    let rows: [MarkdownDisplayTableRow]
    let layoutID: String

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                ForEach(header) { cell in
                    MarkdownInlineText(text: cell.text, layoutID: "\(layoutID).h\(cell.id)")
                        .font(MessageTypography.bodySemibold)
                }
            }
            Divider()
            ForEach(rows) { row in
                GridRow {
                    ForEach(row.cells) { cell in
                        MarkdownInlineText(text: cell.text, layoutID: "\(layoutID).r\(row.id).\(cell.id)")
                    }
                }
            }
        }
        .padding(8)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(WNColor.borderTertiary, lineWidth: 1)
        }
    }
}

#Preview {
    let now = Int64(Date().timeIntervalSince1970)
    let document = MarkdownDocumentFfi(
        blocks: [
            .paragraph(inlines: [
                .text(content: "Standup moved to "),
                .timestamp(unixSeconds: now + 5_400, style: .shortTime),
                .text(content: ", "),
                .timestamp(unixSeconds: now + 5_400, style: .relative),
            ])
        ],
        truncated: false,
        blankLinesBefore: Data([0])
    )
    MarkdownMessageView(
        message: MessageItem(
            id: "preview", senderName: "Avery", body: "", contentMarkdown: document, sentAt: Date(),
            isOutgoing: false)
    )
    .padding()
    .frame(width: 360)
}

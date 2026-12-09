import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The search the message below is the current match of. Set by the transcript on that one
    /// row only, so every other bubble renders its text untouched.
    @Entry var messageSearchHighlight: MessageSearchHighlight? = nil
}

/// How a search hit is marked in a bubble of the conversation being searched and in a chat row's
/// matching message: a native macOS find-highlight fill behind the matched words only, never a
/// wash over the whole row or blanket transcript dimming (F07, #1043). The sidebar search's
/// Messages section marks its matches in bold instead (M-26).
///
/// Only colors change, never the font, so marking a bubble cannot move a line break and the
/// transcript row keeps the height it was measured at.
nonisolated enum SearchMatchHighlightStyle {
    static let nsBackground = WNNSColor.searchHighlightBackground
    static let nsContent = WNNSColor.searchHighlightContent
    static let background = Color(nsColor: nsBackground)
    static let content = Color(nsColor: nsContent)

    /// `text` with every match of `highlight` marked.
    static func marking(_ text: AttributedString, with highlight: MessageSearchHighlight?) -> AttributedString {
        guard let highlight else { return text }
        let ranges = highlight.ranges(in: text)
        guard !ranges.isEmpty else { return text }
        var marked = text
        for range in ranges {
            mark(&marked, range: range)
        }
        return marked
    }

    /// A plain string with every match of `highlight` marked.
    static func marking(_ text: String, with highlight: MessageSearchHighlight?) -> AttributedString {
        marking(AttributedString(text), with: highlight)
    }

    /// A result snippet whose matched run is marked; the run around it is left to the caller's style.
    static func text(_ snippet: GlobalMessageSearchSnippet) -> Text {
        var match = AttributedString(snippet.match)
        mark(&match, range: match.startIndex..<match.endIndex)
        return Text(snippet.leading) + Text(match) + Text(snippet.trailing)
    }

    /// The sidebar's mark (M-26): the match in bold primary text on no fill, the rest in
    /// the regular weight so the match stands out. Monochrome, unlike the transcript's find fill.
    static func sidebarMarking(_ text: String, with highlight: MessageSearchHighlight?, font: Font) -> AttributedString
    {
        var marked = AttributedString(text)
        guard let highlight else { return marked }
        let ranges = highlight.ranges(in: marked)
        guard !ranges.isEmpty else { return marked }
        marked.font = font
        for range in ranges {
            marked[range].font = font.bold()
            marked[range].foregroundColor = .primary
        }
        return marked
    }

    /// A result snippet in the sidebar: its matched run bold and primary, the rest left to the caller.
    static func sidebarText(_ snippet: GlobalMessageSearchSnippet) -> Text {
        var match = AttributedString(snippet.match)
        match.inlinePresentationIntent = .stronglyEmphasized
        match.foregroundColor = .primary
        return Text(snippet.leading) + Text(match) + Text(snippet.trailing)
    }

    /// A result snippet in a sidebar result bubble: its matched run bold, with no colour of its
    /// own, so the whole snippet takes the bubble's content colour (sent or received).
    static func boldMatchText(_ snippet: GlobalMessageSearchSnippet) -> Text {
        var match = AttributedString(snippet.match)
        match.inlinePresentationIntent = .stronglyEmphasized
        return Text(snippet.leading) + Text(match) + Text(snippet.trailing)
    }

    private static func mark(_ text: inout AttributedString, range: Range<AttributedString.Index>) {
        guard !range.isEmpty else { return }
        text[range].backgroundColor = background
        text[range].foregroundColor = content
    }
}

#Preview("Search match highlighter") {
    VStack(alignment: .leading, spacing: 16) {
        Text(
            SearchMatchHighlightStyle.marking(
                "Lunch at noon? Lunch is on me.", with: MessageSearchHighlight(query: "lunch"))
        )
        .font(MessageTypography.body)
        .foregroundStyle(MessageBubblePolarity.received.content)
        .padding(12)
        .background(MessageBubblePolarity.received.fill, in: .rect(cornerRadius: 14))
        Text(
            SearchMatchHighlightStyle.marking(
                "Lunch at noon? Lunch is on me.", with: MessageSearchHighlight(query: "lunch"))
        )
        .font(MessageTypography.body)
        .foregroundStyle(MessageBubblePolarity.sent.content)
        .padding(12)
        .background(MessageBubblePolarity.sent.fill, in: .rect(cornerRadius: 14))
        SearchMatchHighlightStyle.text(
            GlobalMessageSearchSnippet(leading: "Lunch at ", match: "noon", trailing: " tomorrow?")
        )
        .font(.callout)
        .foregroundStyle(.secondary)
    }
    .padding(24)
}

extension GlobalMessageSearchSnippet {
    /// The same snippet for display, its elided leading context starting at a whole word: "…e near the
    /// stone steps" becomes "…near the stone steps". Unelided context is left as it is, including a
    /// message that itself starts with "…": only text the snippet cut is trimmed.
    nonisolated func trimmedToWords() -> GlobalMessageSearchSnippet {
        guard omitsLeadingText else { return self }
        // The engine may elide with "…" or with ASCII "..."; either becomes one "…".
        let context: Substring
        if leading.hasPrefix("…") {
            context = leading.dropFirst()
        } else if leading.hasPrefix("...") {
            context = leading.dropFirst(3)
        } else {
            return self
        }
        // A lead that is one partial word keeps its fragment rather than vanishing.
        let fragment = GlobalMessageSearchSnippet(
            leading: "…" + context, match: match, trailing: trailing, omitsLeadingText: true)
        guard let space = context.firstIndex(where: \.isWhitespace) else { return fragment }
        let rest = context[context.index(after: space)...]
        guard !rest.isEmpty else { return fragment }
        return GlobalMessageSearchSnippet(
            leading: "…" + rest, match: match, trailing: trailing, omitsLeadingText: true)
    }
}

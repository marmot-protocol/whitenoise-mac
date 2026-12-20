import Foundation

/// What a received message gives the translator: the words its bubble shows, as plain text.
///
/// The translation is drawn as plain text, so Markdown goes in already rendered: emphasis and code
/// markers are gone, a link keeps its label and loses its URL, and a mention is the name the bubble
/// shows. Code and math blocks stay out; translating them would only break them.
nonisolated enum MessageTranslationText {
    /// The text to translate, or nil when the message has no words of its own: a GIF, a single
    /// emoji, or a body that is only links, mentions and symbols.
    static func translatable(_ message: MessageItem) -> String? {
        guard message.remoteGiphyMedia == nil, message.singleEmoji == nil else { return nil }
        if let document = message.contentMarkdown {
            var collector = Collector()
            collector.collect(document.blocks)
            let text = collector.paragraphs.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return collector.hasWords && !text.isEmpty ? text : nil
        }
        let text = message.trimmedBody
        return hasWords(text) ? text : nil
    }

    /// Whether `text` has a letter outside its URL and `nostr:` tokens.
    fileprivate static func hasWords(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { token in
            !isLinkToken(token) && token.contains { $0.isLetter }
        }
    }

    private nonisolated struct Collector {
        var paragraphs: [String] = []
        /// Whether any text outside a link or mention has a letter in it.
        var hasWords = false

        mutating func collect(_ nodes: [MarkdownDisplayBlockNode]) {
            for node in nodes {
                switch node.block {
                case .paragraph(let text), .heading(_, let text):
                    append(text)
                case .blockQuote(let blocks):
                    collect(blocks)
                case .details(let summary, _, let blocks):
                    append(summary)
                    collect(blocks)
                case .list(let items):
                    for item in items { collect(item.blocks) }
                case .table(let header, let rows):
                    for cells in [header] + rows.map(\.cells) {
                        var line = AttributedString()
                        for (index, cell) in cells.enumerated() {
                            if index > 0 { line.append(AttributedString("\t")) }
                            line.append(cell.text)
                        }
                        append(line)
                    }
                case .codeBlock, .mathBlock, .thematicBreak:
                    continue
                }
            }
        }

        private mutating func append(_ text: AttributedString) {
            let plain = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { return }
            paragraphs.append(plain)
            guard !hasWords else { return }
            for run in text.runs where run.link == nil {
                if MessageTranslationText.hasWords(String(text[run.range].characters)) {
                    hasWords = true
                    return
                }
            }
        }
    }

    /// A URL or Nostr reference written out, which a link the core left inert still is.
    private static func isLinkToken(_ token: Substring) -> Bool {
        let lowered = token.lowercased()
        return lowered.contains("://") || lowered.hasPrefix("nostr:") || lowered.hasPrefix("www.")
    }
}

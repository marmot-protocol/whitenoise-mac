import Foundation
import MarmotKit

/// Flattens the core's Markdown AST to one line of plain text for the chat-list preview: syntax
/// dropped, text kept, links reduced to their labels, mentions named the way the bubble names
/// them. iOS does the same in `MarkdownPlainText.flatten`, so `**bold**` reads as "bold" in the
/// row on both clients rather than as the raw asterisks.
///
/// Inline runs are joined exactly as the bubble joins them (`foo**bar**` is "foobar", not
/// "foo bar"); line breaks and block boundaries become a single space, since a preview is one
/// line.
///
/// `nonisolated` because it runs inside the chat-list mapping, which is off the main actor.
nonisolated enum MarkdownPlainText {
    /// A preview shows a fraction of this; the caps only bound the work on a hostile document.
    /// The depth matches `MarkdownDisplayDocument.maxDepth`, the bubble's own recursion guard.
    static let maxCharacters = 1_000
    static let maxNodes = 2_000
    static let maxDepth = 32

    /// The document as one line, or nil when it has no blocks or flattens to whitespace — the
    /// caller then falls back to the message's plaintext.
    static func flatten(
        _ document: MarkdownDocumentFfi,
        mentionNames: MarkdownMentionNames = [:]
    ) -> String? {
        guard !document.blocks.isEmpty else { return nil }
        var state = State(mentionNames: mentionNames)
        appendBlocks(document.blocks, to: &state, remainingDepth: maxDepth)
        let line = state.text
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(maxCharacters))
    }

    private struct State {
        let mentionNames: MarkdownMentionNames
        var text = ""
        var nodes = 0

        var exhausted: Bool {
            nodes >= MarkdownPlainText.maxNodes || text.count >= MarkdownPlainText.maxCharacters
        }

        mutating func consumeNode() -> Bool {
            guard !exhausted else { return false }
            nodes += 1
            return true
        }

        mutating func append(_ piece: String) {
            guard !exhausted, !piece.isEmpty else { return }
            // Bounded before stripping so one enormous run cannot be copied whole.
            let remaining = MarkdownPlainText.maxCharacters - text.count
            text += PeerDisplayText.strippingBidiControls(String(piece.prefix(remaining)))
        }

        /// A boundary the bubble draws as a new line or a new block.
        mutating func appendBreak() {
            guard !text.isEmpty else { return }
            text += " "
        }
    }

    private static func appendBlocks(_ blocks: [MarkdownBlockFfi], to state: inout State, remainingDepth: Int) {
        guard remainingDepth > 0 else { return }
        for block in blocks {
            guard state.consumeNode() else { return }
            state.appendBreak()
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                appendInlines(inlines, to: &state, remainingDepth: remainingDepth)
            case .codeBlock(_, _, let content), .mathBlock(let content):
                state.append(content)
            case .blockQuote(let nested, _):
                appendBlocks(nested, to: &state, remainingDepth: remainingDepth - 1)
            case .listBlock(_, _, let items):
                for item in items {
                    guard state.consumeNode() else { return }
                    appendBlocks(item.blocks, to: &state, remainingDepth: remainingDepth - 1)
                }
            case .table(_, let header, let rows):
                for row in [header] + rows {
                    for cell in row {
                        guard state.consumeNode() else { return }
                        state.appendBreak()
                        appendInlines(cell.inlines, to: &state, remainingDepth: remainingDepth)
                    }
                }
            case .details(let summary, _, let body, _):
                appendInlines(summary, to: &state, remainingDepth: remainingDepth)
                appendBlocks(body, to: &state, remainingDepth: remainingDepth - 1)
            case .thematicBreak:
                break
            @unknown default:
                break
            }
        }
    }

    private static func appendInlines(_ inlines: [MarkdownInlineFfi], to state: inout State, remainingDepth: Int) {
        guard remainingDepth > 0 else { return }
        for inline in inlines {
            guard state.consumeNode() else { return }
            switch inline {
            case .text(let content), .code(let content), .math(let content):
                state.append(content)
            case .softBreak, .hardBreak:
                state.appendBreak()
            case .emph(let children), .strong(let children), .strikethrough(let children):
                appendInlines(children, to: &state, remainingDepth: remainingDepth - 1)
            case .link(_, _, let children, _, _):
                appendInlines(children, to: &state, remainingDepth: remainingDepth - 1)
            case .image(_, let title, let alt, _):
                if alt.isEmpty {
                    state.append(title ?? "")
                } else {
                    appendInlines(alt, to: &state, remainingDepth: remainingDepth - 1)
                }
            case .autolink(let url, _, _, _):
                state.append(url)
            case .nostrMention(let entity), .nostrUri(let entity):
                state.append(label(for: entity, mentionNames: state.mentionNames))
            case .timestamp(let unixSeconds, let style):
                // The row is not re-formatted while it is visible; it reads as of projection time.
                state.append(MarkdownTimestampFormatter.text(unixSeconds: unixSeconds, style: style))
            @unknown default:
                break
            }
        }
    }

    /// The same text the bubble draws for a Nostr entity (`MarkdownDisplayDocument.nostrEntity`).
    private static func label(for entity: MarkdownNostrEntityFfi, mentionNames: MarkdownMentionNames) -> String {
        switch entity.hrp {
        case .npub, .nprofile:
            return MarkdownMentionText.label(forBech32: entity.bech32, name: mentionNames[entity.bech32])
        default:
            return MarkdownMentionText.shortBech32(entity.bech32)
        }
    }
}

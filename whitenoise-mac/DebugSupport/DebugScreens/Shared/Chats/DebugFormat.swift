// coverage:ignore-file
//
//  DebugFormat.swift
//
//  Short names for MarmotKit's formatted text, so a made-up message can be written on one line:
//
//      .formatted(.lines("Meet at ", .bold("nine"), "."), .bullets(["Rope"], ["Coffee"]))
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension MarkdownInlineFfi: @retroactive ExpressibleByStringLiteral {
        public init(stringLiteral value: String) { self = .text(content: value) }
    }

    nonisolated extension MarkdownInlineFfi {
        static func bold(_ text: MarkdownInlineFfi...) -> Self { .strong(children: text) }
        static func italic(_ text: MarkdownInlineFfi...) -> Self { .emph(children: text) }
        static func struck(_ text: MarkdownInlineFfi...) -> Self { .strikethrough(children: text) }

        /// A web address, or a label that leads to one.
        static func web(_ url: String, label: String? = nil, asking: [MarkdownLinkConfirmationReasonFfi] = []) -> Self {
            let host = URL(string: url)?.host() ?? ""
            let verdict = MarkdownLinkVerdictFfi.external(
                url: url, displayHost: MarkdownLinkDisplayHostFfi(ascii: host, unicode: host),
                confirmationReasons: asking + (label == nil ? [] : [.labelNotUrl]))
            guard let label else {
                return .autolink(url: url, kind: .uri, classification: .web, verdict: verdict)
            }
            return .link(
                dest: url, title: nil, children: [.text(content: label)], classification: .web, verdict: verdict)
        }

        /// A mention. Name the same person in the message's `mentioning(…)`.
        static func mention(_ person: DebugChats.Person, me: String = DebugFixtures.accountIdHex) -> Self {
            .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub(person == .me ? me : person.id)))
        }

        /// The address the made-up runtime gives an account.
        static func npub(_ id: String) -> String { "npub1\(id.prefix(12))" }
    }

    nonisolated extension MarkdownBlockFfi {
        static func lines(_ text: MarkdownInlineFfi...) -> Self { .paragraph(inlines: text) }
        static func title(_ text: String, level: UInt8 = 2) -> Self {
            .heading(level: level, inlines: [.text(content: text)])
        }
        static func code(_ content: String, language: String = "") -> Self {
            .codeBlock(kind: .fenced, info: language, content: content)
        }
        static func quote(_ blocks: MarkdownBlockFfi...) -> Self {
            .blockQuote(blocks: blocks, blankLinesBefore: Data(repeating: 0, count: blocks.count))
        }
        static func bullets(_ items: [MarkdownInlineFfi]...) -> Self {
            .listBlock(kind: .bullet(marker: "-"), tight: true, items: items.map { item($0) })
        }
        static func steps(from start: UInt32 = 1, _ items: [MarkdownInlineFfi]...) -> Self {
            .listBlock(kind: .ordered(start: start, delimiter: "."), tight: true, items: items.map { item($0) })
        }
        static func tasks(_ items: (String, Bool)...) -> Self {
            .listBlock(
                kind: .bullet(marker: "-"), tight: true,
                items: items.map { item([.text(content: $0.0)], checked: $0.1) })
        }
        static func table(_ header: [String], _ rows: [[String]], _ alignments: [MarkdownAlignmentFfi]? = nil) -> Self {
            func cell(_ text: String) -> MarkdownTableCellFfi { MarkdownTableCellFfi(inlines: [.text(content: text)]) }
            return .table(
                alignments: alignments ?? header.map { _ in .none }, header: header.map(cell),
                rows: rows.map { $0.map(cell) })
        }

        private static func item(_ text: [MarkdownInlineFfi], checked: Bool? = nil) -> MarkdownListItemFfi {
            MarkdownListItemFfi(blocks: [.paragraph(inlines: text)], checked: checked, blankLinesBefore: Data([0]))
        }
    }
#endif

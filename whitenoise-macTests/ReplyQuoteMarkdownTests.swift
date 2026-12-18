//
//  ReplyQuoteMarkdownTests.swift
//  whitenoise-macTests
//
//  A reply quote reads the core's Markdown parse of the quoted message, as the chat-list row
//  does, so it says what the quoted bubble says without the syntax.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

struct ReplyQuoteMarkdownTests {
    private static let quotedId = String(repeating: "a", count: 64)
    private static let replyId = String(repeating: "b", count: 64)

    /// The reported bug: the quote showed `**bold** move` with its asterisks.
    @Test func boldTextInAQuoteLosesItsAsterisks() throws {
        let preview = Self.preview(
            plaintext: "**bold** move",
            tokens: [.paragraph(inlines: [.strong(children: [.text(content: "bold")]), .text(content: " move")])]
        )

        #expect(try Self.quote(preview) == "bold move")
    }

    /// No parse to read (an older row): the quote keeps the plaintext.
    @Test func aQuoteWithoutAParseKeepsItsPlaintext() throws {
        let preview = Self.preview(plaintext: "**bold** move", tokens: [])

        #expect(try Self.quote(preview) == "**bold** move")
    }

    /// A deleted quote keeps the deletion copy, whatever parse the preview still carries.
    @Test func aDeletedQuoteKeepsTheDeletionCopy() throws {
        let preview = Self.preview(
            plaintext: "**bold** move",
            tokens: [.paragraph(inlines: [.strong(children: [.text(content: "bold")]), .text(content: " move")])],
            deleted: true
        )

        #expect(try Self.quote(preview) == L10n.string("This message was deleted"))
    }

    /// A mention in the quote reads as the name the caller knows, not as the canonical token.
    @Test func aMentionInAQuoteReadsAsItsName() throws {
        let npub = "npub1" + String(repeating: "q", count: 58)
        let preview = Self.preview(
            plaintext: "hi nostr:\(npub)",
            tokens: [
                .paragraph(inlines: [
                    .text(content: "hi "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub)),
                ])
            ]
        )

        #expect(try Self.quote(preview, mentionNames: [npub: "Carol"]) == "hi @Carol")
    }

    // MARK: - Helpers

    private static func preview(
        plaintext: String,
        tokens: [MarkdownBlockFfi],
        deleted: Bool = false
    ) -> TimelineReplyPreviewFfi {
        TimelineReplyPreviewFfi(
            messageIdHex: quotedId, sender: "alice", plaintext: plaintext,
            contentTokens: MarkdownDocumentFfi(blocks: tokens, truncated: false), kind: 9,
            mediaJson: nil, media: [], deleted: deleted, invalidationStatus: nil)
    }

    private static func quote(
        _ preview: TimelineReplyPreviewFfi,
        mentionNames: MarkdownMentionNames = [:]
    ) throws -> String? {
        let reply = timelineMessage(
            id: replyId, groupIdHex: "group", sender: "bob", plaintext: "Agreed",
            recordedAt: 2, replyToMessageIdHex: quotedId, replyPreview: preview)
        let item = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [reply], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: "self",
                mentionNames: mentionNames
            ).first)
        return item.replyContext?.body
    }
}

//
//  ChatListMarkdownPreviewTests.swift
//  whitenoise-macTests
//
//  The chat-list row reads the core's Markdown parse of the last message, so its line says what
//  the bubble says, without the syntax.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

struct ChatListMarkdownPreviewTests {
    private let peer = String(repeating: "a", count: 64)
    private let me = String(repeating: "b", count: 64)

    /// The reported bug: `**bold**` showed its asterisks in the row.
    @Test func boldTextLosesItsAsterisks() {
        let chat = chat(
            plaintext: "**bold** move",
            tokens: [.paragraph(inlines: [.strong(children: [.text(content: "bold")]), .text(content: " move")])],
            sender: me
        )

        #expect(chat.preview == String(format: L10n.string("You: %@"), "bold move"))
    }

    /// Inline runs join as the bubble joins them: no space is invented between `a` and `**b**`.
    @Test func adjacentInlineRunsJoinWithoutASpace() {
        let text = MarkdownPlainText.flatten(
            document([
                .paragraph(inlines: [
                    .text(content: "un"),
                    .emph(children: [.text(content: "believ")]),
                    .code(content: "able"),
                ])
            ])
        )

        #expect(text == "unbelievable")
    }

    /// A link reads as its label, line breaks and block boundaries as one space, and a
    /// thematic break as nothing.
    @Test func linksBreaksAndBlocksFlattenToOneLine() {
        let text = MarkdownPlainText.flatten(
            document([
                .heading(level: 1, inlines: [.text(content: "Plan")]),
                .paragraph(inlines: [
                    .link(
                        dest: "https://example.com",
                        title: nil,
                        children: [.text(content: "the doc")],
                        classification: .web,
                        verdict: .external(
                            url: "https://example.com/",
                            displayHost: MarkdownLinkDisplayHostFfi(ascii: "example.com", unicode: "example.com"),
                            confirmationReasons: [.labelNotUrl]
                        )
                    ),
                    .softBreak,
                    .text(content: "next line"),
                ]),
                .thematicBreak,
                .listBlock(
                    kind: .bullet(marker: "-"),
                    tight: true,
                    items: [
                        MarkdownListItemFfi(blocks: [.paragraph(inlines: [.text(content: "one")])], checked: nil),
                        MarkdownListItemFfi(blocks: [.paragraph(inlines: [.text(content: "two")])], checked: nil),
                    ]
                ),
            ])
        )

        #expect(text == "Plan the doc next line one two")
    }

    /// A mention token reads as the name the bubble gives it, and an unknown one as the short
    /// bech32 the bubble shows.
    @Test func mentionsReadAsTheBubbleNamesThem() {
        let known = "npub1" + String(repeating: "q", count: 58)
        let unknown = "npub1" + String(repeating: "z", count: 58)
        let text = MarkdownPlainText.flatten(
            document([
                .paragraph(inlines: [
                    .text(content: "hi "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: known)),
                    .text(content: " and "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: unknown)),
                ])
            ]),
            mentionNames: [known: "Alice"]
        )

        #expect(text == "hi @Alice and @\(MarkdownMentionText.shortBech32(unknown))")
    }

    /// A row with no parse keeps its plaintext, as it did before.
    @Test func aRowWithoutTokensKeepsItsPlaintext() {
        let chat = chat(plaintext: "**raw**", tokens: [], sender: me)

        #expect(chat.preview == String(format: L10n.string("You: %@"), "**raw**"))
    }

    /// Text that is all syntax flattens to nothing, so the row falls back to the plaintext rather
    /// than going blank.
    @Test func allSyntaxFallsBackToThePlaintext() {
        #expect(MarkdownPlainText.flatten(document([.thematicBreak])) == nil)

        let chat = chat(plaintext: "---", tokens: [.thematicBreak], sender: me)
        #expect(chat.preview == String(format: L10n.string("You: %@"), "---"))
    }

    /// A captioned photo keeps its glyph beside the flattened caption.
    @Test func aCaptionedAttachmentKeepsItsGlyph() {
        let chat = chat(
            plaintext: "*look*",
            tokens: [.paragraph(inlines: [.emph(children: [.text(content: "look")])])],
            sender: me,
            attachmentKind: .photo,
            attachmentCount: 1
        )

        #expect(chat.preview == String(format: L10n.string("You: %@"), "look"))
        #expect(chat.previewAttachmentKind != nil)
    }

    /// A peer's flattened line is what the attribution carries, so a rename relabels the
    /// formatted-free body rather than the raw one.
    @Test func attributionCarriesTheFlattenedBody() {
        let chat = chat(
            plaintext: "~~old~~ new",
            tokens: [
                .paragraph(inlines: [.strikethrough(children: [.text(content: "old")]), .text(content: " new")])
            ],
            sender: peer
        )

        #expect(chat.previewAttribution?.body == "old new")
    }

    // MARK: - Helpers

    private func document(_ blocks: [MarkdownBlockFfi]) -> MarkdownDocumentFfi {
        MarkdownDocumentFfi(blocks: blocks, truncated: false)
    }

    private func chat(
        plaintext: String,
        tokens: [MarkdownBlockFfi],
        sender: String,
        attachmentKind: ChatListAttachmentKindFfi? = nil,
        attachmentCount: UInt32 = 0
    ) -> ChatItem {
        let row = ChatListRowFfi(
            groupIdHex: "group",
            archived: false,
            pendingConfirmation: false,
            title: "Planning",
            groupName: "Planning",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                groupSystem: nil,
                messageIdHex: "message",
                sender: sender,
                senderDisplayName: "Alice",
                plaintext: plaintext,
                contentTokens: document(tokens),
                kind: 9,
                sticker: nil,
                timelineAt: 1_700_000_000,
                retentionSeconds: nil,
                retentionExpiresAt: nil,
                deleted: false,
                deletionSource: .unknown,
                attachmentKind: attachmentKind,
                attachmentCount: attachmentCount,
                deliveryState: .notApplicable
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_000,
            selfMembership: .member,
            conversationKind: .group
        )
        return ChatItem(row: row, activeAccountIdHex: me)
    }
}

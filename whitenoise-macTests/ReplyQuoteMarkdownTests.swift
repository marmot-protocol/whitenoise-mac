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

    /// A parse that is all syntax flattens to no text, so the quote keeps the plaintext rather
    /// than going blank. Unlike the empty parse above, this one has blocks: a fallback that only
    /// checked for an empty parse would pass that test and blank this quote.
    @Test func aQuoteThatIsAllSyntaxKeepsItsPlaintext() throws {
        let preview = Self.preview(plaintext: "---", tokens: [.thematicBreak])

        #expect(try Self.quote(preview) == "---")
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

    /// A quote with no parse still names its canonical mentions, as the chat-list fallback does,
    /// instead of showing the raw npub.
    @Test func aMentionInAQuoteWithoutAParseReadsAsItsName() throws {
        let npub = "npub1" + String(repeating: "q", count: 58)
        let preview = Self.preview(plaintext: "hi @\(npub)", tokens: [])

        #expect(try Self.quote(preview, mentionNames: [npub: "Carol"]) == "hi @Carol")
    }

    /// A GIF envelope keeps its GIF label even when the core parsed its text, rather than quoting
    /// the envelope's URL and attribution line.
    @Test func aGIFQuoteKeepsItsLabelWhateverItsParse() throws {
        let gif = RemoteGiphyMedia(
            url: URL(string: "https://media1.giphy.com/media/abc123/giphy.gif")!, width: 2, height: 1,
            attribution: "Creator")
        let preview = Self.preview(
            plaintext: gif.wireText,
            tokens: [.paragraph(inlines: [.text(content: "https://media1.giphy.com/media/abc123/giphy.gif")])]
        )

        #expect(try Self.quote(preview) == L10n.string("GIF via GIPHY"))
    }

    /// A captioned image quotes its flattened caption; a caption-less one keeps its media label.
    @Test func aMediaQuoteFlattensItsCaptionOrKeepsItsLabel() throws {
        let image = mediaAttachmentReference(mediaType: "image/png", fileName: "look.png")
        let captioned = Self.preview(
            plaintext: "**look**",
            tokens: [.paragraph(inlines: [.strong(children: [.text(content: "look")])])],
            media: [image]
        )
        let captionless = Self.preview(plaintext: "", tokens: [], media: [image])

        #expect(try Self.quote(captioned) == "look")
        #expect(try Self.quote(captionless) == L10n.string("Photo"))
    }

    /// The composer's "Replying to" card reads the same words the sent quote will, so the quote
    /// does not change from `**bold** move` to `bold move` when the reply lands.
    @MainActor
    @Test func replyingToABoldMessageQuotesItWithoutTheAsterisks() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil)
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        state.startReply(to: try Self.boldMessage())

        #expect(state.replyDraftContext?.body == "bold move")
    }

    /// An edit's new parse is what the next quote reads.
    @Test func anEditedMessageQuotesItsNewText() throws {
        let edited = try Self.boldMessage().applyingEdit(
            plaintext: "*calm* move",
            contentTokens: MarkdownDocumentFfi(
                blocks: [.paragraph(inlines: [.emph(children: [.text(content: "calm")]), .text(content: " move")])],
                truncated: false)
        )

        #expect(edited.replyPreviewText == "calm move")
    }

    /// A nickname set while the quote is on screen renames the mention in the quote too, not only
    /// in the bubbles; renaming someone the quote does not mention leaves the row alone.
    @MainActor
    @Test func aNicknameRenamesTheMentionInAQuote() throws {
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
        let store = MessageTimelineStore.loaded(with: [try Self.reply(quoting: preview, mentionNames: [npub: "Carol"])])
        #expect(store.lookup[Self.replyId]?.replyContext?.body == "hi @Carol")

        #expect(!store.relabelMention(bech32: "npub1" + String(repeating: "z", count: 58), name: "Dave"))
        #expect(store.relabelMention(bech32: npub, name: "Caz"))
        #expect(store.lookup[Self.replyId]?.replyContext?.body == "hi @Caz")
        #expect(store.displayItems.first?.message.replyContext?.body == "hi @Caz")
    }

    // MARK: - Helpers

    /// The quoted message itself, as the timeline maps it: `**bold** move` with its parse.
    private static func boldMessage() throws -> MessageItem {
        let record = timelineMessage(
            id: quotedId, groupIdHex: "group", sender: "alice", plaintext: "**bold** move", recordedAt: 1,
            contentTokens: MarkdownDocumentFfi(
                blocks: [.paragraph(inlines: [.strong(children: [.text(content: "bold")]), .text(content: " move")])],
                truncated: false))
        return try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: "self"
            ).first)
    }

    private static func preview(
        plaintext: String,
        tokens: [MarkdownBlockFfi],
        media: [MediaAttachmentReferenceFfi] = [],
        deleted: Bool = false
    ) -> TimelineReplyPreviewFfi {
        TimelineReplyPreviewFfi(
            messageIdHex: quotedId, sender: "alice", plaintext: plaintext,
            contentTokens: MarkdownDocumentFfi(blocks: tokens, truncated: false), kind: 9,
            mediaJson: nil, media: media, deleted: deleted, invalidationStatus: nil)
    }

    private static func quote(
        _ preview: TimelineReplyPreviewFfi,
        mentionNames: MarkdownMentionNames = [:]
    ) throws -> String? {
        try reply(quoting: preview, mentionNames: mentionNames).replyContext?.body
    }

    private static func reply(
        quoting preview: TimelineReplyPreviewFfi,
        mentionNames: MarkdownMentionNames
    ) throws -> MessageItem {
        let reply = timelineMessage(
            id: replyId, groupIdHex: "group", sender: "bob", plaintext: "Agreed",
            recordedAt: 2, replyToMessageIdHex: quotedId, replyPreview: preview)
        return try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [reply], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: "self",
                mentionNames: mentionNames
            ).first)
    }
}

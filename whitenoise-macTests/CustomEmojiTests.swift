import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// NIP-30 custom emoji: `["emoji", shortcode, url]` tags whose URL is the locator of one of the
/// event's own attachments (MarmotKit 0.12.0).
struct CustomEmojiTests {
    // MARK: - Tags and text

    @Test func parsesWellFormedEmojiTagsOnlyOncePerShortcode() {
        let tags = CustomEmojiTag.parse([
            MessageTagFfi(values: ["emoji", "party", "https://blob.example/party.png"]),
            MessageTagFfi(values: ["emoji", "party", "https://blob.example/other.png"]),
            MessageTagFfi(values: ["emoji", "bad code", "https://blob.example/bad.png"]),
            MessageTagFfi(values: ["emoji", "missing_url"]),
            MessageTagFfi(values: ["emoji", "no-url", ""]),
            MessageTagFfi(values: ["imeta", "locator blossom https://blob.example/party.png"]),
            MessageTagFfi(values: ["emoji", "thumbs_up-2", "https://blob.example/up.png"]),
        ])

        #expect(
            tags == [
                CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png"),
                CustomEmojiTag(shortcode: "thumbs_up-2", url: "https://blob.example/up.png"),
            ])
    }

    @Test func segmentsSplitOnlyKnownShortcodes() {
        let segments = CustomEmojiText.segments(in: "hi :party: and :nope: :party:!", shortcodes: ["party"])

        #expect(
            segments == [
                .text("hi "), .emoji("party"), .text(" and :nope: "), .emoji("party"), .text("!"),
            ])
    }

    @Test func aClosingColonCanOpenTheNextToken() {
        #expect(
            CustomEmojiText.segments(in: "a:b c:party:", shortcodes: ["party"]) == [
                .text("a:b c"), .emoji("party"),
            ])
        #expect(CustomEmojiText.segments(in: ":a:b:", shortcodes: ["a", "b"]) == [.emoji("a"), .text("b:")])
        #expect(CustomEmojiText.shortcodes(in: "time 10:30:45 :ok:") == ["30", "ok"])
    }

    @Test func soleEmojiIsOneResolvableShortcodeAndNothingElse() {
        #expect(CustomEmojiText.soleEmoji(in: "  :party:\n", shortcodes: ["party"]) == "party")
        #expect(CustomEmojiText.soleEmoji(in: ":party::party:", shortcodes: ["party"]) == nil)
        #expect(CustomEmojiText.soleEmoji(in: ":party: yay", shortcodes: ["party"]) == nil)
        #expect(CustomEmojiText.soleEmoji(in: ":party:", shortcodes: []) == nil)
    }

    @MainActor
    @Test func aLoneCustomEmojiDrawsAtStickerSizeFromAnImageDecodedForIt() {
        #expect(CustomEmojiSticker.height == 112)
        #expect(CustomEmojiImageStore.maxPixelSize >= CustomEmojiSticker.height * 2)
        // A wide image keeps its aspect, up to three emoji widths.
        let wide = NSImage(size: NSSize(width: 400, height: 100))
        #expect(CustomEmojiSticker.width(for: wide) == CustomEmojiSticker.height * 3)
        #expect(CustomEmojiSticker.width(for: nil) == CustomEmojiSticker.height)
    }

    @Test func builtinBytesScaleAsPixelArtUnderAnyShortcode() throws {
        let marmot = try #require(CustomEmojiBuiltins.builtin("marmot"))
        let classic = try #require(CustomEmojiBuiltins.builtin("marmot_classic"))
        #expect(CustomEmojiBuiltins.isBuiltinArtwork(plaintextSha256: marmot.plaintextSha256))
        #expect(CustomEmojiBuiltins.isBuiltinArtwork(plaintextSha256: classic.plaintextSha256.uppercased()))
        #expect(!CustomEmojiBuiltins.isBuiltinArtwork(plaintextSha256: String(repeating: "a", count: 64)))
    }

    @Test func aLoneCustomEmojiReadsAsItsBuiltinNameOrItsShortcode() {
        let english = Locale(identifier: "en")
        #expect(CustomEmojiBuiltins.spokenName(for: "marmot", locale: english) == "Marmot")
        #expect(CustomEmojiBuiltins.spokenName(for: "party", locale: english) == ":party:")
    }

    @Test func reactionShortcodeRequiresTheWholeContent() {
        #expect(CustomEmojiText.reactionShortcode(":party:") == "party")
        #expect(CustomEmojiText.reactionShortcode("👍") == nil)
        #expect(CustomEmojiText.reactionShortcode("::") == nil)
        #expect(CustomEmojiText.reactionShortcode(":two words:") == nil)
    }

    // MARK: - Messages

    @Test func emojiResolvesOnlyToAnImageAttachmentWhoseLocatorMatches() {
        let party = Self.attachment("party.png")
        let unused = Self.attachment("unused.png")
        let file = Self.attachment("doc.pdf", mediaType: "application/pdf")
        let tags = [
            CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png"),
            CustomEmojiTag(shortcode: "unused", url: "https://blob.example/unused.png"),
            CustomEmojiTag(shortcode: "doc", url: "https://blob.example/doc.pdf"),
            CustomEmojiTag(shortcode: "remote", url: "https://elsewhere.example/remote.png"),
        ]

        let resolved = CustomEmojiTag.resolve(
            tags, attachments: [party, unused, file], text: ":party: :doc: :remote: and that's it")

        #expect(resolved == ["party": party])
    }

    @Test func emojiAttachmentsLeaveTheMediaGridAndTheDownloadAction() {
        let party = Self.attachment("party.png")
        let photo = Self.attachment("photo.png")
        let message = MessageItem(
            id: "message",
            senderName: "alice",
            body: "look :party:",
            sentAt: .now,
            isOutgoing: false,
            mediaAttachments: [party, photo],
            customEmojiTags: [CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png")]
        )

        #expect(message.customEmoji == ["party": party])
        #expect(message.contentMediaAttachments == [photo])
        #expect(message.visualMediaAttachments == [photo])
        #expect(message.mediaAttachments == [party, photo])
        #expect(message.canDownloadMediaAttachments)
    }

    /// Rewording the shortcode away would turn the emoji's image into a photo on the message.
    @Test func aMessageDrawingCustomEmojiInlineIsNotEditable() {
        func message(_ body: String) -> MessageItem {
            MessageItem(
                id: "message",
                senderName: "You",
                body: body,
                sentAt: .now,
                isOutgoing: true,
                mediaAttachments: [Self.attachment("party.png"), Self.attachment("photo.png")],
                customEmojiTags: [CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png")]
            )
        }

        #expect(!message("look :party:").canEdit)
        #expect(message("look").canEdit)
    }

    @Test func aTagTheTextDoesNotUseKeepsItsAttachmentInTheGrid() {
        let party = Self.attachment("party.png")
        let message = MessageItem(
            id: "message",
            senderName: "alice",
            body: "no shortcode here",
            sentAt: .now,
            isOutgoing: false,
            mediaAttachments: [party],
            customEmojiTags: [CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png")]
        )

        #expect(message.customEmoji.isEmpty)
        #expect(message.visualMediaAttachments == [party])
    }

    @Test func anEditReResolvesTheTagsAgainstTheNewText() {
        let party = Self.attachment("party.png")
        let message = MessageItem(
            id: "message",
            senderName: "alice",
            body: "first",
            sentAt: .now,
            isOutgoing: false,
            mediaAttachments: [party],
            customEmojiTags: [CustomEmojiTag(shortcode: "party", url: "https://blob.example/party.png")]
        )

        let edited = message.applyingEdit(plaintext: "now :party:")

        #expect(edited.customEmoji == ["party": party])
        #expect(edited.visualMediaAttachments.isEmpty)
    }

    @Test func timelineMappingKeepsChatEmojiTagsAndDropsThemFromDeletedRows() throws {
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        let emojiTag = MessageTagFfi(values: ["emoji", "party", "https://blob.example/party.png"])
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "live", groupIdHex: "group", sender: "alice", plaintext: "yay :party:",
                    tags: [emojiTag], recordedAt: 1, mediaJson: mediaJson(for: reference)),
                timelineMessage(
                    id: "deleted", groupIdHex: "group", sender: "alice", plaintext: "yay :party:",
                    tags: [emojiTag], recordedAt: 2, mediaJson: mediaJson(for: reference), deleted: true),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")

        #expect(messages.first { $0.id == "live" }?.customEmoji.keys.sorted() == ["party"])
        #expect(messages.first { $0.id == "live" }?.visualMediaAttachments.isEmpty == true)
        #expect(messages.first { $0.id == "deleted" }?.customEmojiTags.isEmpty == true)
    }

    // MARK: - Reactions

    @Test func preparedReactionsCarryTheKind7ThatNamesTheirImage() {
        let reactions = MessageReaction.prepared(
            ConversationReactionsFfi(
                totalCount: 2,
                totalKinds: 2,
                items: [
                    ConversationReactionFfi(
                        emoji: ":party:", count: 1, reactors: ["alice"], viewerReacted: false,
                        reactionMessageIdHex: "kind7"),
                    ConversationReactionFfi(
                        emoji: "👍", count: 1, reactors: ["bob"], viewerReacted: false, reactionMessageIdHex: "k2"),
                ],
                omittedKinds: 0
            ),
            activeAccountIdHex: "self"
        )

        #expect(reactions.map(\.reactionMessageIdHex) == ["kind7", "k2"])
        #expect(reactions.map(\.customEmojiShortcode) == ["party", nil])
    }

    @Test func onlyAnAcceptedImageOfThatSameReactionIsUsedAsItsArtwork() {
        let image = mediaAttachmentReference(mediaType: "image/png", fileName: "a.png", plaintextSha256: "a")
        let video = mediaAttachmentReference(mediaType: "video/mp4", fileName: "a.mp4", plaintextSha256: "v")

        #expect(
            CustomEmojiImageStore.reactionReference(
                Self.reactionEntry("KIND7", reference: image), reactionMessageIdHex: "kind7") == image)
        #expect(CustomEmojiImageStore.reactionReference(nil, reactionMessageIdHex: "kind7") == nil)
        #expect(
            CustomEmojiImageStore.reactionReference(
                Self.reactionEntry("other", reference: image), reactionMessageIdHex: "kind7") == nil)
        #expect(
            CustomEmojiImageStore.reactionReference(
                Self.reactionEntry("kind7", reference: video, category: .video), reactionMessageIdHex: "kind7")
                == nil)
        var rejected = Self.reactionEntry("kind7", reference: image)
        rejected.attachment = .rejected(
            attachmentIndex: 0, rejection: MediaAttachmentRejectionFfi(kind: .unsupportedFormat, detail: "x"))
        #expect(CustomEmojiImageStore.reactionReference(rejected, reactionMessageIdHex: "kind7") == nil)
    }

    // MARK: - Image store

    @MainActor
    @Test func loadsAMessageEmojiOnceAndServesItFromTheStore() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "message", index: 0, reference: reference),
            download: try Self.pngDownload()
        )
        let store = Self.store(runtime: runtime)

        store.load(reference, messageIdHex: "message")
        store.load(reference, messageIdHex: "message")
        let loaded = await waitFor { store.image(for: reference) != nil }

        #expect(loaded)
        #expect(runtime.downloadMediaCallCount == 1)
        #expect(!store.isUnavailable(reference))
    }

    /// Emoji bytes stay in memory. Writing them to the media disk cache would race a cache purge
    /// or account removal: a download finishing after the purge would put the bytes back.
    @MainActor
    @Test func aLoadedEmojiIsNeverWrittenToTheMediaDiskCache() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "message", index: 0, reference: reference),
            download: try Self.pngDownload()
        )
        let diskCache = MessageMediaDiskCache.makeIsolated()
        let store = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: "group", runtime: runtime,
            diskCache: diskCache, limiter: MediaAttachmentDownloadLimiter(maxConcurrent: 4))

        store.load(reference, messageIdHex: "message")
        #expect(await waitFor { store.image(for: reference) != nil })

        let key = MessageMediaDiskCacheKey(accountId: "account", groupIdHex: "group", reference: reference)
        #expect(await diskCache.cachedDownload(for: key) == nil)
    }

    /// The emoji's attachment has no tile or Download action of its own, so a timeout or a relay
    /// hiccup must not leave the literal shortcode for the rest of the conversation.
    @MainActor
    @Test func aFailedDownloadShowsTheShortcodeThenRetriesUntilItsDelaysAreSpent() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "gone.png")
        let store = Self.store(runtime: runtime, retryDelays: [.milliseconds(10)])

        store.load(reference, messageIdHex: "gone-message")

        #expect(await waitFor { runtime.downloadMediaCallCount == 2 })
        #expect(await waitFor { store.isUnavailable(reference) })
        try await Task.sleep(for: .milliseconds(100))
        store.load(reference, messageIdHex: "gone-message")
        #expect(runtime.downloadMediaCallCount == 2)
        #expect(store.image(for: reference) == nil)
    }

    @MainActor
    @Test func bytesThatAreNotAnImageAreGivenUpWithoutARetry() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "broken.png")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "message", index: 0, reference: reference),
            download: MediaDownloadResultFfi(
                plaintext: Data("not an image".utf8), fileName: "broken.png", mediaType: "image/png", sizeBytes: 12)
        )
        let store = Self.store(runtime: runtime, retryDelays: [.milliseconds(10)])

        store.load(reference, messageIdHex: "message")

        #expect(await waitFor { store.isUnavailable(reference) })
        try await Task.sleep(for: .milliseconds(100))
        #expect(runtime.downloadMediaCallCount == 1)
    }

    @MainActor
    @Test func emojiDownloadsTakeTheAttachmentDownloadCap() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let references = ["a", "b", "c"].map {
            mediaAttachmentReference(mediaType: "image/png", fileName: "\($0).png", plaintextSha256: $0)
        }
        for (index, reference) in references.enumerated() {
            runtime.installMediaRecord(
                Self.record(messageIdHex: "m\(index)", index: 0, reference: reference),
                download: try Self.pngDownload()
            )
        }
        runtime.mediaDownloadGateEnabled = true
        let store = Self.store(runtime: runtime, limiter: MediaAttachmentDownloadLimiter(maxConcurrent: 1))

        for (index, reference) in references.enumerated() { store.load(reference, messageIdHex: "m\(index)") }
        #expect(await waitFor { runtime.didReachMediaDownloadGate })
        try await Task.sleep(for: .milliseconds(100))
        #expect(runtime.downloadMediaCallCount == 1)

        runtime.releaseMediaDownloadGate()

        #expect(await waitFor { references.allSatisfy { store.image(for: $0) != nil } })
        #expect(runtime.downloadMediaCallCount == 3)
    }

    /// Photos ahead of it in line used to cost an emoji its image: a minute's wait counted as a failure.
    @MainActor
    @Test func anEmojiThatWaitsLongInLineIsDrawnOnceItArrives() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "message", index: 0, reference: reference), download: try Self.pngDownload())
        let limiter = MediaAttachmentDownloadLimiter(maxConcurrent: 1)
        try await limiter.acquire()
        let store = Self.store(runtime: runtime, limiter: limiter)

        MediaAttachmentDownloadConcurrency.$ffiDownloadTimeoutNanoseconds.withValue(20_000_000) {
            store.load(reference, messageIdHex: "message")
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!store.isUnavailable(reference))
        await limiter.release()

        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(runtime.downloadMediaCallCount == 1)
    }

    @MainActor
    @Test func cancellingTheStoreDropsADownloadInFlightWithoutGivingUpOnIt() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "message", index: 0, reference: reference),
            download: try Self.pngDownload()
        )
        runtime.mediaDownloadGateEnabled = true
        let store = Self.store(runtime: runtime)

        store.load(reference, messageIdHex: "message")
        #expect(await waitFor { runtime.didReachMediaDownloadGate })
        store.cancelAll()
        runtime.releaseMediaDownloadGate()
        try await Task.sleep(for: .milliseconds(100))

        #expect(store.image(for: reference) == nil)
        #expect(!store.isUnavailable(reference))
        store.load(reference, messageIdHex: "message")
        #expect(await waitFor { store.image(for: reference) != nil })
    }

    /// As on iOS: a `:marmot:` or `:wn:` reaction MDK holds no image for draws the built-in of
    /// that name, while any other shortcode with no image stays text.
    @MainActor
    @Test func aBuiltinReactionWithNoArtworkDrawsTheBuiltIn() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = Self.store(runtime: runtime)
        let marmot = MessageReaction(emoji: ":marmot:", count: 1, isOwn: false, reactionMessageIdHex: "kind7-a")
        let party = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7-b")

        #expect(store.reactionImage(for: marmot) == nil)
        store.loadReactions([marmot, party], policy: .unrestricted)

        #expect(await waitFor { store.reactionImage(for: marmot) != nil })
        #expect(await waitFor { runtime.reactionAttachmentRequests.count == 2 })
        #expect(store.reactionImage(for: party) == nil)
    }

    /// A reaction's image is media its sender chose, so a blocked sender's is not fetched on its
    /// own, as for any of their media (`MediaAutoDownloadPolicy`); unblocking them loads it.
    @MainActor
    @Test func aBlockedSendersReactionArtworkIsNotDownloaded() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "kind7", reference: reference)
        let store = Self.store(runtime: runtime)
        let party = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7")

        store.loadReactions([party], policy: MediaAutoDownloadPolicy(blockedAccountIDs: ["alice"]))
        #expect(await waitFor { store.reactionReferences["kind7"] == reference })
        try await Task.sleep(for: .milliseconds(50))
        #expect(runtime.downloadedMediaReferences.isEmpty)
        #expect(store.reactionImage(for: party) == nil)

        store.loadReactions([party], policy: .unrestricted)
        #expect(await waitFor { store.reactionImage(for: party) != nil })
    }

    /// A retry already waiting when its sender is blocked is not made: the server they chose would
    /// see this Mac again.
    @MainActor
    @Test func aRetryWaitingWhenTheSenderIsBlockedIsNotMade() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        // MDK names the artwork but has no bytes for it, so the download fails and waits to retry.
        runtime.reactionAttachments["kind7"] = Self.reactionEntry("kind7", reference: reference)
        let store = Self.store(runtime: runtime, retryDelays: [.milliseconds(200)])
        let party = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7")

        store.loadReactions([party], policy: .unrestricted)
        #expect(await waitFor { runtime.downloadMediaCallCount == 1 })
        store.loadReactions([party], policy: MediaAutoDownloadPolicy(blockedAccountIDs: ["alice"]))
        try await Task.sleep(for: .milliseconds(500))

        #expect(runtime.downloadMediaCallCount == 1)
    }

    /// A kind-7 can project before its image, so a built-in reaction first drawn as the bundled
    /// glyph keeps it while the image MDK later finds is still downloading, never falling back to
    /// the literal `:marmot:` in between.
    @MainActor
    @Test func aBuiltinReactionKeepsTheBuiltInWhileItsLateImageDownloads() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        var clock = Date(timeIntervalSince1970: 1_000)
        let store = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: "group", runtime: runtime,
            diskCache: MessageMediaDiskCache.makeIsolated(), now: { clock })
        let marmot = MessageReaction(emoji: ":marmot:", count: 1, isOwn: false, reactionMessageIdHex: "kind7")
        store.loadReactions([marmot], policy: .unrestricted)
        #expect(await waitFor { store.reactionImage(for: marmot) != nil })

        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "marmot.png")
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "kind7", reference: reference)
        runtime.mediaDownloadGateEnabled = true
        clock += CustomEmojiImageStore.unresolvedReactionRetryInterval + 1
        store.loadReactions([marmot], policy: .unrestricted)
        #expect(await waitFor { runtime.didReachMediaDownloadGate })

        #expect(store.reactionReferences["kind7"] == reference)
        #expect(store.reactionImage(for: marmot) != nil)
        runtime.releaseMediaDownloadGate()
        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(store.reactionImage(for: marmot) === store.image(for: reference))
    }

    @MainActor
    @Test func reactionImagesResolveThroughReactionAttachmentAndLoad() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(mediaType: "image/png", fileName: "party.png")
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "kind7", reference: reference)
        let store = Self.store(runtime: runtime)
        let reaction = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7")
        let unicode = MessageReaction(emoji: "👍", count: 1, isOwn: false, reactionMessageIdHex: "k2")

        store.loadReactions([reaction, unicode], policy: .unrestricted)
        let loaded = await waitFor { store.reactionImage(for: reaction) != nil }

        #expect(loaded)
        #expect(store.reactionImage(for: unicode) == nil)
        #expect(runtime.reactionAttachmentRequests == ["kind7"])
        #expect(runtime.listMediaCallCount == 0)
    }

    @MainActor
    @Test func aResolvedReactionIsNotReadAgain() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let first = mediaAttachmentReference(mediaType: "image/png", fileName: "a.png", plaintextSha256: "a")
        let second = mediaAttachmentReference(mediaType: "image/png", fileName: "b.png", plaintextSha256: "b")
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "k1", reference: first)
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "k2", reference: second)
        let store = Self.store(runtime: runtime)
        let party = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "k1")
        let star = MessageReaction(emoji: ":star:", count: 1, isOwn: false, reactionMessageIdHex: "k2")

        store.loadReactions([party], policy: .unrestricted)
        #expect(await waitFor { store.reactionImage(for: party) != nil })
        store.loadReactions([party, star], policy: .unrestricted)

        #expect(await waitFor { store.reactionImage(for: star) != nil })
        #expect(runtime.reactionAttachmentRequests == ["k1", "k2"])
    }

    @MainActor
    @Test func anUnresolvedReactionIsNotReadAgainUntilTheRetryInterval() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        var clock = Date(timeIntervalSince1970: 1_000)
        let store = CustomEmojiImageStore(
            accountId: "account",
            accountRef: "account",
            groupIdHex: "group",
            runtime: runtime,
            diskCache: MessageMediaDiskCache.makeIsolated(),
            now: { clock }
        )
        let reaction = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7")

        store.loadReactions([reaction], policy: .unrestricted)
        #expect(await waitFor { runtime.reactionAttachmentRequests.count == 1 })
        // Let the lookup finish recording the miss.
        try await Task.sleep(nanoseconds: 50_000_000)
        store.loadReactions([reaction], policy: .unrestricted)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(runtime.reactionAttachmentRequests.count == 1)

        clock = clock.addingTimeInterval(CustomEmojiImageStore.unresolvedReactionRetryInterval + 1)
        store.loadReactions([reaction], policy: .unrestricted)

        #expect(await waitFor { runtime.reactionAttachmentRequests.count == 2 })
    }

    // MARK: - Helpers

    private static func attachment(_ fileName: String, mediaType: String = "image/png") -> MessageMediaAttachment {
        MessageMediaAttachment(
            id: "message:\(fileName)",
            reference: mediaAttachmentReference(
                mediaType: mediaType, fileName: fileName, plaintextSha256: "sha-\(fileName)")
        )
    }

    private static func reactionEntry(
        _ messageIdHex: String,
        reference: MediaAttachmentReferenceFfi,
        category: AttachmentCategoryFfi = .image
    ) -> AttachmentEntryFfi {
        AttachmentEntryFfi(
            messageIdHex: messageIdHex,
            sourceMessageIdHex: messageIdHex,
            sender: "alice",
            timelineAt: 10,
            receivedAt: 10,
            sourceEpoch: 1,
            category: category,
            role: .inlineEmoji,
            attachment: .accepted(attachmentIndex: 0, reference: reference)
        )
    }

    /// What MDK resolves for the reaction, plus the bytes `downloadMedia` returns for it.
    @MainActor
    private static func installReactionArtwork(
        _ runtime: FakeMarmotRuntime, reactionMessageIdHex: String, reference: MediaAttachmentReferenceFfi
    ) throws {
        runtime.reactionAttachments[reactionMessageIdHex] = reactionEntry(reactionMessageIdHex, reference: reference)
        runtime.installMediaRecord(
            record(messageIdHex: reactionMessageIdHex, index: 0, reference: reference), download: try pngDownload())
    }

    /// Cancelling an earlier fetch via `cancelAll()` while a replacement load is already running
    /// must not let the unwinding task wipe out the replacement's tracking entry or allow a
    /// duplicate third download.
    @MainActor
    @Test func cancelledFetchDoesNotClearReplacementLoadTracking() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(
            mediaType: "image/png", fileName: "party.png", plaintextSha256: "sha-party-reopen")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "m1", index: 0, reference: reference), download: try Self.pngDownload())
        let firstGate = AsyncFfiGate()
        firstGate.isEnabled = true
        let secondGate = AsyncFfiGate()
        secondGate.isEnabled = true
        defer {
            firstGate.release()
            secondGate.release()
        }
        runtime.mediaDownloadGate = firstGate
        let store = Self.store(runtime: runtime)

        store.load(reference, messageIdHex: "m1")
        #expect(await waitFor { firstGate.didReach })

        store.cancelAll()
        runtime.mediaDownloadGate = secondGate
        store.load(reference, messageIdHex: "m1")
        #expect(await waitFor { secondGate.didReach })

        // Release the stale cancelled first download so its fetch unwinds while the replacement is
        // still parked on `secondGate`.
        firstGate.release()
        await Task.yield()
        await Task.yield()

        // A redundant `load` must still see the replacement in flight (no 3rd download).
        store.load(reference, messageIdHex: "m1")
        #expect(runtime.downloadMediaCallCount == 2)
        #expect(!store.isUnavailable(reference))

        secondGate.release()
        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(runtime.downloadMediaCallCount == 2)
    }

    /// Cancelling a load before it admits a download must not register a detached download task
    /// after `cancelAll()`.
    @MainActor
    @Test func cancelledLoadBeforeDownloadNeverStartsDownloadAfterCancelAll() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(
            mediaType: "image/png", fileName: "party.png", plaintextSha256: "sha-party-early-cancel")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "m1", index: 0, reference: reference), download: try Self.pngDownload())
        let store = Self.store(runtime: runtime)

        store.load(reference, messageIdHex: "m1")
        store.cancelAll()
        try await Task.sleep(for: .milliseconds(50))

        #expect(runtime.downloadMediaCallCount == 0)
        #expect(store.image(for: reference) == nil)
        #expect(!store.isUnavailable(reference))

        // A fresh load after cancellation still succeeds with a single download.
        store.load(reference, messageIdHex: "m1")
        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(runtime.downloadMediaCallCount == 1)
    }

    /// Issue #1321: when MDK refuses a custom emoji download with `HeldForBlockedAccount`, the
    /// store shows the literal shortcode without scheduling background retries, and an unblocked
    /// message carrying the same emoji digest can still load it.
    @MainActor
    @Test func heldForBlockedAccountStopsRetriesWithoutBlockingOtherMessages() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(
            mediaType: "image/png", fileName: "party.png", plaintextSha256: "sha-party-blocked")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "unblocked-msg", index: 0, reference: reference),
            download: try Self.pngDownload()
        )
        runtime.blockedMediaMessageIds = ["blocked-msg"]
        let store = Self.store(runtime: runtime, retryDelays: [.milliseconds(10), .milliseconds(10)])

        store.load(reference, messageIdHex: "blocked-msg")
        #expect(await waitFor { store.isUnavailable(reference) })
        try await Task.sleep(for: .milliseconds(80))
        // Repeated loads for the same blocked message also stay silent.
        store.load(reference, messageIdHex: "blocked-msg")
        try await Task.sleep(for: .milliseconds(30))
        #expect(runtime.downloadMediaCallCount == 1)
        #expect(runtime.downloadedMediaMessageIds == ["blocked-msg"])
        #expect(store.image(for: reference) == nil)

        // Another unblocked message with the same digest still loads cleanly.
        store.load(reference, messageIdHex: "unblocked-msg")
        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(runtime.downloadedMediaMessageIds == ["blocked-msg", "unblocked-msg"])
        #expect(!store.isUnavailable(reference))
    }

    @MainActor
    @Test func concurrentUnblockedMessageDoesNotStallBehindBlockedEmojiDownloadAndUnblockRecovers() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(
            mediaType: "image/png", fileName: "party.png", plaintextSha256: "sha-party-concurrent")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "unblocked-msg", index: 0, reference: reference),
            download: try Self.pngDownload()
        )
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        defer { gate.release() }
        runtime.mediaDownloadGate = gate
        runtime.blockedMediaMessageIds = ["blocked-msg"]
        let store = Self.store(runtime: runtime, retryDelays: [.milliseconds(10)])

        // Start a load for the blocked message; while it is still in flight on the gate, request
        // the same digest for an unblocked message.
        store.load(reference, messageIdHex: "blocked-msg")
        #expect(await waitFor { gate.didReach })
        store.load(reference, messageIdHex: "unblocked-msg")

        // When the blocked message fails with HeldForBlockedAccount, the queued unblocked message
        // must immediately run and load the image instead of stalling.
        gate.release()
        #expect(await waitFor { store.image(for: reference) != nil })
        #expect(runtime.downloadedMediaMessageIds == ["blocked-msg", "unblocked-msg"])
        #expect(!store.isUnavailable(reference))

        // Recovery on the SAME message after unblocking releases its hold.
        let secondRef = mediaAttachmentReference(
            mediaType: "image/png", fileName: "wave.png", plaintextSha256: "sha-wave-unblock")
        runtime.installMediaRecord(
            Self.record(messageIdHex: "same-msg", index: 0, reference: secondRef),
            download: try Self.pngDownload()
        )
        runtime.blockedMediaMessageIds = ["same-msg"]
        store.load(secondRef, messageIdHex: "same-msg")
        #expect(await waitFor { store.isUnavailable(secondRef) })
        #expect(store.image(for: secondRef) == nil)

        runtime.blockedMediaMessageIds = []
        store.releaseHold(forMessageIdHex: "same-msg")
        store.load(secondRef, messageIdHex: "same-msg")
        #expect(await waitFor { store.image(for: secondRef) != nil })
        #expect(!store.isUnavailable(secondRef))
    }

    /// A cancelled reaction lookup unwinding after `cancelAll()` and a fresh `loadReactions` must
    /// not clear the replacement lookup or write stale reaction state.
    @MainActor
    @Test func cancelledReactionLookupDoesNotClearReplacementLookup() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = mediaAttachmentReference(
            mediaType: "image/png", fileName: "party.png", plaintextSha256: "sha-party-reaction")
        try Self.installReactionArtwork(runtime, reactionMessageIdHex: "kind7-r1", reference: reference)
        let firstGate = AsyncFfiGate()
        firstGate.isEnabled = true
        let secondGate = AsyncFfiGate()
        secondGate.isEnabled = true
        defer {
            firstGate.release()
            secondGate.release()
        }
        runtime.reactionAttachmentGate = firstGate
        let store = Self.store(runtime: runtime)
        let reaction = MessageReaction(emoji: ":party:", count: 1, isOwn: false, reactionMessageIdHex: "kind7-r1")

        store.loadReactions([reaction], policy: .unrestricted)
        #expect(await waitFor { firstGate.didReach })

        store.cancelAll()
        runtime.reactionAttachmentGate = secondGate
        store.loadReactions([reaction], policy: .unrestricted)
        #expect(await waitFor { secondGate.didReach })

        // Let the cancelled first lookup unwind while the replacement lookup is still parked.
        firstGate.release()
        await Task.yield()
        await Task.yield()

        // A redundant `loadReactions` must still see the replacement lookup in flight.
        store.loadReactions([reaction], policy: .unrestricted)
        #expect(runtime.reactionAttachmentRequests.count == 2)
        #expect(store.reactionImage(for: reaction) == nil)

        secondGate.release()
        #expect(await waitFor { store.reactionImage(for: reaction) != nil })
        #expect(runtime.reactionAttachmentRequests.count == 2)
    }

    // MARK: - Helpers

    private static func record(
        messageIdHex: String,
        index: UInt32,
        reference: MediaAttachmentReferenceFfi
    ) -> MediaRecordFfi {
        MediaRecordFfi(
            messageIdHex: messageIdHex,
            attachmentIndex: index,
            direction: "inbound",
            groupIdHex: "group",
            sender: "alice",
            reference: reference,
            caption: nil,
            recordedAt: 1,
            receivedAt: 1
        )
    }

    @MainActor
    private static func store(
        runtime: FakeMarmotRuntime,
        limiter: MediaAttachmentDownloadLimiter = MediaAttachmentDownloadLimiter(maxConcurrent: 4),
        retryDelays: [Duration] = CustomEmojiImageStore.defaultRetryDelays
    ) -> CustomEmojiImageStore {
        CustomEmojiImageStore(
            accountId: "account",
            accountRef: "account",
            groupIdHex: "group",
            runtime: runtime,
            diskCache: MessageMediaDiskCache.makeIsolated(),
            limiter: limiter,
            retryDelays: retryDelays
        )
    }

    private static func pngDownload() throws -> MediaDownloadResultFfi {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        return MediaDownloadResultFfi(
            plaintext: data, fileName: "party.png", mediaType: "image/png", sizeBytes: UInt64(data.count))
    }
}

import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Sending NIP-30 custom emoji: which emoji a chat can send, the tags a message carries, and that
/// every image is re-encrypted into the chat once and never fetched from a tag URL.
struct CustomEmojiSendingTests {
    private static let group = "group"

    private static func reference(
        _ name: String, plaintext: Data, url: String? = nil, epoch: UInt64 = 1
    ) -> MediaAttachmentReferenceFfi {
        MediaAttachmentReferenceFfi(
            locators: [MediaLocatorFfi(kind: "blossom", value: url ?? "https://example.invalid/\(name)")],
            ciphertextSha256: String(repeating: "c", count: 64),
            plaintextSha256: CustomEmojiDigest.hex(plaintext),
            nonceHex: String(repeating: "0", count: 24),
            fileName: "\(name).png",
            mediaType: "image/png",
            version: .v1,
            sourceEpoch: epoch,
            sourceEpochIdentity: nil,
            dim: "8x8",
            thumbhash: nil
        )
    }

    private static func installed(_ shortcode: String, set: String = "30030:a:set", bytes: Data)
        -> InstalledCustomEmojiFfi
    {
        InstalledCustomEmojiFfi(
            setCoordinate: set, setTitle: "Set", authorPubkeyHex: "a", shortcode: shortcode, mime: "image/png",
            width: 8, height: 8, frames: 1, sha256: CustomEmojiDigest.hex(bytes), byteLen: UInt64(bytes.count),
            shortcodeCollision: false)
    }

    private static func emojiSet(_ shortcodes: [String], coordinate: String = "30030:a:set") -> EmojiSetFfi {
        EmojiSetFfi(
            coordinate: coordinate, kind: 30030, authorPubkeyHex: "a", identifier: "set",
            eventIdHex: String(repeating: "e", count: 64), createdAt: 0, title: "Set", description: nil,
            imageUrl: nil, emoji: shortcodes.map { EmojiSetEmojiFfi(shortcode: $0, url: "https://x.invalid/\($0)") },
            skipped: [], skippedCount: 0, installed: nil)
    }

    private static func png() throws -> Data {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private static func builtinSendable(_ token: String) throws -> CustomEmojiSendable {
        try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: token, in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))
    }

    // MARK: - Built-ins

    private static let builtinShortcodes = [
        "marmot", "wn", "marmot_classic", "marmot_wave", "marmot_yes", "marmot_laugh", "marmot_love", "marmot_party",
        "marmot_fire", "marmot_wow", "marmot_smirk", "marmot_cry", "marmot_angry",
    ]

    @Test func theBuiltInsLoadFromTheBundleWithTheirDigests() throws {
        #expect(CustomEmojiBuiltins.all.map(\.shortcode) == Self.builtinShortcodes)
        let wn = try #require(CustomEmojiBuiltins.builtin("wn"))
        #expect(wn.plaintextSha256 == CustomEmojiDigest.hex(wn.data))
        #expect(wn.dim == "72x72")
        #expect(wn.spokenName(locale: Locale(identifier: "de")) == "White Noise")
    }

    @Test func theMarmotIsPixelArtAndTheClassicMarmotKeepsThePreviousImage() throws {
        let marmot = try #require(CustomEmojiBuiltins.builtin("marmot"))
        let classic = try #require(CustomEmojiBuiltins.builtin("marmot_classic"))
        #expect(marmot.dim == "128x128")
        #expect(classic.dim == "72x72")
        #expect(marmot.plaintextSha256 != classic.plaintextSha256)
        for builtin in CustomEmojiBuiltins.all where builtin.shortcode.hasPrefix("marmot_") {
            let expected = builtin.shortcode == "marmot_classic" ? "72x72" : "128x128"
            #expect(builtin.dim == expected, "\(builtin.shortcode)")
        }
    }

    /// A catalog key that doesn't match falls back to the English key, so a typo shows up as an
    /// untranslated or duplicated name.
    @Test func everyBuiltinHasADistinctTranslatedSpokenName() {
        let english = CustomEmojiBuiltins.all.map { $0.spokenName(locale: Locale(identifier: "en")) }
        for language in AppLanguage.supportedAppLanguages {
            let locale = Locale(identifier: language.rawValue)
            let names = CustomEmojiBuiltins.all.map { $0.spokenName(locale: locale) }
            #expect(Set(names).count == names.count, "\(language)")
            #expect(names.allSatisfy { !$0.isEmpty }, "\(language)")
            guard language != .english else { continue }
            for (index, builtin) in CustomEmojiBuiltins.all.enumerated() {
                guard case .localized = builtin.name else {
                    #expect(names[index] == english[index], "\(language) \(builtin.shortcode)")
                    continue
                }
                #expect(names[index] != english[index], "\(language) \(builtin.shortcode)")
            }
        }
    }

    // MARK: - Catalog

    @Test func aBuiltInBeatsAnInstalledEmojiWhichBeatsOneSeenInTheChat() {
        let bytes = Data("party".utf8)
        let sendables = CustomEmojiSendCatalog.sendables(
            installed: [Self.installed("wn", bytes: bytes), Self.installed("party", bytes: bytes)],
            chat: [
                CustomEmojiChatEntry(
                    shortcode: "party", reference: Self.reference("party", plaintext: bytes), messageIdHex: "m-party"),
                CustomEmojiChatEntry(
                    shortcode: "cat", reference: Self.reference("cat", plaintext: bytes), messageIdHex: "m-cat"),
                CustomEmojiChatEntry(
                    shortcode: String(repeating: "x", count: 63), reference: Self.reference("x", plaintext: bytes),
                    messageIdHex: "m-x"),
            ]
        )

        #expect(sendables.map(\.shortcode) == Self.builtinShortcodes + ["party", "cat"])
        guard case .builtin = sendables[1].artwork else {
            Issue.record("wn should stay built in")
            return
        }
        guard case .installed = sendables[Self.builtinShortcodes.count].artwork else {
            Issue.record("party should be installed")
            return
        }
    }

    @Test func usedEmojiAreListedOnceInTheOrderTheyFirstAppear() {
        let sendables = CustomEmojiSendCatalog.sendables(installed: [], chat: [])

        let used = CustomEmojiSendCatalog.used(in: ":wn: hi :marmot: :unknown: :wn:", sendables: sendables)

        #expect(used.map(\.shortcode) == ["wn", "marmot"])
        #expect(CustomEmojiSendCatalog.used(in: "no emoji here", sendables: sendables).isEmpty)
    }

    @Test func aReactionTokenFindsItsSendable() {
        let sendables = CustomEmojiSendCatalog.sendables(installed: [], chat: [])

        #expect(CustomEmojiSendCatalog.sendable(forReaction: ":wn:", in: sendables)?.shortcode == "wn")
        #expect(CustomEmojiSendCatalog.sendable(forReaction: "👍", in: sendables) == nil)
        #expect(CustomEmojiSendCatalog.sendable(forReaction: ":nope:", in: sendables) == nil)
    }

    @Test func theChatCatalogKeepsOnlyEmojiWhoseImageTheMessageCarries() {
        let image = Self.reference("cat", plaintext: Data("cat".utf8), url: "https://h/cat")
        let newer = timelineMessage(
            id: "m2", groupIdHex: Self.group, sender: "alice", plaintext: ":cat: :ghost:",
            tags: [
                MessageTagFfi(values: ["emoji", "cat", "https://h/cat"]),
                MessageTagFfi(values: ["emoji", "ghost", "https://h/not-attached"]),
            ],
            recordedAt: 2, media: [image])
        let olderImage = Self.reference("cat-old", plaintext: Data("old".utf8), url: "https://h/old")
        let older = timelineMessage(
            id: "m1", groupIdHex: Self.group, sender: "bob", plaintext: ":cat:",
            tags: [MessageTagFfi(values: ["emoji", "cat", "https://h/old"])], recordedAt: 1, media: [olderImage])

        let entries = CustomEmojiChatCatalog.entries([older, newer])

        #expect(entries == [CustomEmojiChatEntry(shortcode: "cat", reference: image, messageIdHex: "m2")])
    }

    @Test func installedEmojiAreGroupedBySetAfterTheRest() {
        let bytes = Data("x".utf8)
        let sendables = CustomEmojiSendCatalog.sendables(
            installed: [Self.installed("a", set: "s1", bytes: bytes), Self.installed("b", set: "s2", bytes: bytes)],
            chat: [])

        let groups = CustomEmojiSendCatalog.pickerGroups(sendables)

        #expect(groups.map(\.id) == ["custom", "s1", "s2"])
        #expect(groups[0].emoji.map(\.shortcode) == Self.builtinShortcodes)
    }

    // MARK: - Tags

    @Test func aReplyCarriesItsEmojiTagsThenTheReplyRows() throws {
        let reference = Self.reference("wn", plaintext: Data("wn".utf8), url: "https://h/wn")

        let tags = try CustomEmojiTags.messageTags(emoji: [("wn", reference)], replyTargetId: "target")

        #expect(tags == [["emoji", "wn", "https://h/wn"], ["e", "target"], ["q", "target"]])
    }

    @Test func tagsOutsideMDKsLimitsAreRefusedBeforeSending() {
        #expect(throws: CustomEmojiSendError.forbiddenImetaTag) { try CustomEmojiTags.validate([["imeta", "x"]]) }
        #expect(throws: CustomEmojiSendError.emptyEventTarget) { try CustomEmojiTags.validate([["e", " "]]) }
        #expect(throws: CustomEmojiSendError.malformedTag) { try CustomEmojiTags.validate([[]]) }
        #expect(throws: CustomEmojiSendError.tooManyTags(count: 65)) {
            try CustomEmojiTags.precheck(emojiCount: 63, isReply: true)
        }
        #expect(throws: CustomEmojiSendError.tagValuesTooLarge(bytes: 17_000)) {
            try CustomEmojiTags.validate([["x", String(repeating: "a", count: 16_999)]])
        }
    }

    // MARK: - Sending

    @MainActor
    @Test func aMessageUploadsEachImageOnceAndSendsItTagged() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let text = ":wn: :marmot: :wn:"
        let emoji = CustomEmojiSendCatalog.used(
            in: text, sendables: CustomEmojiSendCatalog.sendables(installed: [], chat: []))

        try await sender.sendMessage(text: text, replyTargetId: nil, emoji: emoji)

        let sent = try #require(runtime.taggedMediaSends.first)
        #expect(sent.groupIdHex == Self.group)
        #expect(sent.caption == ":wn: :marmot: :wn:")
        #expect(sent.attachments.count == 2)
        #expect(sent.tags.map { Array($0.prefix(2)) } == [["emoji", "wn"], ["emoji", "marmot"]])
        #expect(sent.tags.map { $0[2] } == sent.attachments.map { $0.locators[0].value })
        // Uploaded, not sent: the tagged message is the one send.
        #expect(runtime.uploadedMediaRequests.allSatisfy { !$0.request.send })
        #expect(sender.uploadCount == 2)
    }

    /// No usable relay is said as such, not "check your connection": retrying can't help until the
    /// chat's relays change.
    @MainActor
    @Test func aChatWithNoUsableRelaySaysSo() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendTaggedMediaErrors = [MarmotKitError.NoUsableRelay]
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        #expect(await !sender.submit(text: ":wn:", replyTargetId: nil, emoji: [wn]))
        #expect(sender.errorMessage == UserFacingError.message(for: MarmotKitError.NoUsableRelay))
    }

    @MainActor
    @Test func aRetryReusesTheUploadedImages() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendTaggedMediaErrors = [MarmotKitError.Publish(details: "offline")]
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        #expect(await !sender.submit(text: ":wn:", replyTargetId: nil, emoji: [wn]))
        #expect(sender.errorMessage == CustomEmojiSendError.sendFailed.message)
        #expect(await sender.submit(text: ":wn:", replyTargetId: nil, emoji: [wn]))

        #expect(sender.errorMessage == nil)
        #expect(runtime.taggedMediaSends.count == 1)
        #expect(sender.uploadCount == 1)
    }

    /// MDK serves a sender's own attachment locally only once the message is confirmed, so the
    /// sent emoji draw from the bytes just uploaded rather than a `downloadMedia` round trip that
    /// leaves the literal `:shortcode:` showing until a retry.
    @MainActor
    @Test func ownSentEmojiDrawFromTheUploadedBytesWithoutADownload() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let images = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: Self.group, runtime: runtime,
            diskCache: .makeIsolated())
        let sender = ConversationCustomEmojiSender(
            accountRef: "account", groupIdHex: Self.group, runtime: runtime, images: images)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        try await sender.sendMessage(text: ":wn:", replyTargetId: nil, emoji: [wn])
        let reference = try #require(runtime.taggedMediaSends.first?.attachments.first)
        images.load(reference, messageIdHex: "message")

        #expect(images.image(for: reference) != nil)
        #expect(!images.isUnavailable(reference))
        #expect(runtime.downloadMediaCallCount == 0)
    }

    /// MDK may not link a just-sent kind-7 to its image yet, so the sender names the artwork it
    /// attached to the ids MDK returned and the reaction chip draws at once.
    @MainActor
    @Test func anOwnCustomReactionDrawsAsSoonAsItIsSent() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let images = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: Self.group, runtime: runtime,
            diskCache: .makeIsolated())
        let sender = ConversationCustomEmojiSender(
            accountRef: "account", groupIdHex: Self.group, runtime: runtime, images: images)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        try await sender.sendReaction(wn, to: "target")
        let reaction = MessageReaction(emoji: ":wn:", count: 1, isOwn: true, reactionMessageIdHex: "media-reaction-1")

        #expect(images.reactionImage(for: reaction) != nil)
        #expect(runtime.reactionAttachmentRequests.isEmpty)
        #expect(runtime.downloadMediaCallCount == 0)
    }

    /// Someone else's `:marmot:` carries the same bytes the app bundles, so it draws at once
    /// instead of after a disk read and a media-server download.
    @MainActor
    @Test func anAttachmentWithABuiltinsBytesDrawsWithoutADownload() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let images = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: Self.group, runtime: runtime,
            diskCache: .makeIsolated())
        let marmot = try #require(CustomEmojiBuiltins.builtin("marmot"))
        // Named otherwise on purpose: the digest, not the shortcode, says it is the built-in.
        let reference = Self.reference("renamed", plaintext: marmot.data)

        images.load(reference, messageIdHex: "message")

        #expect(images.image(for: reference) != nil)
        #expect(!images.isUnavailable(reference))
        await Task.yield()
        #expect(runtime.downloadMediaCallCount == 0)
    }

    /// A custom reaction draws on its message from the pick, not once its image has uploaded,
    /// and gives way to the window's own reaction when the send settles.
    @MainActor
    @Test func aCustomReactionShowsWhileItsImageIsStillUploading() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let images = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: Self.group, runtime: runtime,
            diskCache: .makeIsolated())
        let sender = ConversationCustomEmojiSender(
            accountRef: "account", groupIdHex: Self.group, runtime: runtime, images: images)
        let marmot = try Self.builtinSendable(":marmot:")
        await runtime.uploadReleaseGate.hold("marmot.png")

        let send = Task { await sender.react(with: marmot, to: "target") }
        #expect(await waitFor { runtime.uploadMediaCallCount == 1 })

        #expect(sender.pendingReactions(on: "target") == [marmot])
        #expect(images.pendingReactionImage(for: marmot) != nil)
        let shown = PendingCustomEmojiReactions.merge([], pending: sender.pendingReactions(on: "target"))
        #expect(shown == [MessageReaction(emoji: ":marmot:", count: 1, isOwn: true)])
        #expect(runtime.mediaReactions.isEmpty)

        // A second pick while the first is in flight sends nothing more.
        await sender.react(with: marmot, to: "target")
        #expect(runtime.uploadMediaCallCount == 1)

        await runtime.uploadReleaseGate.release("marmot.png")
        await send.value

        #expect(sender.pendingReactions(on: "target").isEmpty)
        #expect(runtime.mediaReactions.count == 1)
        let sent = MessageReaction(emoji: ":marmot:", count: 1, isOwn: true, reactionMessageIdHex: "media-reaction-1")
        #expect(images.reactionImage(for: sent) != nil)
    }

    @MainActor
    @Test func aFailedCustomReactionStopsShowing() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.reactWithMediaError = MarmotKitError.StorageClosed(details: "closed")
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)

        await sender.react(with: try Self.builtinSendable(":wn:"), to: "target")

        #expect(sender.pendingReactions(on: "target").isEmpty)
        #expect(sender.errorMessage != nil)
    }

    @Test func aPendingReactionCountsInOnceAndNeverTwice() throws {
        let marmot = try Self.builtinSendable(":marmot:")
        let wn = try Self.builtinSendable(":wn:")
        let others = MessageReaction(
            emoji: ":marmot:", count: 2, isOwn: false, senders: ["a", "b"], reactionMessageIdHex: "r1")
        let thumbs = MessageReaction(emoji: "👍", count: 1, isOwn: false)

        let merged = PendingCustomEmojiReactions.merge([thumbs, others], pending: [marmot, wn])
        #expect(
            merged == [
                thumbs,
                MessageReaction(
                    emoji: ":marmot:", count: 3, isOwn: true, senders: ["a", "b"], reactionMessageIdHex: "r1"),
                MessageReaction(emoji: ":wn:", count: 1, isOwn: true),
            ])

        // Once the window lists the account's own reaction, the pending one adds nothing.
        let own = MessageReaction(emoji: ":wn:", count: 1, isOwn: true, reactionMessageIdHex: "r2")
        #expect(PendingCustomEmojiReactions.merge([own], pending: [wn]) == [own])
    }

    @MainActor
    @Test func adoptedBytesReplaceAFailedDownloadsFallback() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let images = CustomEmojiImageStore(
            accountId: "account", accountRef: "account", groupIdHex: Self.group, runtime: runtime,
            diskCache: .makeIsolated())
        // Not a built-in's bytes: those draw from the bundle and never reach a download.
        let png = try Self.png()
        let reference = Self.reference("party", plaintext: png)

        images.load(reference, messageIdHex: "message")
        #expect(await waitFor { images.isUnavailable(reference) })
        await images.adopt(png, plaintextSha256: CustomEmojiDigest.hex(png))

        #expect(images.image(for: reference) != nil)
        #expect(!images.isUnavailable(reference))
    }

    @MainActor
    @Test func aStaleEpochReencryptsOnceAndSends() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendTaggedMediaErrors = [MarmotKitError.MediaReferenceStaleEpoch(sourceEpoch: 1, currentEpoch: 2)]
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        try await sender.sendMessage(text: ":wn:", replyTargetId: nil, emoji: [wn])

        #expect(runtime.taggedMediaSends.count == 1)
        #expect(sender.uploadCount == 2)
    }

    @MainActor
    @Test func anInstalledEmojiUploadsItsStoredBytes() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let bytes = Data("blob".utf8)
        runtime.emojiSetStore = [Self.emojiSet(["blob"])]
        runtime.emojiSetAssetBytes["blob"] = bytes
        _ = try await runtime.installEmojiSet(
            accountRef: "account", coordinate: "30030:a:set", expectedEventIdHex: String(repeating: "e", count: 64),
            control: EmojiSetInstallControlFfi())
        let installed = try await runtime.installedCustomEmoji(accountRef: "account")
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let blob = try #require(CustomEmojiSendable(installed: installed[0]))

        try await sender.sendMessage(text: ":blob:", replyTargetId: nil, emoji: [blob])

        let upload = try #require(runtime.uploadedMediaRequests.first?.request.attachments.first)
        #expect(upload.plaintext == bytes)
        #expect(upload.fileName == "blob.png")
    }

    @MainActor
    @Test func aChatEmojiWhoseBytesAreUnavailableIsNotSent() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let cat = CustomEmojiSendable(
            shortcode: "cat", chatReference: Self.reference("cat", plaintext: Data("cat".utf8)),
            messageIdHex: "m-cat")

        await #expect(throws: CustomEmojiSendError.imageUnavailable) {
            try await sender.sendMessage(text: ":cat:", replyTargetId: nil, emoji: [cat])
        }
        #expect(runtime.taggedMediaSends.isEmpty)
        #expect(runtime.uploadMediaCallCount == 0)
    }

    @MainActor
    @Test func aCustomReactionCarriesItsImageAndOneEmojiTag() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))

        await sender.react(with: wn, to: "target")

        let reaction = try #require(runtime.mediaReactions.first)
        #expect(reaction.target == "target")
        #expect(reaction.emoji == ":wn:")
        #expect(reaction.attachments.count == 1)
        #expect(reaction.tags == [["emoji", "wn", reaction.attachments[0].locators[0].value]])
        #expect(sender.errorMessage == nil)
    }

    // MARK: - Composer

    @MainActor
    private static func directChatWorkspace() async -> (WorkspaceState, FakeMarmotRuntime, ConversationViewModel) {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil))
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let conversation = ConversationViewModel(
            account: state.activeAccount!, groupIdHex: "direct-group", runtime: runtime)
        return (state, runtime, conversation)
    }

    @MainActor
    @Test func aComposerDraftWithCustomEmojiIsSentTaggedAndThenCleared() async throws {
        let (state, runtime, conversation) = await Self.directChatWorkspace()
        state.startReply(
            to: MessageItem(
                id: "parent", senderName: "Alice", body: "Hi", sentAt: Date(timeIntervalSince1970: 1),
                isOutgoing: false))
        state.draftText = "hello :wn:"

        let outcome = await CustomEmojiComposerSend.send(workspace: state, conversation: conversation)

        #expect(outcome == .sent)
        let sent = try #require(runtime.taggedMediaSends.first)
        #expect(sent.caption == "hello :wn:")
        #expect(sent.tags.contains(["e", "parent"]))
        #expect(state.draftText.isEmpty)
        #expect(state.replyDraftContext == nil)
        #expect(!state.isSending)
        #expect(runtime.sendTextCallCount == 0)
    }

    @MainActor
    @Test func aFailedCustomEmojiSendKeepsTheDraft() async throws {
        let (state, runtime, conversation) = await Self.directChatWorkspace()
        runtime.sendTaggedMediaErrors = [MarmotKitError.Publish(details: "offline")]
        state.draftText = ":marmot:"

        let outcome = await CustomEmojiComposerSend.send(workspace: state, conversation: conversation)

        #expect(outcome == .kept)
        #expect(state.draftText == ":marmot:")
        #expect(conversation.customEmojiSender.errorMessage == CustomEmojiSendError.sendFailed.message)
    }

    @MainActor
    @Test func aDraftWithoutCustomEmojiIsLeftToTheOrdinarySend() async {
        let (state, runtime, conversation) = await Self.directChatWorkspace()
        state.draftText = "plain :not-an-emoji: text"

        #expect(await CustomEmojiComposerSend.send(workspace: state, conversation: conversation) == .notCustom)
        #expect(runtime.taggedMediaSends.isEmpty)
        #expect(state.draftText == "plain :not-an-emoji: text")
    }

    @MainActor
    @Test func aStoppedSenderSendsNothing() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let sender = ConversationCustomEmojiSender(accountRef: "account", groupIdHex: Self.group, runtime: runtime)
        let wn = try #require(
            CustomEmojiSendCatalog.sendable(
                forReaction: ":wn:", in: CustomEmojiSendCatalog.sendables(installed: [], chat: [])))
        sender.stop()

        #expect(await !sender.submit(text: ":wn:", replyTargetId: nil, emoji: [wn]))
        #expect(sender.errorMessage == nil)
        #expect(runtime.taggedMediaSends.isEmpty)
    }
}

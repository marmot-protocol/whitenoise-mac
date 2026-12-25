import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

private let aliceAccountIdHex = String(repeating: "a", count: 64)
private let bidiOnlyPublishedName = "\u{202E}\u{200F}"

/// Whoever the app names, it calls them the same everywhere: your nickname for them, else the name
/// they publish, else a shortened key.
@MainActor
struct PersonNameTests: WorkspaceTestSupport {
    private let alice = aliceAccountIdHex

    @Test func thePublishedNameIsTheProfilesBeforeTheRostersAndTheDirectorys() {
        var known = WorkspaceState.ResolvedPeerFFI(
            profileDisplayName: "Alice", profileName: "alice", directoryDisplayName: "Directory")
        #expect(PublishedName.resolve(known, rosterName: "Roster") == "Alice")
        known.profileDisplayName = " "
        #expect(PublishedName.resolve(known, rosterName: "Roster") == "alice")
        known.profileName = bidiOnlyPublishedName
        #expect(PublishedName.resolve(known, rosterName: "Roster") == "Roster")
        #expect(PublishedName.resolve(known) == "Directory")
    }

    /// Their picture arrives while the nickname is on, and still no name. All that refresh has to call
    /// them is the nickname, which must not become what the chat goes back to without it.
    @Test func aNicknameTakenOffLeavesTheChatAsItWasThoughAPictureArrivedMeanwhile() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        func publish(picture: String?) -> UserProfileMetadataFfi {
            UserProfileMetadataFfi(
                name: nil, displayName: nil, about: nil, picture: picture, nip05: nil, lud16: nil)
        }
        runtime.installDirectGroup(
            directGroup(), selfAccountIdHex: account.accountIdHex, otherAccountIdHex: alice, otherDisplayName: "",
            otherProfile: publish(picture: nil))
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        await state.settlePeerProfileRefreshQueue()
        let before = try #require(state.activeChats.first)
        state.setContactNickname("Mum", forContactAccountIdHex: alice)

        runtime.installProfile(accountIdHex: alice, profile: publish(picture: "https://example.com/alice.png"))
        state.peerProfileFFICache = [:]
        state.schedulePeerProfileReprojection(ids: [alice])
        await state.runPeerProfileReprojectionForTesting()
        let named = state.activeChats.first
        #expect(named?.title == "Mum")
        #expect(named?.pictureURL == "https://example.com/alice.png")

        state.setContactNickname(nil, forContactAccountIdHex: alice)
        let after = state.activeChats.first
        #expect(after?.title == before.title)
        #expect(after?.name == before.name)
    }

    /// The open chat's rows are made with the names in them: above a message or an agent's item, in a
    /// mention, in a line about who did what, and in a quote of a message that is not loaded.
    @Test func aNicknameReachesEveryRowOfTheOpenChat() async throws {
        let npub = "npub1\(alice.prefix(12))"
        let mention = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [.nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub))])],
            truncated: false)
        let quote = TimelineReplyPreviewFfi(
            messageIdHex: "not loaded", sender: alice, plaintext: "nostr:\(npub)", contentTokens: mention, kind: 9,
            mediaJson: nil, media: [], deleted: false, invalidationStatus: nil)
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Team")
        snapshot.messages = [
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "line", groupIdHex: "group", sender: alice, plaintext: "", kind: 1210, recordedAt: 1,
                    groupSystem: groupSystemEvent(systemType: "admin_added", text: "", subjectAccountIdHex: alice))),
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(id: "message", groupIdHex: "group", sender: alice, plaintext: "Hello", recordedAt: 2)),
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "mention", groupIdHex: "group", sender: "bob", plaintext: "nostr:\(npub)", recordedAt: 3,
                    contentTokens: mention),
                mentions: [alice]),
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "reply", groupIdHex: "group", sender: "bob", plaintext: "Yes", recordedAt: 4,
                    replyToMessageIdHex: "not loaded", replyPreview: quote),
                replyAuthor: alice, replyMentions: [alice]),
            ProjectionMigrationTests.conversationMessage(
                AgentPreviewFixtures.record(
                    id: "item", event: ["type": "turn", "title": "Working"], sender: alice, at: 5)),
        ]
        snapshot.identities = [
            ConversationIdentityFfi(
                accountIdHex: alice, displayName: "Alice",
                avatar: .placeholder(stableSeed: alice, source: .groupFallback), hasCachedProfile: true,
                avatarAsset: nil)
        ]

        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: alice, timelineAt: 1),
            showing: snapshot
        ) { chat in
            @MainActor func names() -> [String?] {
                let rows = chat.workspace.transcript.lookup
                return [
                    rows["line"]?.body, rows["message"]?.senderName,
                    rows["mention"]?.contentMarkdown?.inlineParagraph.map { String($0.characters) },
                    rows["reply"]?.replyContext?.senderName, rows["reply"]?.replyContext?.body,
                    rows["item"]?.senderName,
                ]
            }
            let published = ["\(isolated("Alice")) was made an admin", "Alice", "@Alice", "Alice", "@Alice", "Alice"]
            _ = await chat.host.settle { names() == published }
            #expect(names() == published)

            chat.workspace.setContactNickname("Mum", forContactAccountIdHex: alice)
            let renamed = ["\(isolated("Mum")) was made an admin", "Mum", "@Mum", "Mum", "@Mum", "Mum"]
            _ = await chat.host.settle { names() == renamed }
            #expect(names() == renamed)

            chat.workspace.setContactNickname(nil, forContactAccountIdHex: alice)
            _ = await chat.host.settle { names() == published }
            #expect(names() == published)
        }
    }

    @Test func aReactionOrVoteIsUnderTheNickname() async {
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: [desktopAccount()]) })
        await state.bootstrap()
        state.peerProfileFFICache[alice] = WorkspaceState.CachedPeerProfile(
            resolved: WorkspaceState.ResolvedPeerFFI(profileDisplayName: "Alice"), resolvedAt: Date())
        #expect(state.reactionReactorDisplay(accountIdHex: alice).name == "Alice")

        state.setContactNickname("Mum", forContactAccountIdHex: alice)

        #expect(state.reactionReactorDisplay(accountIdHex: alice).name == "Mum")
    }

    @Test func aKeyWarningIsUnderTheNickname() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.profilesByAccountId[alice] = UserProfileMetadataFfi(
            name: nil, displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil)
        runtime.peerPqKeyAlertsList = [
            PeerPqKeyAlertFfi(
                accountIdHex: alice, observedPqKeyHashHex: nil, pinnedPqKeyHashHex: String(repeating: "9", count: 64),
                groupIdHex: nil, leafIndex: nil, source: .keyPackage, firstSeenAt: 1_760_000_000)
        ]
        let model = PeerPqKeyAlertsViewModel(accountRef: "me", accountIdHex: "me", runtime: runtime)
        await model.refreshNow()
        #expect(model.displayName(forAccountIdHex: alice, nicknames: .none) == "Alice")

        let nicknames = ContactNicknames(ownerAccountIdHex: "me", byContactIdHex: [alice: "Mum"])

        #expect(model.displayName(forAccountIdHex: alice, nicknames: nicknames) == "Mum")
    }

    @Test func aReportSaysWhoSentItByName() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.contentReportPage.reports = [
            ContentReportFfi(
                reportIdHex: "report", messageIdHex: "message", messageAuthor: "author", reporter: alice,
                reason: .spam, explanation: "", reportedAt: 1_700_000_000, dismissed: false)
        ]
        let model = GroupSafetyViewModel(accountRef: "me", groupIdHex: "group", runtime: runtime)
        await model.load(canModerate: true)
        let names = [alice: "Mum"]

        let host = HostedViewWindow(
            GroupModerationSheet(model: model, memberName: { names[$0] ?? "" }, dismiss: {})
                .environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 620, height: 360))
        defer { host.close() }
        #expect(await host.settleDrawing { DrawnText.contains("Reported by Mum", in: $0) } != nil)
    }

    /// The names in Media & Files come straight from the people's own profiles.
    @Test func aMediaSenderShowsNeitherTheirWholeKeyNorTextThatReordersTheCaption() {
        func name(_ profile: WorkspaceState.ResolvedPeerFFI) -> String {
            SharedMediaViewerSender(accountIdHex: alice, profile: profile, nicknames: .none).displayName
        }
        #expect(name(.init()) == DisplayText.short(alice))
        #expect(name(.init(profileDisplayName: bidiOnlyPublishedName, profileName: "alice")) == "alice")
        #expect(name(.init(profileDisplayName: "Alice\u{202E} (you)")) == "Alice (you)")
    }

    /// The window opens on every chat's media, so most senders' profiles have not been read yet.
    @Test func aMediaSenderIsUnderTheNicknameBeforeTheirProfileIsKnown() {
        let nicknames = ContactNicknames(ownerAccountIdHex: "me", byContactIdHex: [alice: "Mum"])
        let known = SharedMediaViewerSender.known(profiles: [:], nicknames: nicknames)
        #expect(known[alice]?.displayName == "Mum")
    }
}

struct ContactNicknameValueTests {

    @Test func hexComponentsAreTrimmedAndLowercased() {
        let nicknames = ContactNicknames(
            ownerAccountIdHex: "  OWNER  ",
            byContactIdHex: ["  CONTACT  ": "Mum"]
        )

        #expect(nicknames.ownerAccountIdHex == "owner")
        #expect(nicknames.nickname(forContactAccountIdHex: "contact") == "Mum")
        #expect(nicknames.nickname(forContactAccountIdHex: " CoNtAcT ") == "Mum")
    }

    @Test func blankComponentsNeverResolve() {
        let nicknames = ContactNicknames(ownerAccountIdHex: "owner", byContactIdHex: ["": "Mum", "  ": "Dad"])

        #expect(nicknames.isEmpty)
        #expect(nicknames.nickname(forContactAccountIdHex: "") == nil)
        #expect(nicknames.nickname(forContactAccountIdHex: "   ") == nil)
    }

    /// An unresolved owner must read as "no nicknames" rather than falling through to whatever
    /// entries happen to be in hand — that is what keeps the signed-out window from borrowing
    /// another account's private labels.
    @Test func emptyOwnerResolvesNothing() {
        let nicknames = ContactNicknames(ownerAccountIdHex: "   ", byContactIdHex: ["contact": "Mum"])

        #expect(nicknames.ownerAccountIdHex.isEmpty)
        #expect(nicknames.nickname(forContactAccountIdHex: "contact") == nil)
        #expect(nicknames.displayName(forContactAccountIdHex: "contact", published: "Alice") == "Alice")
        #expect(ContactNicknames.none.nickname(forContactAccountIdHex: "contact") == nil)
    }

    @Test func nicknameOutranksThePublishedNameAndFallsBackWhenAbsent() {
        let nicknames = ContactNicknames(ownerAccountIdHex: "owner", byContactIdHex: ["alice": "Mum"])

        #expect(nicknames.displayName(forContactAccountIdHex: "alice", published: "Alice") == "Mum")
        #expect(nicknames.displayName(forContactAccountIdHex: "alice", published: nil) == "Mum")
        #expect(nicknames.displayName(forContactAccountIdHex: "bob", published: "Bob") == "Bob")
        #expect(nicknames.displayName(forContactAccountIdHex: "bob", published: nil) == nil)
    }

    @Test func twoOwnersResolveIndependently() {
        let first = ContactNicknames(ownerAccountIdHex: "owner-a", byContactIdHex: ["alice": "Mum"])
        let second = ContactNicknames(ownerAccountIdHex: "owner-b", byContactIdHex: ["alice": "Boss"])

        #expect(first.nickname(forContactAccountIdHex: "alice") == "Mum")
        #expect(second.nickname(forContactAccountIdHex: "alice") == "Boss")
        #expect(first != second)
    }

    @Test func storedValuesAreReSanitizedOnConstruction() {
        let nicknames = ContactNicknames(
            ownerAccountIdHex: "owner",
            byContactIdHex: [
                "alice": "M\u{202E}um",
                "bob": "\u{202E}\u{200F}",
                "carol": "   ",
                "dave": "\u{0007}",
            ]
        )

        #expect(nicknames.nickname(forContactAccountIdHex: "alice") == "Mum")
        #expect(nicknames.nickname(forContactAccountIdHex: "bob") == nil)
        #expect(nicknames.nickname(forContactAccountIdHex: "carol") == nil)
        #expect(nicknames.nickname(forContactAccountIdHex: "dave") == nil)
    }

    @Test func sanitizedRejectsBlankInputAndBoundsLength() {
        #expect(ContactNicknames.sanitized(nil) == nil)
        #expect(ContactNicknames.sanitized("") == nil)
        #expect(ContactNicknames.sanitized("   \n ") == nil)
        #expect(ContactNicknames.sanitized(" Mum ") == "Mum")

        let long = String(repeating: "a", count: ContactNicknames.maxLength + 25)
        #expect(ContactNicknames.sanitized(long)?.count == ContactNicknames.maxLength)
    }

    // MARK: - Owner gate

    @Test func noActiveAccountMeansNoOwner() {
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: nil,
                localAccountIdsHex: ["owner"],
                contactAccountIdHex: "alice"
            ) == nil
        )
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: "   ",
                localAccountIdsHex: ["owner"],
                contactAccountIdHex: "alice"
            ) == nil
        )
    }

    @Test func blankContactHasNoOwner() {
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: "owner",
                localAccountIdsHex: ["owner"],
                contactAccountIdHex: "  "
            ) == nil
        )
    }

    @Test func ownAccountsCannotBeNicknamed() {
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: "OWNER",
                localAccountIdsHex: ["owner", "second-local"],
                contactAccountIdHex: "owner"
            ) == nil
        )
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: "owner",
                localAccountIdsHex: ["owner", "SECOND-LOCAL"],
                contactAccountIdHex: "second-local"
            ) == nil
        )
    }

    @Test func otherContactsResolveToTheActiveOwner() {
        #expect(
            ContactNicknames.owner(
                activeAccountIdHex: " OWNER ",
                localAccountIdsHex: ["owner"],
                contactAccountIdHex: " ALICE "
            ) == "owner"
        )
    }

    @Test func storeRoundTripsPerOwnerMaps() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum", "bob": "Boss"], forOwnerAccountIdHex: "owner-a")
        try store.write(["alice": "Landlord"], forOwnerAccountIdHex: "owner-b")

        #expect(
            try store.loadAll() == [
                "owner-a": ["alice": "Mum", "bob": "Boss"],
                "owner-b": ["alice": "Landlord"],
            ]
        )
    }

    @Test func storeNormalizesTheOwnerKey() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum"], forOwnerAccountIdHex: "  OWNER-A  ")

        #expect(try store.loadAll() == ["owner-a": ["alice": "Mum"]])
        try store.remove(forOwnerAccountIdHex: "Owner-A")
        #expect(try store.loadAll().isEmpty)
    }

    @Test func storeWritingAnEmptyMapRemovesTheRecord() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum"], forOwnerAccountIdHex: "owner-a")
        try store.write([:], forOwnerAccountIdHex: "owner-a")

        #expect(try store.loadAll().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func storeRemovingOneOwnerLeavesTheOthers() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum"], forOwnerAccountIdHex: "owner-a")
        try store.write(["alice": "Landlord"], forOwnerAccountIdHex: "owner-b")
        try store.remove(forOwnerAccountIdHex: "owner-b")

        #expect(try store.loadAll() == ["owner-a": ["alice": "Mum"]])
    }

    @Test func storeRemoveAllClearsEveryOwner() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum"], forOwnerAccountIdHex: "owner-a")
        try store.write(["alice": "Landlord"], forOwnerAccountIdHex: "owner-b")
        try store.removeAll()

        #expect(try store.loadAll().isEmpty)
    }

    @Test func storeIgnoresRecordsFromAnotherVersion() throws {
        let (store, directory) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        try store.write(["alice": "Mum"], forOwnerAccountIdHex: "owner-a")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let future = """
            {"version":2,"ownerAccountIdHex":"owner-b","nicknamesByContactIdHex":{"alice":"Landlord"}}
            """
        try Data(future.utf8).write(to: directory.appendingPathComponent("future.json"))

        #expect(try store.loadAll() == ["owner-a": ["alice": "Mum"]])
    }

    @Test func applyingNicknameRetitlesAndRemembersThePublishedTitle() {
        let row = chatItem(title: "Alice", isDirect: true)

        let renamed = row.applyingNickname("Mum")
        #expect(renamed.title == "Mum")
        #expect(renamed.publishedTitle == "Alice")

        let renamedAgain = renamed.applyingNickname("Mother")
        #expect(renamedAgain.title == "Mother")
        #expect(renamedAgain.publishedTitle == "Alice")

        let cleared = renamedAgain.applyingNickname(nil)
        #expect(cleared.title == "Alice")
        #expect(cleared.publishedTitle == nil)
        #expect(cleared == row)
    }

    @Test func applyingANicknameEqualToThePublishedTitleRecordsNoOverride() {
        let renamed = chatItem(title: "Alice", isDirect: true).applyingNickname("Alice")

        #expect(renamed.title == "Alice")
        #expect(renamed.publishedTitle == nil)
    }

    /// A stand-in is no name, so a nickname that happens to read the same still names the chat, and
    /// the questions about it may quote it.
    @Test func aNicknameThatReadsLikeTheStandInStillNamesTheChat() {
        let nameless = ChatPeerProfile(accountIdHex: aliceAccountIdHex, publishedName: nil, pictureURL: nil)
        let unnamed = ChatItem(row: directChatRow(title: ""), activeAccountIdHex: "self", directPeer: nameless)
        #expect(unnamed.name == nil)

        let named = unnamed.applyingNickname(unnamed.title)
        #expect(named.name == unnamed.title)
        #expect(named.applyingNickname(nil) == unnamed)
    }

    /// Someone who published no name, or one the sanitizer strips to nothing, must still leave the
    /// row a baseline title. `applyingNickname(nil)` restores `publishedTitle ?? title`, so without
    /// one, clearing the nickname promotes the nickname itself to the contact's published name.
    @Test(arguments: [bidiOnlyPublishedName, nil])
    func directChatKeepsABaselineWithoutAPublishedName(_ published: String?) {
        let peer = ChatPeerProfile(
            accountIdHex: aliceAccountIdHex,
            publishedName: published,
            nickname: "Mum",
            pictureURL: nil
        )

        // Nothing usable from any source: the baseline is the shortened peer account id.
        let shortened = DisplayText.short(aliceAccountIdHex)
        let unprojected = ChatItem(row: directChatRow(title: ""), activeAccountIdHex: "self", directPeer: peer)
        #expect(unprojected.title == "Mum")
        #expect(unprojected.publishedTitle == shortened)
        #expect(unprojected.applyingNickname(nil).title == shortened)
        #expect(unprojected.applyingNickname(nil).name == nil)

        // The row's own projected title keeps precedence over that fallback.
        let projected = ChatItem(row: directChatRow(title: "Alice"), activeAccountIdHex: "self", directPeer: peer)
        #expect(projected.publishedTitle == "Alice")
        #expect(projected.applyingNickname(nil).title == "Alice")
    }

    @Test func directChatRecordsNoBaselineWhenNoPublishedNameIsOverridden() {
        let chat = ChatItem(
            row: directChatRow(title: "Alice"),
            activeAccountIdHex: "self",
            directPeer: ChatPeerProfile(
                accountIdHex: aliceAccountIdHex,
                publishedName: "Alice",
                pictureURL: nil
            )
        )

        #expect(chat.title == "Alice")
        #expect(chat.publishedTitle == nil)
    }

    /// The contact affordance is offered from this and nothing else, so it must never hand back a
    /// group id: a nickname keyed on one would be written against a conversation, not a person.
    @Test func directPeerAccountIdHexResolvesOnlyWhenAPeerIsKnown() {
        let resolved = ChatItem(
            row: directChatRow(title: "Alice"),
            activeAccountIdHex: "self",
            directPeer: ChatPeerProfile(accountIdHex: aliceAccountIdHex, publishedName: "Alice", pictureURL: nil)
        )
        #expect(resolved.directPeerAccountIdHex == aliceAccountIdHex)

        // A direct chat whose peer never resolved, so the seed fell back to the group id — the
        // state a note-to-self chat stays in permanently — and an ordinary group.
        let unresolved = chatItem(id: "dm", title: "Alice", isDirect: true, avatarSeed: "dm")
        #expect(unresolved.avatarSeed == unresolved.id)
        #expect(unresolved.directPeerAccountIdHex == nil)
        #expect(chatItem(id: "group", title: "Book club").directPeerAccountIdHex == nil)
    }

    /// Group info titles an unnamed chat the other person left after this, so it must name a
    /// person or nothing — never a group, and never a peer's raw account hex.
    @Test func rememberedDirectPeerTitleNamesOnlyAResolvedPerson() {
        let named = ChatItem(
            row: directChatRow(title: ""),
            activeAccountIdHex: "self",
            directPeer: ChatPeerProfile(accountIdHex: aliceAccountIdHex, publishedName: "Mum", pictureURL: nil)
        )
        #expect(named.rememberedDirectPeerTitle == "Mum")

        // The peer resolved, but nothing named them yet: the title fell back to their shortened hex.
        let nameless = ChatItem(
            row: directChatRow(title: ""),
            activeAccountIdHex: "self",
            directPeer: ChatPeerProfile(accountIdHex: aliceAccountIdHex, publishedName: nil, pictureURL: nil)
        )
        #expect(nameless.title == DisplayText.short(aliceAccountIdHex))
        #expect(nameless.rememberedDirectPeerTitle == nil)

        #expect(chatItem(id: "dm", title: "Alice", isDirect: true, avatarSeed: "dm").rememberedDirectPeerTitle == nil)
        #expect(chatItem(id: "group", title: "Book club").rememberedDirectPeerTitle == nil)
    }

    @Test func composeContactIsSearchableByBothNames() {
        let nicknamed = composeContact(displayName: "Mum", publishedDisplayName: "Alice")
        #expect(nicknamed.searchableNames == ["Mum", "Alice"])

        let plain = composeContact(displayName: "Alice", publishedDisplayName: nil)
        #expect(plain.searchableNames == ["Alice"])
    }

    @Test func composeContactFillingOnlyFillsGapsAndKeepsEverythingElse() {
        let seen = Date(timeIntervalSince1970: 1_000)
        let blank = ComposeContact(
            accountIdHex: String(repeating: "a", count: 64), npub: "", displayName: "Mum",
            publishedDisplayName: "Alice", displayNameIsPrivate: false, pictureURL: nil, lastActivity: seen)

        let filled = blank.filling(npub: "npub1alyce", pictureURL: "https://example.com/alice.png")
        #expect(filled.npub == "npub1alyce")
        #expect(filled.pictureURL == "https://example.com/alice.png")
        #expect(filled.sanitizedPictureURL == URL(string: "https://example.com/alice.png"))
        #expect(filled.displayName == "Mum")
        #expect(filled.publishedDisplayName == "Alice")
        #expect(filled.lastActivity == seen)

        // What is already there wins: a DM's own picture is never swapped for a cached one.
        let refilled = filled.filling(npub: "npub1other", pictureURL: "https://example.com/other.png")
        #expect(refilled == filled)
    }

    @MainActor
    @Test func publishedContactNameOnlyReportsAnActualOverride() {
        #expect(WorkspaceState.publishedContactName("Alice", overriddenBy: nil) == nil)
        #expect(WorkspaceState.publishedContactName("Alice", overriddenBy: "Mum") == "Alice")
        #expect(WorkspaceState.publishedContactName("Mum", overriddenBy: "Mum") == nil)
        #expect(WorkspaceState.publishedContactName(nil, overriddenBy: "Mum") == nil)
        #expect(WorkspaceState.publishedContactName("  ", overriddenBy: "Mum") == nil)
    }

    private func directChatRow(title: String) -> ChatListRowFfi {
        ChatListRowFfi(
            groupIdHex: "dm",
            archived: false,
            pendingConfirmation: false,
            title: title,
            groupName: "",
            avatarUrl: nil,
            avatar: nil,
            lastMessage: ChatListMessagePreviewFfi(
                messageIdHex: "message-1",
                sender: aliceAccountIdHex,
                senderDisplayName: nil,
                plaintext: "Hello",
                contentTokens: MarkdownDocumentFfi(blocks: [], truncated: false),
                kind: 9,
                timelineAt: 1_700_000_000,
                deleted: false
            ),
            unreadCount: 0,
            hasUnread: false,
            unreadMentionCount: 0,
            unreadMention: false,
            firstUnreadMessageIdHex: nil,
            lastReadMessageIdHex: nil,
            lastReadTimelineAt: nil,
            updatedAt: 1_700_000_000,
            selfMembership: .member
        )
    }

    private func temporaryStore() -> (ContactNicknameFileStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-nicknames-\(UUID().uuidString)", isDirectory: true)
        return (ContactNicknameFileStore(directoryURL: directory), directory)
    }

    private func chatItem(
        id: String = "chat",
        title: String,
        publishedTitle: String? = nil,
        isDirect: Bool = false,
        avatarSeed: String? = nil
    ) -> ChatItem {
        ChatItem(
            id: id,
            title: title,
            publishedTitle: publishedTitle,
            subtitle: isDirect ? "Direct message" : "Group message",
            preview: "Hello",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            avatarSeed: avatarSeed ?? (isDirect ? "alice" : id),
            pictureURL: nil,
            unreadCount: 0,
            isDirect: isDirect
        )
    }

    private func composeContact(displayName: String, publishedDisplayName: String?) -> ComposeContact {
        ComposeContact(
            accountIdHex: String(repeating: "a", count: 64),
            npub: "npub1alice",
            displayName: displayName,
            publishedDisplayName: publishedDisplayName,
            pictureURL: nil,
            lastActivity: nil
        )
    }
}

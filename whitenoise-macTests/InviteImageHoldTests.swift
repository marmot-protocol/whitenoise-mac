import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// A pending invitation's pictures (its group image, the inviter's and members' profile pictures)
/// are chosen by whoever sent it, so they are neither decoded nor requested until the user clicks.
@MainActor
struct InviteImageHoldTests: WorkspaceTestSupport {
    @Test func onlyAPendingInvitationThatWasNotLoadedIsHeld() {
        let reveals = InviteImageReveals()

        #expect(AvatarImageHold.hold(chatID: "invite", isPendingInvitation: true, reveals: reveals) != nil)
        #expect(AvatarImageHold.hold(chatID: "accepted", isPendingInvitation: false, reveals: reveals) == nil)
        // With no account's reveals (a preview) an invitation stays held.
        #expect(AvatarImageHold.hold(chatID: "invite", isPendingInvitation: true, reveals: nil) != nil)

        AvatarImageHold.hold(chatID: "invite", isPendingInvitation: true, reveals: reveals)?.reveal()

        #expect(AvatarImageHold.hold(chatID: "invite", isPendingInvitation: true, reveals: reveals) == nil)
        // Loading one invitation's pictures leaves every other invitation held.
        #expect(AvatarImageHold.hold(chatID: "other-invite", isPendingInvitation: true, reveals: reveals) != nil)
    }

    @Test func anInvitationsAvatarDrawsItsPictureOnlyOnceClicked() async throws {
        let png = try #require(DrawnPixels.fixturePNG(side: 64))
        let reveals = InviteImageReveals()
        let side: CGFloat = 80
        let host = HostedViewWindow(
            ProfileImageAvatarView(
                seed: "a1b2",
                initials: "Inviter",
                sanitizedPictureURL: nil,
                localImagePayload: DownloadedMediaPayload(id: "group-image", data: png),
                size: side,
                isSelected: false
            )
            .holdingInviteImages(chatID: "invite", isPendingInvitation: true)
            .frame(width: side, height: side)
            .environment(\.inviteImageReveals, reveals),
            size: CGSize(width: side, height: side))
        defer { host.close() }

        let held = try #require(await host.steadyDrawing())
        #expect(DrawnPixels.fixturePixels(in: held) == 0)

        host.click(at: CGPoint(x: side / 2, y: side / 2))

        #expect(reveals.revealedChatIDs == ["invite"])
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
    }

    @Test func aHeldAvatarMDKHasNoPictureForYetStillOffersTheClick() async throws {
        // MDK fetches nothing of a pending invitation's until asked, so most of its avatars have no
        // bytes and no URL yet: the click must still be there to ask.
        let reveals = InviteImageReveals()
        let side: CGFloat = 80
        let host = HostedViewWindow(
            ProfileImageAvatarView(
                seed: "a1b2", initials: "Inviter", sanitizedPictureURL: nil, size: side, isSelected: false
            )
            .holdingInviteImages(chatID: "invite", isPendingInvitation: true)
            .frame(width: side, height: side)
            .environment(\.inviteImageReveals, reveals),
            size: CGSize(width: side, height: side))
        defer { host.close() }
        _ = await host.steadyDrawing()

        host.click(at: CGPoint(x: side / 2, y: side / 2))

        #expect(reveals.revealedChatIDs == ["invite"])
    }

    @Test func theHandAnswersTheClickInsideTheHeadersOwnButton() async throws {
        // The header avatar sits inside the button that opens Chat Info: a click on the hand loads
        // the invitation's pictures rather than only opening Chat Info.
        let reveals = InviteImageReveals()
        let invite = ChatItem(
            id: "invite", title: "Book club", subtitle: "", preview: "", updatedAt: nil,
            avatarSeed: "invite", pictureURL: nil, unreadCount: 0)
        let side = MessagesLayout.conversationHeaderAvatarSize
        let host = HostedViewWindow(
            Button(action: {}) { ConversationToolbarHeaderLabel(chat: invite, subtitle: "3 members") }
                .buttonStyle(.plain)
                .holdingInviteImages(chatID: invite.id, isPendingInvitation: true)
                .frame(width: 300, height: side, alignment: .leading)
                .environment(\.inviteImageReveals, reveals),
            size: CGSize(width: 300, height: side))
        defer { host.close() }
        _ = await host.steadyDrawing()

        // The title opens Chat Info only.
        host.click(at: CGPoint(x: side + 60, y: side / 2))
        #expect(reveals.revealedChatIDs.isEmpty)

        host.click(at: CGPoint(x: side / 2, y: side / 2))
        #expect(reveals.revealedChatIDs == ["invite"])
    }

    @Test func aBlockedPersonsPictureIsNeverFetched() async throws {
        let png = try #require(DrawnPixels.fixturePNG(side: 64))
        let fetches = AtomicCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: "account",
            download: { _, _, _, _ in
                fetches.increment()
                return png
            })
        let url = try #require(URL(string: "https://pictures.example/blocked.png"))
        let side: CGFloat = 80
        func avatar(_ policy: MediaAutoDownloadPolicy) -> some View {
            ProfileImageAvatarView(
                seed: "A1B2", initials: "Peer", sanitizedPictureURL: url, size: side, isSelected: false,
                loader: loader
            )
            .frame(width: side, height: side)
            .environment(\.mediaAutoDownloadPolicy, policy)
        }

        let blocked = HostedViewWindow(
            avatar(MediaAutoDownloadPolicy(blockedAccountIDs: ["a1b2"])), size: CGSize(width: side, height: side))
        let drawn = try #require(await blocked.steadyDrawing())
        blocked.close()
        #expect(DrawnPixels.fixturePixels(in: drawn) == 0)
        #expect(fetches.value == 0)

        // Nor before the block list has loaded, when they may be blocked.
        let unknown = HostedViewWindow(
            avatar(MediaAutoDownloadPolicy(isBlockListKnown: false)),
            size: CGSize(width: side, height: side))
        _ = await unknown.steadyDrawing()
        unknown.close()
        #expect(fetches.value == 0)

        let unblocked = HostedViewWindow(avatar(.unrestricted), size: CGSize(width: side, height: side))
        defer { unblocked.close() }
        #expect(await unblocked.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(fetches.value == 1)
    }

    @Test func anotherChatShownInsideAnInvitationIsNotHeld() async throws {
        // Chat Info of an invitation lists the groups in common, which are chats of their own: a
        // click on one opens it, and its picture draws.
        let png = try #require(DrawnPixels.fixturePNG(side: 64))
        let group = ChatItem(
            id: "book-club", title: "Book club", subtitle: "", preview: "", updatedAt: nil,
            avatarSeed: "book-club", pictureURL: nil, unreadCount: 0
        ).replacingGroupImagePayload(DownloadedMediaPayload(id: "book-club-image", data: png))
        let host = HostedViewWindow(
            Form {
                GroupsInCommonSection(groups: [group], isLoading: false, hadFailures: false, onOpen: { _ in })
            }
            .formStyle(.grouped)
            .holdingInviteImages(chatID: "invite", isPendingInvitation: true)
            .environment(\.inviteImageReveals, InviteImageReveals()),
            size: CGSize(width: 400, height: 200))
        defer { host.close() }

        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
    }

    @Test func anAcceptedChatsAvatarDrawsItsPictureAtOnce() async throws {
        let png = try #require(DrawnPixels.fixturePNG(side: 64))
        let side: CGFloat = 80
        let host = HostedViewWindow(
            ProfileImageAvatarView(
                seed: "a1b2",
                initials: "Group",
                sanitizedPictureURL: nil,
                localImagePayload: DownloadedMediaPayload(id: "group-image", data: png),
                size: side,
                isSelected: false
            )
            .holdingInviteImages(chatID: "chat", isPendingInvitation: false)
            .frame(width: side, height: side)
            .environment(\.inviteImageReveals, InviteImageReveals()),
            size: CGSize(width: side, height: side))
        defer { host.close() }

        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
    }

    @Test func aHeldInvitationReadsHeldAvatarsButRequestsNoMissingOne() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let ready = AvatarAssetFfi(
            target: "ready-sender", reference: "ready-ref", availability: .ready,
            acquisition: nil, contentRevision: 1, byteCount: 1
        )
        let missing = AvatarAssetFfi(
            target: "missing-sender", reference: nil, availability: .missing,
            acquisition: .idle, contentRevision: 0, byteCount: 0
        )
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "ready-ref", availability: .ready, contentRevision: 1, byteCount: 1, deferred: false,
                bytes: Data([1]), mediaType: "image/png", width: 1, height: 1)
        ]
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)

        await store.load(assets: [ready, missing], holding: ["ready-sender", "missing-sender"])

        // Asking MDK for a missing avatar is what fetches it from the sender's server.
        #expect(runtime.requestedAvatarTargetBatches.isEmpty)
        #expect(store.bytesByReference["ready-ref"]?.bytes == Data([1]))
    }

    @Test func loadingAnInvitationsPicturesAsksMDKForItsAvatar() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var invite = Self.presentedRow(groupIdHex: "invite", pendingConfirmation: true)
        invite.avatarAsset = Self.missingAsset(target: "invite-avatar")
        var blockedInvite = Self.presentedRow(groupIdHex: "blocked-invite", pendingConfirmation: true)
        blockedInvite.presentation.avatarSource = .peerProfile
        blockedInvite.presentation.peerId = "B10C"
        blockedInvite.avatarAsset = Self.missingAsset(target: "blocked-invite-avatar")
        runtime.blockedUsers = [BlockedUserFfi(publicKey: "b10c", isPrivate: true, createdAtMs: 1)]
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [invite, blockedInvite],
            presentationVersion: PresentationVersionFfi(accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
        )
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)
        scope.chatListModel.start()
        scope.blockedUsers.start()
        defer {
            scope.chatListModel.stop()
            scope.blockedUsers.stop()
        }
        await Self.waitUntil {
            scope.chatListModel.presentedRow(groupIdHex: "blocked-invite") != nil
                && scope.blockedUsers.blockedAccountIDs == ["b10c"]
        }

        // MDK leaves a pending invitation's avatar alone until asked, so the click has to ask:
        // lifting the hold alone would leave the initials.
        scope.inviteImageReveals.reveal(chatID: "invite")
        await Self.waitUntil { !runtime.requestedAvatarTargetBatches.isEmpty }
        #expect(runtime.requestedAvatarTargetBatches == [["invite-avatar"]])

        // A blocked person's picture stays unfetched even in an invitation whose pictures were loaded.
        scope.inviteImageReveals.reveal(chatID: "blocked-invite")
        await Self.waitUntil { scope.avatarAssets.assetsByTarget["blocked-invite-avatar"] != nil }
        #expect(runtime.requestedAvatarTargetBatches == [["invite-avatar"]])
    }

    @Test func aConversationAsksForNoBlockedPersonsAvatar() {
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Bo")
        snapshot.header.selected.avatarSource = .peerProfile
        snapshot.header.selected.peerId = "b10c"
        snapshot.header.avatarAsset = Self.missingAsset(target: "chat")
        snapshot.identities = [
            Self.identity("B10C", target: "blocked-member"),
            Self.identity("a1ce", target: "member"),
        ]

        let open = AvatarDemand.conversation(snapshot, isHeldInvitation: false, blockedAccountIDs: ["b10c"])
        #expect(Set(open.assets.map(\.target)) == ["chat", "blocked-member", "member"])
        #expect(open.heldTargets == ["chat", "blocked-member"])

        // A group's own image is not the blocked person's, even in a group they are in.
        snapshot.header.selected.avatarSource = .group
        let group = AvatarDemand.conversation(snapshot, isHeldInvitation: false, blockedAccountIDs: ["b10c"])
        #expect(group.heldTargets == ["blocked-member"])

        let invitation = AvatarDemand.conversation(snapshot, isHeldInvitation: true, blockedAccountIDs: [])
        #expect(invitation.heldTargets == ["chat", "blocked-member", "member"])

        // Until the block list has loaded, every person may be blocked; the group's image is not theirs.
        let unknown = AvatarDemand.conversation(snapshot, isHeldInvitation: false, blockedAccountIDs: nil)
        #expect(unknown.heldTargets == ["blocked-member", "member"])
        snapshot.header.selected.avatarSource = .peerProfile
        let unknownPeer = AvatarDemand.conversation(snapshot, isHeldInvitation: false, blockedAccountIDs: nil)
        #expect(unknownPeer.heldTargets == ["chat", "blocked-member", "member"])
    }

    @Test func theBlockListIsUnknownUntilItsFirstSnapshot() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        #expect(model.knownBlockedAccountIDs == nil)
        #expect(!model.mediaPolicy.allowsAutomaticDownload(senderAccountIdHex: "friend", isOutgoing: false))

        model.start()
        defer { model.stop() }
        await Self.waitUntil { model.knownBlockedAccountIDs != nil }
        #expect(model.knownBlockedAccountIDs == [])
        #expect(model.mediaPolicy.allowsAutomaticDownload(senderAccountIdHex: "friend", isOutgoing: false))
    }

    @Test func aStoreAsksOnlyForTheMissingAvatarsItDoesNotHold() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)

        await store.load(
            assets: [Self.missingAsset(target: "member"), Self.missingAsset(target: "blocked-member")],
            holding: ["blocked-member"])

        #expect(runtime.requestedAvatarTargetBatches == [["member"]])
    }

    private static func missingAsset(target: String) -> AvatarAssetFfi {
        AvatarAssetFfi(
            target: target, reference: nil, availability: .missing,
            acquisition: .idle, contentRevision: 0, byteCount: 0
        )
    }

    private static func identity(_ accountIdHex: String, target: String) -> ConversationIdentityFfi {
        ConversationIdentityFfi(
            accountIdHex: accountIdHex, displayName: accountIdHex,
            avatar: .placeholder(stableSeed: accountIdHex, source: .peerFallback),
            hasCachedProfile: true, avatarAsset: missingAsset(target: target)
        )
    }

    private static func presentedRow(groupIdHex: String, pendingConfirmation: Bool) -> PresentedChatRowFfi {
        PresentedChatRowFfi(
            draftVersion: nil,
            preview: .message,
            actions: ChatListRowActionsFfi(
                canMarkRead: false, canMarkUnread: true, canPin: true, canUnpin: false,
                canMute: true, canUnmute: false, canArchive: true, canRestore: false,
                canStartLeave: true, canDeleteLocal: false
            ),
            row: chatListRow(
                groupIdHex: groupIdHex, title: groupIdHex, preview: "", sender: "s", timelineAt: 1,
                pendingConfirmation: pendingConfirmation),
            presentation: ConversationPresentationFfi(
                title: .literal(text: groupIdHex),
                avatar: .placeholder(stableSeed: groupIdHex, source: .group),
                titleSource: .group,
                avatarSource: .group,
                peerId: nil,
                resolution: .cached
            ),
            avatarAsset: nil
        )
    }
}

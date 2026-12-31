import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The Mac keeps local presentation holds separate from MDK’s per-target avatar policy.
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

    private static func encryptedInvitation(_ asset: AvatarAssetFfi) -> ChatAvatarAsset {
        let image = ChatListAvatarFfi(
            imageHashHex: "hash", imageKeyHex: "key", imageNonceHex: "nonce", imageUploadKeyHex: "upload",
            mediaType: "image/png")
        return ChatAvatarAsset(asset, selected: .encryptedGroupImage(image: image, cacheKey: "key"), pending: true)
    }

    @Test func retainedEncryptedInvitationPictureRequiresItsOwnRevealWithoutFetching() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)
        let ready = try Self.readyAvatar(Self.missingAsset(target: "encrypted"), runtime: runtime)
        let payload = try #require(AvatarAssetReads.drawablePayload(runtime.avatarBytes.first))
        func host(_ target: String) -> HostedViewWindow {
            var asset = ready
            asset.target = target
            return HostedViewWindow(
                ProfileImageAvatarView(
                    seed: "invite", initials: "Group", sanitizedPictureURL: nil, localImagePayload: payload,
                    asset: Self.encryptedInvitation(asset), size: 80, isSelected: false
                )
                .environment(\.avatarAssetStore, store),
                size: CGSize(width: 80, height: 80))
        }

        let first = host(ready.target)
        defer { first.close() }
        let held = try #require(await first.steadyDrawing())
        #expect(DrawnPixels.fixturePixels(in: held) == 0)
        first.click(at: CGPoint(x: 40, y: 40))
        #expect(await first.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)

        let second = host(ready.target)
        defer { second.close() }
        #expect(await second.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        let unrelated = host("another-target")
        defer { unrelated.close() }
        let stillHeld = try #require(await unrelated.steadyDrawing())
        #expect(DrawnPixels.fixturePixels(in: stillHeld) == 0)
        #expect(runtime.requestedAvatarTargetBatches.isEmpty)
        #expect(runtime.explicitAvatarRequests.isEmpty)
    }

    @Test func theHandAnswersTheClickInsideTheHeadersOwnButton() async throws {
        // The header avatar sits inside the button that opens Chat Info: a click on the hand loads
        // the invitation's pictures rather than only opening Chat Info.
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)
        var invite = ChatItem(
            id: "invite", title: "Book club", subtitle: "", preview: "", updatedAt: nil,
            avatarSeed: "invite", pictureURL: nil, unreadCount: 0)
        let asset = Self.missingAsset(target: "encrypted-target")
        invite.avatarAsset = Self.encryptedInvitation(asset)
        runtime.avatarAssets = [Self.withAcquisition(asset, .queued)]
        let side = MessagesLayout.conversationHeaderAvatarSize
        let host = HostedViewWindow(
            Button(action: {}) { ConversationToolbarHeaderLabel(chat: invite, subtitle: "3 members") }
                .buttonStyle(.plain)
                .holdingInviteImages(chatID: invite.id, isPendingInvitation: true)
                .frame(width: 300, height: side, alignment: .leading)
                .environment(\.avatarAssetStore, store),
            size: CGSize(width: 300, height: side))
        defer { host.close() }
        _ = await host.steadyDrawing()

        // The title opens Chat Info only.
        host.click(at: CGPoint(x: side + 60, y: side / 2))
        #expect(runtime.requestedAvatarTargetBatches.isEmpty)
        #expect(runtime.explicitAvatarRequests.isEmpty)

        host.click(at: CGPoint(x: side / 2, y: side / 2))
        #expect(await host.settle { store.current(asset).acquisition == .queued })
        let ready = try Self.readyAvatar(asset, runtime: runtime)
        await store.load(assets: [ready])
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.explicitAvatarRequests.map(\.targets) == [[asset.target]])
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

    @Test func visiblePeerUsesAutomaticDemandAndNeverFallsBackToItsURL() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)
        let idle = Self.missingAsset(target: "opaque-dm-target")
        let ready = try Self.readyAvatar(idle, runtime: runtime)
        runtime.avatarAssets = [ready]
        let downloads = AtomicCounter()
        let loader = ProfileImageLoader(
            accountRef: "account",
            download: { _, _, _, _ in
                downloads.increment()
                return Data()
            })
        let host = Self.host(idle, store: store, loader: loader)
        defer { host.close() }
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.requestedAvatarTargetBatches == [[idle.target]])
        #expect(runtime.explicitAvatarRequests.isEmpty)
        #expect(downloads.value == 0)
    }

    @Test func oneClickLoadsOnlyTheHeldTargetAndThePictureSurvivesANewStore() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account-a", runtime: runtime)
        let idle = Self.missingAsset(target: "opaque-inviter")
        let held = Self.withAcquisition(idle, .heldForPolicy)
        let queued = Self.withAcquisition(idle, .queued)
        let ready = try Self.readyAvatar(idle, runtime: runtime)
        runtime.avatarAssets = [held]
        runtime.requestExplicitAvatarAssetsHandler = { _, _ in [queued] }

        // A visible remote image can be held by the reply before any subscription update.
        let host = Self.host(idle, store: store, pending: true)
        defer { host.close() }
        try #require(await host.settle { store.current(idle) == held })
        #expect(runtime.explicitAvatarRequests.isEmpty)
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: 40, y: 40))
        try #require(await host.settle { store.current(idle) == queued })
        let second = Self.host(held, store: store)
        defer { second.close() }
        _ = await second.steadyDrawing()
        second.click(at: CGPoint(x: 40, y: 40))

        // The live conversation projection brings the reference, not the click's reply.
        await store.load(assets: [ready])
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(await second.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.explicitAvatarRequests.map(\.accountRef) == ["account-a"])
        #expect(runtime.explicitAvatarRequests.map(\.targets) == [[idle.target]])

        // No local reveal survives. MDK supplies the retained reference on the next launch.
        let reopened = AvatarAssetStore(accountRef: "account-a", runtime: runtime)
        let revisit = Self.host(ready, store: reopened, pending: true)
        defer { revisit.close() }
        #expect(await revisit.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.readAvatarReferenceBatches == [["retained-ref"], ["retained-ref"]])
        #expect(runtime.explicitAvatarRequests.count == 1)

        let other = AvatarAssetStore(accountRef: "account-b", runtime: runtime)
        let isolated = Self.host(held, store: other)
        defer { isolated.close() }
        let drawing = try #require(await isolated.steadyDrawing())
        #expect(DrawnPixels.fixturePixels(in: drawing) == 0)
        isolated.click(at: CGPoint(x: 40, y: 40))
        #expect(await isolated.settle { other.current(held) == queued })
        #expect(runtime.explicitAvatarRequests.map(\.accountRef) == ["account-a", "account-b"])
    }

    @Test func heldAgainAllowsRetryAndReadsAnImmediatelyReadyReply() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)
        let held = Self.withAcquisition(Self.missingAsset(target: "member-target"), .heldForPolicy)
        let fetching = Self.withAcquisition(held, .fetching)
        let ready = try Self.readyAvatar(held, runtime: runtime)
        runtime.avatarAssets = [fetching]
        let host = Self.host(held, store: store)
        defer { host.close() }
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: 40, y: 40))
        try #require(await host.settle { store.current(held) == fetching })
        await store.load(assets: [held])
        runtime.avatarAssets = [ready]
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: 40, y: 40))
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.explicitAvatarRequests.map(\.targets) == [[held.target], [held.target]])
    }

    @Test func blockedPeerNeverOffersAnExplicitRequest() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)
        let idle = Self.missingAsset(target: "opaque-peer")
        let blocked = Self.withAcquisition(idle, .heldForBlockedAccount)
        runtime.avatarAssets = [blocked]
        let host = Self.host(idle, store: store, pending: true)
        defer { host.close() }
        try #require(await host.settle { store.current(idle) == blocked })
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: 40, y: 40))

        let known = Self.host(
            Self.withAcquisition(idle, .heldForPolicy), store: AvatarAssetStore(accountRef: "b", runtime: runtime),
            policy: MediaAutoDownloadPolicy(blockedAccountIDs: ["peer"]))
        defer { known.close() }
        _ = await known.steadyDrawing()
        known.click(at: CGPoint(x: 40, y: 40))
        #expect(runtime.requestedAvatarTargetBatches == [[idle.target]])
        #expect(runtime.explicitAvatarRequests.isEmpty)
    }

    private static func host(
        _ asset: AvatarAssetFfi, store: AvatarAssetStore, pending: Bool = false,
        policy: MediaAutoDownloadPolicy = .unrestricted, loader: ProfileImageLoader = .shared
    ) -> HostedViewWindow {
        let url = "https://pictures.example/avatar.png"
        return HostedViewWindow(
            ProfileImageAvatarView(
                seed: "peer", initials: "Person", sanitizedPictureURL: URL(string: url),
                asset: ChatAvatarAsset(
                    asset, selected: .remoteImage(url: url, cacheKey: "cache-key"), pending: pending),
                size: 80, isSelected: false, loader: loader
            )
            .holdingInviteImages(chatID: "chat", isPendingInvitation: pending)
            .environment(\.mediaAutoDownloadPolicy, policy)
            .environment(\.avatarAssetStore, store)
            .environment(\.inviteImageReveals, InviteImageReveals()),
            size: CGSize(width: 80, height: 80))
    }

    private static func withAcquisition(
        _ asset: AvatarAssetFfi, _ acquisition: AvatarAcquisitionStateFfi
    ) -> AvatarAssetFfi {
        var result = asset
        result.acquisition = acquisition
        return result
    }

    private static func readyAvatar(_ asset: AvatarAssetFfi, runtime: FakeMarmotRuntime) throws -> AvatarAssetFfi {
        let png = try #require(DrawnPixels.fixturePNG(side: 64))
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "retained-ref", availability: .ready, contentRevision: 1, byteCount: UInt64(png.count),
                deferred: false, bytes: png, mediaType: "image/png", width: 64, height: 64)
        ]
        return AvatarAssetFfi(
            target: asset.target, reference: "retained-ref", availability: .ready,
            acquisition: .idle, contentRevision: 1, byteCount: UInt64(png.count))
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
}

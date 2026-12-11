import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// A pending invitation's pictures (its group image, the inviter's and members' profile pictures)
/// are chosen by whoever sent it, so they are neither decoded nor requested until the user clicks.
@MainActor
struct InviteImageHoldTests {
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

        await store.load(assets: [ready, missing], requestsMissing: false)

        // Asking MDK for a missing avatar is what fetches it from the sender's server.
        #expect(runtime.requestedAvatarTargetBatches.isEmpty)
        #expect(store.bytesByReference["ready-ref"]?.bytes == Data([1]))
    }
}

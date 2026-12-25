import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Deleting a chat promises that nothing of it stays on this Mac. MDK deletes what it stored and
/// leaves the app's own decrypted copies of the chat's photos and files to the app.
@MainActor
struct ChatDeletionTests: CachedMediaTestSupport {
    /// The same photo may be in another chat, and in another profile's copy of this one.
    @Test func aDeletedChatsPhotosLeaveTheCacheAndNoOthers() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        let otherProfile = try #require(workspace.signedInAccounts.first { $0.id != account.id })
        let deleted = await cachePhoto(0xab, of: account, in: cache)
        let inAnotherChat = await cachePhoto(0xab, of: account, groupIdHex: "another", in: cache)
        let ofAnotherProfile = await cachePhoto(0xab, of: otherProfile, in: cache)

        await workspace.deleteGroupLocally(groupIdHex: "group")

        #expect(runtime.locallyDeletedGroupIds == ["group"])
        #expect(await cache.cachedDownload(for: deleted) == nil)
        #expect(await cache.cachedDownload(for: inAnotherChat) != nil)
        #expect(await cache.cachedDownload(for: ofAnotherProfile) != nil)
    }

    @Test func aChatThatCouldNotBeDeletedKeepsItsPhotos() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        let photo = await cachePhoto(0xab, of: account, in: cache)
        runtime.deleteGroupLocalFailingIds = ["group"]

        await workspace.deleteGroupLocally(groupIdHex: "group")

        #expect(await cache.cachedDownload(for: photo) != nil)
    }

    /// A download goes on after its chat was closed, and would write the photo back.
    @Test func aDownloadStillRunningDoesNotPutADeletedChatsPhotoBack() async throws {
        let (workspace, runtime, cache) = await launched()
        let (photo, load) = try await startDownload(in: workspace, on: runtime)
        workspace.selection = nil

        await workspace.deleteGroupLocally(groupIdHex: "group")
        runtime.releaseMediaDownloadGate()
        await load.value
        #expect(
            await waitFor {
                workspace.mediaDiskStoreTasks.isEmpty && !workspace.mediaAttachmentDownloads.contains(photo)
            })

        #expect(await cache.cachedDownload(for: photo) == nil)
    }

    /// Chat Info → Delete Local Group asks MDK itself.
    @Test func aGroupDeletedInItsInfoIsReported() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroup(messageGroup())
        var reported: [String] = []
        let scope = AccountScope(
            account: AccountItem.samples[0], runtime: runtime, chatWasDeleted: { reported.append($0) })

        _ = try await scope.safetyModel(groupIdHex: "group").forgetLocally()

        #expect(runtime.forgottenGroupIDs == ["group"])
        #expect(reported == ["group"])
    }
}

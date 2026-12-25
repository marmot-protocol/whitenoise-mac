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

    /// A photo is written to the cache once MDK has it, which it can say after the chat was deleted.
    @Test func aPhotoStillBeingSentIsNotKeptAfterItsChatIsDeleted() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        workspace.selection = .chat("group")
        let draftKey = try #require(workspace.selectedComposerDraftKey)
        await runtime.uploadReleaseGate.hold("photo.png")
        workspace.appendPendingMediaAttachment(
            PendingMediaAttachment(fileName: "photo.png", mediaType: "image/png", data: Data("photo".utf8), dim: nil),
            for: draftKey)
        await workspace.sendDraft()
        let send = try #require(workspace.pendingOutgoingMediaSendTasks.values.first)
        #expect(await waitFor { runtime.uploadMediaCallCount == 1 })

        await ChatDeletion.removeMedia(of: "group", accountId: account.id, in: workspace)
        await runtime.uploadReleaseGate.release("photo.png")
        await send.value

        let sent = try #require(runtime.sentMediaAttachments.first?.attachments.first)
        let photo = MessageMediaDiskCacheKey(accountId: account.id, groupIdHex: "group", reference: sent)
        #expect(await cache.cachedDownload(for: photo) == nil)
    }

    /// MarmotKit's calls throw when what they were sending is cancelled, as it is when its chat goes.
    @Test(arguments: ["text", "photo"]) func aSendCancelledWithItsChatIsNoError(_ sending: String) async throws {
        let (workspace, runtime, _) = await launched()
        workspace.selection = .chat("group")
        let draftKey = try #require(workspace.selectedComposerDraftKey)
        runtime.sendTextError = CancellationError()
        runtime.sendMediaAttachmentsError = CancellationError()
        runtime.messageActionGateEnabled = true
        if sending == "text" {
            workspace.draftText = "On my way"
        } else {
            workspace.appendPendingMediaAttachment(
                PendingMediaAttachment(
                    fileName: "photo.png", mediaType: "image/png", data: Data("photo".utf8), dim: nil),
                for: draftKey)
        }
        await workspace.sendDraft()
        let tasks = Array(workspace.outgoingTextSendTasks.values) + workspace.pendingOutgoingMediaSendTasks.values
        let send = try #require(tasks.first)
        await runtime.messageActionGate.waitUntilReached()

        await workspace.deleteGroupLocally(groupIdHex: "group")
        runtime.messageActionGate.release()
        await send.value

        #expect(runtime.locallyDeletedGroupIds == ["group"])
        #expect(workspace.lastError == nil)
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

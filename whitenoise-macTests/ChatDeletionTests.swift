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
        let send = try #require(workspace.outgoingMessages.attempts.values.first)
        #expect(await waitFor { runtime.uploadMediaCallCount == 1 })

        await ChatDeletion.cleanUp(after: "group", accountId: account.id, in: workspace)
        await runtime.uploadReleaseGate.release("photo.png")
        await send.value

        #expect(await cache.footprint().entryCount == 0)
    }

    /// Its row is gone with the chat, so there is nothing to say about a send that MarmotKit refuses or
    /// that was cancelled.
    @Test(arguments: ["text", "photo"])
    func aSendThatFailsAfterItsChatIsDeletedIsNoError(_ sending: String) async throws {
        let (workspace, runtime, _) = await launched()
        let account = try #require(workspace.activeAccount)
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
        let send = try #require(workspace.outgoingMessages.attempts.values.first)
        await runtime.messageActionGate.waitUntilReached()

        await ChatDeletion.cleanUp(after: "group", accountId: account.id, in: workspace)
        runtime.messageActionGate.release()
        await send.value

        #expect(workspace.lastError == nil)
    }

    // MARK: Auto-Read

    /// Both profiles are in the chat and have Auto-Read on for it. Only the one that deleted it forgets.
    @Test(arguments: [true, false])
    func aDeleteFinishingInAnotherProfileForgetsOnlyItsOwnAutoReadChoice(succeeds: Bool) async throws {
        let (workspace, runtime, _) = await launched()
        let account = try #require(workspace.activeAccount)
        let otherProfile = try #require(workspace.signedInAccounts.first { $0.id != account.id })
        let store = try autoReadStore(on: runtime, for: [account, otherProfile])
        let scope = AccountScope(account: account, runtime: runtime)
        let otherScope = AccountScope(account: otherProfile, runtime: runtime)
        if !succeeds { runtime.deleteGroupLocalFailingIds = ["group"] }
        runtime.groupMutationGateEnabled = true

        let delete = Task { await workspace.deleteGroupLocally(groupIdHex: "group") }
        #expect(await waitFor { runtime.didReachGroupMutationGate })
        workspace.selectAccount(otherProfile)
        #expect(workspace.activeAccountId == otherProfile.id)
        runtime.releaseGroupMutationGate()
        await delete.value

        let expected: Set<String> = succeeds ? ["other"] : ["group", "other"]
        #expect(try store.load(forAccountId: account.id) == expected)
        #expect(scope.readAloud.autoReadGroupIds == expected)
        #expect(try store.load(forAccountId: otherProfile.id) == ["group", "other"])
        #expect(otherScope.readAloud.autoReadGroupIds == ["group", "other"])
    }

    @Test func aDeletedChatsAutoReadChoiceIsForgottenWhenTheChatsCannotBeReadAgain() async throws {
        let (workspace, runtime, _) = await launched()
        let account = try #require(workspace.activeAccount)
        let store = try autoReadStore(on: runtime, for: [account])
        let scope = AccountScope(account: account, runtime: runtime)
        runtime.presentedChatListError = FakeMarmotRuntimeError.unused

        await workspace.deleteGroupLocally(groupIdHex: "group")
        // The list is the one from before the delete.
        #expect(workspace.activeChats.contains { $0.id == "group" })
        // The open account does not write the choice back with its next one.
        scope.readAloud.setAutoRead(true, groupIdHex: "third")

        #expect(try store.load(forAccountId: account.id) == ["other", "third"])
    }

    private func autoReadStore(
        on runtime: FakeMarmotRuntime, for accounts: [AccountItem]
    ) throws -> ReadAloudAutoReadFileStore {
        let store = ReadAloudAutoReadFileStore(storageRootPath: runtime.storageRootPath)
        for account in accounts { try store.write(["group", "other"], forAccountId: account.id) }
        return store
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

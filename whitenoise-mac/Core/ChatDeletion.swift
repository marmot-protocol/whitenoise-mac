//
//  ChatDeletion.swift
//  whitenoise-mac
//
//  Deleting a chat from this Mac. MDK deletes what it stored and leaves the app's own copies of the
//  chat's photos and files to the app.
//

import Foundation

@MainActor
enum ChatDeletion {
    /// Deletes a chat and what the app keeps of it.
    static func delete(
        in workspace: WorkspaceState,
        client: any MarmotRuntime,
        accountId: String,
        accountRef: String,
        groupIdHex: String
    ) async throws {
        _ = try await client.deleteGroupLocal(accountRef: accountRef, groupIdHex: groupIdHex)
        await removeMedia(of: groupIdHex, accountId: accountId, in: workspace)
    }

    /// Removes the app's decrypted copies of a deleted chat's photos and files, whichever profile is
    /// open by then.
    static func removeMedia(of groupIdHex: String, accountId: String, in workspace: WorkspaceState) async {
        workspace.cancelMediaDownloads { $0.accountId == accountId && $0.groupIdHex == groupIdHex }
        // A photo still being sent is written to the cache once MDK has it.
        workspace.cancelPendingOutgoingMediaSends(for: .init(accountId: accountId, chatId: groupIdHex))
        await workspace.mediaDiskCache.purgeChat(groupIdHex, accountId: accountId)
        await workspace.refreshMediaCacheFootprint()
    }
}

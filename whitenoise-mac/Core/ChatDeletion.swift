//
//  ChatDeletion.swift
//  whitenoise-mac
//
//  Deleting a chat from this Mac. MDK deletes what it stored and leaves to the app what the app holds:
//  its copies of the chat's photos and files, its notifications, its translation and Auto-Read choices, and
//  messages still being sent.
//

import Combine
import Foundation

/// A chat deleted from this Mac. Whoever holds something of it in memory for the account that deleted
/// it listens for this and drops it. A failed delete is never announced.
nonisolated struct DeletedChat: Equatable, Sendable {
    let accountId: String
    let groupIdHex: String

    private static let notificationName = Notification.Name("chatWasDeleted")
    private static let userInfoKey = "deletion"

    /// Reaches every listener for the same runtime before it returns.
    func announce(from runtime: any MarmotRuntime) {
        NotificationCenter.default.post(
            name: Self.notificationName, object: runtime as AnyObject, userInfo: [Self.userInfoKey: self])
    }

    static func announcements(from runtime: any MarmotRuntime) -> AnyPublisher<DeletedChat, Never> {
        NotificationCenter.default.publisher(for: notificationName, object: runtime as AnyObject)
            .compactMap { $0.userInfo?[userInfoKey] as? DeletedChat }
            .eraseToAnyPublisher()
    }
}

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
        await cleanUp(after: groupIdHex, accountId: accountId, in: workspace)
    }

    /// Ends what was still being sent to a deleted chat, and removes the app's decrypted copies of its
    /// photos and files, and its notifications, whichever profile is open by then.
    static func cleanUp(after groupIdHex: String, accountId: String, in workspace: WorkspaceState) async {
        let sends = WorkspaceState.ComposerDraftKey(accountId: accountId, chatId: groupIdHex)
        // First, because a photo being sent is written to the cache once MDK has it.
        workspace.outgoingMessages.remove { chat, _ in chat == sends }
        workspace.cancelMediaDownloads { $0.accountId == accountId && $0.groupIdHex == groupIdHex }
        if let client = workspace.client {
            MessageTranslationSettingsFileStore.forgetChat(
                groupIdHex, accountId: accountId, storageRootPath: client.storageRootPath)
            ReadAloudAutoReadFileStore.forgetChat(
                groupIdHex, accountId: accountId, storageRootPath: client.storageRootPath)
            DeletedChat(accountId: accountId, groupIdHex: groupIdHex).announce(from: client)
        }
        await workspace.mediaDiskCache.purgeChat(groupIdHex, accountId: accountId)
        await workspace.refreshMediaCacheFootprint()
        if let account = workspace.accounts.first(where: { $0.id == accountId }) {
            await workspace.localNotificationCenter.removeNotifications(
                forAccountIdHexes: [account.accountIdHex], groupIdHexes: [groupIdHex], includingIdentifiers: [])
        }
    }
}

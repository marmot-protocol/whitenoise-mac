//
//  ChatNotificationActions.swift
//  whitenoise-mac
//
//  Coordinates per-chat notification mode changes (`All`, `Only Direct Mentions`, `Mute`)
//  between the local `ChatNotificationModeStore` and MDK's `clearChatMuted` / `setChatMuted`.
//

import Foundation

/// Coordinates user changes to a chat's local notification mode and MDK mute state.
@MainActor
enum ChatNotificationActions {
    static func selectAll(
        chat: ChatItem,
        workspace: WorkspaceState,
        notificationModes: AccountChatNotificationModes?
    ) async {
        await apply(mode: .all, chat: chat, workspace: workspace, notificationModes: notificationModes)
    }

    static func selectDirectMentionsOnly(
        chat: ChatItem,
        workspace: WorkspaceState,
        notificationModes: AccountChatNotificationModes?
    ) async {
        await apply(
            mode: .directMentionsOnly,
            chat: chat,
            workspace: workspace,
            notificationModes: notificationModes
        )
    }

    static func mute(
        chat: ChatItem,
        duration: TimeInterval?,
        workspace: WorkspaceState
    ) async {
        await workspace.setChatMuted(chat, duration: duration)
    }

    static func unmute(
        chat: ChatItem,
        workspace: WorkspaceState
    ) async {
        await workspace.clearChatMuted(chat)
    }

    private static func apply(
        mode: ChatNotificationMode,
        chat: ChatItem,
        workspace: WorkspaceState,
        notificationModes: AccountChatNotificationModes?
    ) async {
        guard let activeAccount = workspace.activeAccount else { return }
        let accountId = activeAccount.id
        let accountRef = activeAccount.accountRef
        let accountIdHex = activeAccount.accountIdHex
        let normalizedAccount = ChatNotificationModeStore.normalized(accountIdHex)

        if !chat.muted {
            if let notificationModes, notificationModes.accountIdHex == normalizedAccount {
                notificationModes.setMode(mode, groupIdHex: chat.id)
            } else {
                ChatNotificationModeStore(storageRootPath: workspace.client?.storageRootPath).setMode(
                    mode,
                    accountIdHex: accountIdHex,
                    groupIdHex: chat.id
                )
            }
            return
        }

        guard let client = workspace.client, !workspace.isMutatingChatPreferences(chat) else { return }
        let storageRootPath = client.storageRootPath
        workspace.mutatingChatPreferenceIds.insert(chat.id)
        defer { workspace.mutatingChatPreferenceIds.remove(chat.id) }

        do {
            _ = try await FFIExecutor.run {
                try client.clearChatMuted(accountRef: accountRef, groupIdHex: chat.id)
            }
            // Do not repopulate persisted state if the runtime was replaced/wiped or the
            // originating account was removed, signed out, or unlinked while unmute was in flight.
            guard let currentClient = workspace.client,
                (currentClient as AnyObject) === (client as AnyObject),
                workspace.accounts.contains(where: { $0.id == accountId && !$0.signedOut && !$0.unlinked })
            else { return }

            if workspace.activeAccountId == accountId,
                let notificationModes,
                notificationModes.accountIdHex == normalizedAccount
            {
                notificationModes.setMode(mode, groupIdHex: chat.id)
                await workspace.reloadChats(forceFreshSnapshot: true)
            } else {
                // Switching active accounts while `clearChatMuted` was suspended must still persist
                // the selected mode for the originating account because MDK already unmuted it.
                ChatNotificationModeStore(storageRootPath: storageRootPath).setMode(
                    mode,
                    accountIdHex: accountIdHex,
                    groupIdHex: chat.id
                )
                if workspace.activeAccountId == accountId {
                    await workspace.reloadChats(forceFreshSnapshot: true)
                }
            }
        } catch {
            guard workspace.activeAccountId == accountId else { return }
            let message = UserFacingError.message(for: error)
            workspace.lastError = message
            workspace.setBackgroundStatus(message)
        }
    }
}

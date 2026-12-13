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
        store: ChatNotificationModeStore
    ) async {
        await apply(mode: .all, chat: chat, workspace: workspace, store: store)
    }

    static func selectDirectMentionsOnly(
        chat: ChatItem,
        workspace: WorkspaceState,
        store: ChatNotificationModeStore
    ) async {
        await apply(mode: .directMentionsOnly, chat: chat, workspace: workspace, store: store)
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
        store: ChatNotificationModeStore
    ) async {
        guard let activeAccount = workspace.activeAccount else { return }
        if !chat.muted {
            store.setMode(mode, accountIdHex: activeAccount.accountIdHex, groupIdHex: chat.id)
            return
        }

        guard let client = workspace.client, !workspace.isMutatingChatPreferences(chat) else { return }
        let accountId = activeAccount.id
        let accountRef = activeAccount.accountRef
        let accountIdHex = activeAccount.accountIdHex
        workspace.mutatingChatPreferenceIds.insert(chat.id)
        defer { workspace.mutatingChatPreferenceIds.remove(chat.id) }

        do {
            _ = try await FFIExecutor.run {
                try client.clearChatMuted(accountRef: accountRef, groupIdHex: chat.id)
            }
            guard workspace.activeAccountId == accountId else { return }
            store.setMode(mode, accountIdHex: accountIdHex, groupIdHex: chat.id)
            await workspace.reloadChats(forceFreshSnapshot: true)
        } catch {
            guard workspace.activeAccountId == accountId else { return }
            let message = UserFacingError.message(for: error)
            workspace.lastError = message
            workspace.setBackgroundStatus(message)
        }
    }
}

//
//  WorkspaceState+HiddenMessages.swift
//  whitenoise-mac
//
//  "Delete From This Device" — a local, per-account/group set of hidden message ids. Hiding publishes
//  nothing; the ids are filtered from the timeline projection so a hide survives reprojection
//  and restart, and persisted in protected, backup-excluded per-chat files.
//

import Foundation
import OSLog

private let hiddenMessageLogger = Logger(subsystem: "com.whitenoise.storage", category: "HiddenMessages")

@MainActor
extension WorkspaceState {
    static let hiddenMessagesDefaultsKey = AppPreferencesStore.Key.legacyHiddenMessages

    private func hiddenMessagesScope(accountId: String, groupIdHex: String) -> HiddenMessageScope {
        HiddenMessageScope(accountId: accountId, groupIdHex: groupIdHex)
    }

    func loadHiddenMessages() {
        guard let hiddenMessageStore else { return }
        do {
            hiddenMessageIdsByChat = try hiddenMessageStore.loadAll()
        } catch {
            hiddenMessageLogger.error(
                "Failed to load protected hidden-message state: \(error.localizedDescription, privacy: .public)")
        }

        guard let legacy = preferences.legacyHiddenMessages else { return }

        var migrationSucceeded = true
        for (key, messageIds) in legacy {
            let components = key.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            guard components.count == 2 else {
                migrationSucceeded = false
                continue
            }
            let scope = HiddenMessageScope(accountId: String(components[0]), groupIdHex: String(components[1]))
            hiddenMessageIdsByChat[scope, default: []].formUnion(messageIds)
            do {
                try hiddenMessageStore.write(hiddenMessageIdsByChat[scope] ?? [], for: scope)
            } catch {
                migrationSucceeded = false
                hiddenMessageLogger.error(
                    "Failed to migrate hidden-message state: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        if migrationSucceeded {
            preferences.clearLegacyHiddenMessages()
        }
    }

    private func persistHiddenMessages(for scope: HiddenMessageScope) {
        guard let hiddenMessageStore else { return }
        do {
            if let ids = hiddenMessageIdsByChat[scope], !ids.isEmpty {
                try hiddenMessageStore.write(ids, for: scope)
            } else {
                try hiddenMessageStore.remove(for: scope)
            }
        } catch {
            hiddenMessageLogger.error(
                "Failed to persist hidden-message state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func hiddenMessageIds(accountId: String, groupIdHex: String) -> Set<String> {
        hiddenMessageIdsByChat[hiddenMessagesScope(accountId: accountId, groupIdHex: groupIdHex)] ?? []
    }

    /// Hide `messageIds` of one chat locally: record them, persist, and drop them from the live
    /// window immediately. A selection takes one write of the hidden set and one transcript
    /// projection, not one per message.
    func hideMessageLocally(accountId: String, groupIdHex: String, messageIds: some Collection<String>) {
        // A bulk Delete From This Device hides only after awaiting the selection's failed-send discards, and
        // the account may have been removed meanwhile; its hidden sets are already purged, so a
        // write now would leave a file behind that hides these messages if the account is added
        // again. Checked against the account list, not `activeAccountId`: an account merely
        // switched away from keeps its hide.
        guard accounts.contains(where: { $0.id == accountId }) else { return }
        let scope = hiddenMessagesScope(accountId: accountId, groupIdHex: groupIdHex)
        var ids = hiddenMessageIdsByChat[scope] ?? []
        let newlyHidden = Set(messageIds.filter { ids.insert($0).inserted })
        guard !newlyHidden.isEmpty else { return }
        hiddenMessageIdsByChat[scope] = ids
        persistHiddenMessages(for: scope)

        // The hide is this account's for good, but the open transcript is only its own while it is
        // still active: a bulk delete hides after awaiting its retractions, and another account
        // switched to in the meantime may have the same group open.
        guard activeAccountId == accountId, let store = messageTimelineStores[groupIdHex] else { return }
        let paging = timelinePagingByChat[groupIdHex] ?? .empty
        _ = store.applyProjection(
            upserts: [],
            removals: newlyHidden,
            editMutations: [],
            anchoredToNewest: !paging.hasMoreAfter,
            windowLimit: Self.timelineWindowLimit
        )
        selectedChatRevision &+= 1
    }

    /// Drop locally-hidden messages from a full window replacement (initial load, pagination,
    /// runtime re-window), so a hide survives every projection route, chat switch, and cold start.
    func filterHiddenMessages(_ messages: [MessageItem], groupIdHex: String) -> [MessageItem] {
        guard let activeAccountId else { return messages }
        let hidden = hiddenMessageIds(accountId: activeAccountId, groupIdHex: groupIdHex)
        guard !hidden.isEmpty else { return messages }
        return messages.filter { !hidden.contains($0.id) }
    }

    /// Forget the hidden set for a chat once it is removed, mirroring the per-chat caches.
    func purgeHiddenMessages(accountId: String, groupIdHex: String) {
        let scope = hiddenMessagesScope(accountId: accountId, groupIdHex: groupIdHex)
        hiddenMessageIdsByChat[scope] = nil
        persistHiddenMessages(for: scope)
    }

    /// Forget every hidden set for an account (account removal / full local wipe).
    func purgeHiddenMessages(accountId: String) {
        let scopes = hiddenMessageIdsByChat.keys.filter { $0.accountId == accountId }
        for scope in scopes {
            hiddenMessageIdsByChat[scope] = nil
            persistHiddenMessages(for: scope)
        }
    }

    /// Forget all hidden sets — part of the "Delete All Local Data" reset.
    func clearAllHiddenMessages() {
        hiddenMessageIdsByChat = [:]
        do {
            try hiddenMessageStore?.removeAll()
            preferences.clearLegacyHiddenMessages()
        } catch {
            hiddenMessageLogger.error(
                "Failed to clear hidden-message state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}

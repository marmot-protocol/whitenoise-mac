//
//  ChatNotificationModeStore.swift
//  whitenoise-mac
//
//  Per-account, per-conversation local notification delivery modes (`All` vs `Only Direct Mentions`),
//  stored independently of MDK's durable/timed mute state (`ChatNotificationSettingsFfi`).
//

import Foundation
import MarmotKit
import OSLog
import Observation

private nonisolated let chatNotificationModeLogger = Logger(
    subsystem: "com.whitenoise.storage",
    category: "ChatNotificationModes"
)

/// How local macOS banners treat an unmuted conversation.
///
/// Active whole-chat and timed mutes continue to live in MDK (`setChatMuted` / `clearChatMuted`),
/// so muting a chat preserves its saved `ChatNotificationMode` underneath and unmuting restores it.
nonisolated enum ChatNotificationMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case all
    case directMentionsOnly
}

/// Pure notification delivery gate for `ChatNotificationMode`.
nonisolated enum ChatNotificationPolicy {
    /// Returns `true` when `update` satisfies `mode`.
    ///
    /// Under `.directMentionsOnly`, only direct mentions (`isMention && !isFromSelf`) and
    /// membership/invitation boundary events (`.removedFromGroup`, `.groupInvite`) remain eligible
    /// for downstream delivery checks (account settings, active-chat visibility, archive/invite
    /// privacy, permission authorization, and revocation).
    static func shouldPost(update: NotificationUpdateFfi, mode: ChatNotificationMode) -> Bool {
        switch mode {
        case .all:
            return true
        case .directMentionsOnly:
            switch update.trigger {
            case .newMessage:
                return update.isMention && !update.isFromSelf
            case .groupInvite, .removedFromGroup:
                return true
            case .madeAdmin, .removedAsAdmin:
                return false
            @unknown default:
                return update.isMention && !update.isFromSelf
            }
        }
    }
}

/// Persistence backend for per-account, per-conversation `ChatNotificationMode` preferences.
///
/// Each account's set of `.directMentionsOnly` group IDs is stored in a separate
/// `ProtectedLocalMetadataFileStore` record keyed by normalized `accountIdHex`. The store holds
/// no shared multi-account observable cache in memory; `AccountScope` owns the active account's
/// `@Observable` `AccountChatNotificationModes` instance and discards it on account switches.
nonisolated final class ChatNotificationModeStore {
    private struct Record: Codable {
        let version: Int
        let accountIdHex: String
        var directMentionsOnlyGroupIds: [String]
    }

    private static let directoryName = "Chat Notification Modes"
    private static let currentVersion = 1

    private let records: ProtectedLocalMetadataFileStore<Record>?

    /// Creates a non-persisting store for previews and pre-bootstrap states.
    init() {
        records = nil
    }

    init(fileManager: FileManager = .default, directoryURL: URL) {
        records = ProtectedLocalMetadataFileStore(
            directoryName: Self.directoryName,
            fileManager: fileManager,
            directoryURL: directoryURL
        )
    }

    convenience init(fileManager: FileManager = .default, storageRootPath: String?) {
        if let storageRootPath, !storageRootPath.isEmpty {
            self.init(
                fileManager: fileManager,
                directoryURL: URL(fileURLWithPath: storageRootPath, isDirectory: true)
                    .appendingPathComponent(Self.directoryName, isDirectory: true)
            )
        } else {
            self.init()
        }
    }

    func directMentionsOnlyGroupIds(forAccountIdHex accountIdHex: String) -> Set<String> {
        let account = Self.normalized(accountIdHex)
        guard !account.isEmpty, let records else { return [] }
        do {
            let decoded = try records.loadAll()
            var groups: Set<String> = []
            for record in decoded where Self.normalized(record.accountIdHex) == account {
                groups.formUnion(record.directMentionsOnlyGroupIds.map(Self.normalized).filter { !$0.isEmpty })
            }
            return groups
        } catch {
            chatNotificationModeLogger.error(
                "Failed to load chat notification modes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return []
        }
    }

    func mode(accountIdHex: String, groupIdHex: String) -> ChatNotificationMode {
        let group = Self.normalized(groupIdHex)
        guard !group.isEmpty else { return .all }
        return directMentionsOnlyGroupIds(forAccountIdHex: accountIdHex).contains(group)
            ? .directMentionsOnly : .all
    }

    func setMode(_ mode: ChatNotificationMode, accountIdHex: String, groupIdHex: String) {
        let account = Self.normalized(accountIdHex)
        let group = Self.normalized(groupIdHex)
        guard !account.isEmpty, !group.isEmpty else { return }

        var groupIds = directMentionsOnlyGroupIds(forAccountIdHex: account)
        switch mode {
        case .all:
            guard groupIds.remove(group) != nil else { return }
        case .directMentionsOnly:
            guard groupIds.insert(group).inserted else { return }
        }
        persist(groupIds: groupIds, forAccountIdHex: account)
    }

    func clear(accountIdHex: String) {
        let account = Self.normalized(accountIdHex)
        guard !account.isEmpty, let records else { return }
        do {
            try records.remove(forKey: account)
        } catch {
            chatNotificationModeLogger.error(
                "Failed to remove chat notification modes for account: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    func removeAll() {
        guard let records else { return }
        do {
            try records.removeAll()
        } catch {
            chatNotificationModeLogger.error(
                "Failed to remove all chat notification modes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    private func persist(groupIds: Set<String>, forAccountIdHex account: String) {
        guard let records else { return }
        do {
            if groupIds.isEmpty {
                try records.remove(forKey: account)
            } else {
                let record = Record(
                    version: Self.currentVersion,
                    accountIdHex: account,
                    directMentionsOnlyGroupIds: groupIds.sorted()
                )
                try records.write(record, forKey: account)
            }
        } catch {
            chatNotificationModeLogger.error(
                "Failed to persist chat notification modes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    static func normalized(_ identifier: String) -> String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Scope-owned observable notification-mode state for a single active account.
///
/// Owned by `AccountScope` so switching profiles, signing out, or deleting an account tears
/// down its in-memory state cleanly without a shared multi-account registry.
@MainActor
@Observable
final class AccountChatNotificationModes {
    let accountIdHex: String
    private(set) var directMentionsOnlyGroupIds: Set<String>
    @ObservationIgnored private let store: ChatNotificationModeStore

    init(accountIdHex: String, store: ChatNotificationModeStore = ChatNotificationModeStore()) {
        let normalizedAccount = ChatNotificationModeStore.normalized(accountIdHex)
        self.accountIdHex = normalizedAccount
        self.store = store
        self.directMentionsOnlyGroupIds = store.directMentionsOnlyGroupIds(forAccountIdHex: normalizedAccount)
    }

    convenience init(accountIdHex: String, storageRootPath: String?) {
        self.init(accountIdHex: accountIdHex, store: ChatNotificationModeStore(storageRootPath: storageRootPath))
    }

    func mode(for groupIdHex: String) -> ChatNotificationMode {
        let group = ChatNotificationModeStore.normalized(groupIdHex)
        guard !group.isEmpty else { return .all }
        return directMentionsOnlyGroupIds.contains(group) ? .directMentionsOnly : .all
    }

    func setMode(_ mode: ChatNotificationMode, groupIdHex: String) {
        let group = ChatNotificationModeStore.normalized(groupIdHex)
        guard !accountIdHex.isEmpty, !group.isEmpty else { return }
        switch mode {
        case .all:
            guard directMentionsOnlyGroupIds.remove(group) != nil else { return }
        case .directMentionsOnly:
            guard directMentionsOnlyGroupIds.insert(group).inserted else { return }
        }
        store.setMode(mode, accountIdHex: accountIdHex, groupIdHex: group)
    }
}

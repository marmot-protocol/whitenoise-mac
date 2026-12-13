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

/// Observable, backup-excluded store of per-chat `ChatNotificationMode` preferences partitioned by
/// owning `accountIdHex`.
@MainActor
@Observable
final class ChatNotificationModeStore {
    private struct Record: Codable {
        let version: Int
        let accountIdHex: String
        var directMentionsOnlyGroupIds: [String]
    }

    private static let directoryName = "Chat Notification Modes"
    private static let currentVersion = 1
    private static let storesByRuntime = NSMapTable<AnyObject, ChatNotificationModeStore>.weakToStrongObjects()

    @ObservationIgnored private let records: ProtectedLocalMetadataFileStore<Record>?
    @ObservationIgnored private var loaded = false
    private var directMentionsOnlyByAccountIdHex: [String: Set<String>] = [:]

    /// Returns the shared observable store bound to `runtime`'s lifetime and `storageRootPath`.
    /// Pre-bootstrap callers (`runtime == nil`) receive a non-persisting in-memory store so previews
    /// and unbootstrapped workspaces never touch the user's Application Support directory.
    static func store(for runtime: (any MarmotRuntime)?) -> ChatNotificationModeStore {
        guard let runtime else {
            return ChatNotificationModeStore()
        }
        let key = runtime as AnyObject
        if let existing = storesByRuntime.object(forKey: key) {
            return existing
        }
        let store = ChatNotificationModeStore(storageRootPath: runtime.storageRootPath)
        storesByRuntime.setObject(store, forKey: key)
        return store
    }

    /// Creates a non-persisting in-memory store for previews and unbootstrapped workspaces.
    init() {
        records = nil
        loaded = true
    }

    init(fileManager: FileManager = .default, directoryURL: URL) {
        records = ProtectedLocalMetadataFileStore(
            directoryName: Self.directoryName,
            fileManager: fileManager,
            directoryURL: directoryURL
        )
    }

    convenience init(fileManager: FileManager = .default, storageRootPath: String) {
        self.init(
            fileManager: fileManager,
            directoryURL: URL(fileURLWithPath: storageRootPath, isDirectory: true)
                .appendingPathComponent(Self.directoryName, isDirectory: true)
        )
    }

    func mode(accountIdHex: String, groupIdHex: String) -> ChatNotificationMode {
        let account = Self.normalized(accountIdHex)
        let group = Self.normalized(groupIdHex)
        guard !account.isEmpty, !group.isEmpty else { return .all }
        loadIfNeeded()
        return directMentionsOnlyByAccountIdHex[account]?.contains(group) == true ? .directMentionsOnly : .all
    }

    func setMode(_ mode: ChatNotificationMode, accountIdHex: String, groupIdHex: String) {
        let account = Self.normalized(accountIdHex)
        let group = Self.normalized(groupIdHex)
        guard !account.isEmpty, !group.isEmpty else { return }
        loadIfNeeded()

        var groupIds = directMentionsOnlyByAccountIdHex[account] ?? []
        switch mode {
        case .all:
            guard groupIds.remove(group) != nil else { return }
        case .directMentionsOnly:
            guard groupIds.insert(group).inserted else { return }
        }

        if groupIds.isEmpty {
            directMentionsOnlyByAccountIdHex.removeValue(forKey: account)
        } else {
            directMentionsOnlyByAccountIdHex[account] = groupIds
        }
        persist(groupIds: groupIds, forAccountIdHex: account)
    }

    func clear(accountIdHex: String) {
        let account = Self.normalized(accountIdHex)
        guard !account.isEmpty else { return }
        loadIfNeeded()
        directMentionsOnlyByAccountIdHex.removeValue(forKey: account)
        guard let records else { return }
        do {
            try records.remove(forKey: account)
        } catch {
            chatNotificationModeLogger.error(
                "Failed to remove chat notification modes for account: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    func removeAll() {
        directMentionsOnlyByAccountIdHex.removeAll()
        loaded = true
        guard let records else { return }
        do {
            try records.removeAll()
        } catch {
            chatNotificationModeLogger.error(
                "Failed to remove all chat notification modes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        guard let records else {
            loaded = true
            return
        }
        do {
            let decoded = try records.loadAll()
            var next: [String: Set<String>] = [:]
            for record in decoded {
                let account = Self.normalized(record.accountIdHex)
                guard !account.isEmpty else { continue }
                let groups = Set(record.directMentionsOnlyGroupIds.map(Self.normalized).filter { !$0.isEmpty })
                if !groups.isEmpty {
                    next[account, default: []].formUnion(groups)
                }
            }
            directMentionsOnlyByAccountIdHex = next
            loaded = true
        } catch {
            chatNotificationModeLogger.error(
                "Failed to load chat notification modes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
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

    private static func normalized(_ identifier: String) -> String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

//
//  LinkedDevicesNoticeStore.swift
//  whitenoise-mac
//
//  Protected local persistence for dismissed linked-device notices:
//  - Per-device-slot dismissals of the post-link sidebar notice.
//  - Per-link (`slotIdHex:linkedAt`) dismissals of the recently-linked sidebar notice.
//

import Foundation
import OSLog

private nonisolated let linkedDevicesNoticeLogger = Logger(
    subsystem: "com.whitenoise.storage",
    category: "LinkedDevicesNotices"
)

nonisolated final class LinkedDevicesNoticeFileStore: @unchecked Sendable {
    private struct Record: Codable {
        let version: Int
        let accountIdHex: String
        var dismissedPostLinkSlotIds: [String]
        var dismissedRecentlyLinkedKeys: [String] = []
        var ignoredSignInSlotIds: [String] = []
        var notifiedSignInSlotIds: [String] = []
        var notifiedCompromiseKeys: [String] = []

        enum CodingKeys: String, CodingKey {
            case version
            case accountIdHex
            case dismissedPostLinkSlotIds
            case dismissedRecentlyLinkedKeys
            case ignoredSignInSlotIds
            case notifiedSignInSlotIds
            case notifiedCompromiseKeys
        }

        init(
            version: Int,
            accountIdHex: String,
            dismissedPostLinkSlotIds: [String],
            dismissedRecentlyLinkedKeys: [String] = [],
            ignoredSignInSlotIds: [String] = [],
            notifiedSignInSlotIds: [String] = [],
            notifiedCompromiseKeys: [String] = []
        ) {
            self.version = version
            self.accountIdHex = accountIdHex
            self.dismissedPostLinkSlotIds = dismissedPostLinkSlotIds
            self.dismissedRecentlyLinkedKeys = dismissedRecentlyLinkedKeys
            self.ignoredSignInSlotIds = ignoredSignInSlotIds
            self.notifiedSignInSlotIds = notifiedSignInSlotIds
            self.notifiedCompromiseKeys = notifiedCompromiseKeys
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            accountIdHex = try container.decode(String.self, forKey: .accountIdHex)
            dismissedPostLinkSlotIds =
                try container.decodeIfPresent([String].self, forKey: .dismissedPostLinkSlotIds) ?? []
            dismissedRecentlyLinkedKeys =
                try container.decodeIfPresent([String].self, forKey: .dismissedRecentlyLinkedKeys) ?? []
            ignoredSignInSlotIds = try container.decodeIfPresent([String].self, forKey: .ignoredSignInSlotIds) ?? []
            notifiedSignInSlotIds = try container.decodeIfPresent([String].self, forKey: .notifiedSignInSlotIds) ?? []
            notifiedCompromiseKeys = try container.decodeIfPresent([String].self, forKey: .notifiedCompromiseKeys) ?? []
        }
    }

    private static let directoryName = "Linked Devices Notices"
    private let records: ProtectedLocalMetadataFileStore<Record>
    private let lock = NSLock()
    private var cache: [String: Record] = [:]
    private var loaded = false

    init(fileManager: FileManager = .default, directoryURL: URL? = nil) {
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

    func isPostLinkNoticeDismissed(accountIdHex: String, slotIdHex: String) -> Bool {
        let account = accountIdHex.lowercased()
        let slot = slotIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return false }
            return cache[account]?.dismissedPostLinkSlotIds.contains(slot) == true
        }
    }

    func dismissPostLinkNotice(accountIdHex: String, slotIdHex: String) {
        let account = accountIdHex.lowercased()
        let slot = slotIdHex.lowercased()
        lock.withLock {
            guard loadIfNeededLocked() else { return }
            var record = recordLocked(for: account)
            guard !record.dismissedPostLinkSlotIds.contains(slot) else { return }
            record.dismissedPostLinkSlotIds = Array(Set(record.dismissedPostLinkSlotIds + [slot])).sorted()
            saveLocked(record)
        }
    }

    static func recentlyLinkedKey(slotIdHex: String, linkedAt: UInt64) -> String {
        "\(slotIdHex.lowercased()):\(linkedAt)"
    }

    func dismissedRecentlyLinkedKeys(accountIdHex: String) -> Set<String> {
        let account = accountIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return [] }
            return Set(cache[account]?.dismissedRecentlyLinkedKeys ?? [])
        }
    }

    func dismissRecentlyLinkedNotices(accountIdHex: String, keys: [String]) {
        let account = accountIdHex.lowercased()
        let normalized = keys.map { $0.lowercased() }.filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return }
        lock.withLock {
            guard loadIfNeededLocked() else { return }
            var record = recordLocked(for: account)
            let updated = Array(Set(record.dismissedRecentlyLinkedKeys + normalized)).sorted()
            guard updated != record.dismissedRecentlyLinkedKeys else { return }
            record.dismissedRecentlyLinkedKeys = updated
            saveLocked(record)
        }
    }

    func isSignInIgnored(accountIdHex: String, slotIdHex: String) -> Bool {
        let account = accountIdHex.lowercased()
        let slot = slotIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return false }
            return cache[account]?.ignoredSignInSlotIds.contains(slot) == true
        }
    }

    func ignoredSignInSlotIds(accountIdHex: String) -> Set<String> {
        let account = accountIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return [] }
            return Set(cache[account]?.ignoredSignInSlotIds ?? [])
        }
    }

    func setSignInIgnored(_ ignored: Bool, accountIdHex: String, slotIdHex: String) {
        let account = accountIdHex.lowercased()
        let slot = slotIdHex.lowercased()
        lock.withLock {
            guard loadIfNeededLocked() else { return }
            var record = recordLocked(for: account)
            var updated = Set(record.ignoredSignInSlotIds)
            if ignored {
                guard updated.insert(slot).inserted else { return }
            } else {
                guard updated.remove(slot) != nil else { return }
            }
            record.ignoredSignInSlotIds = updated.sorted()
            saveLocked(record)
        }
    }

    func notifiedSignInSlotIds(accountIdHex: String) -> Set<String> {
        let account = accountIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return [] }
            return Set(cache[account]?.notifiedSignInSlotIds ?? [])
        }
    }

    func markSignInSlotsNotified(_ slotIds: [String], accountIdHex: String) {
        let account = accountIdHex.lowercased()
        let normalized = slotIds.map { $0.lowercased() }
        guard !normalized.isEmpty else { return }
        lock.withLock {
            guard loadIfNeededLocked() else { return }
            var record = recordLocked(for: account)
            let updated = Set(record.notifiedSignInSlotIds).union(normalized)
            guard updated.count != record.notifiedSignInSlotIds.count else { return }
            record.notifiedSignInSlotIds = updated.sorted()
            saveLocked(record)
        }
    }

    func notifiedCompromiseKeys(accountIdHex: String) -> Set<String> {
        let account = accountIdHex.lowercased()
        return lock.withLock {
            guard loadIfNeededLocked() else { return [] }
            return Set(cache[account]?.notifiedCompromiseKeys ?? [])
        }
    }

    func markCompromiseKeysNotified(_ keys: [String], accountIdHex: String) {
        let account = accountIdHex.lowercased()
        guard !keys.isEmpty else { return }
        lock.withLock {
            guard loadIfNeededLocked() else { return }
            var record = recordLocked(for: account)
            let updated = Set(record.notifiedCompromiseKeys).union(keys)
            guard updated.count != record.notifiedCompromiseKeys.count else { return }
            record.notifiedCompromiseKeys = updated.sorted()
            saveLocked(record)
        }
    }

    func clear(accountIdHex: String) {
        let account = accountIdHex.lowercased()
        lock.withLock {
            cache.removeValue(forKey: account)
            do {
                try records.remove(forKey: account)
            } catch {
                linkedDevicesNoticeLogger.error(
                    "Failed to remove linked-devices notice state: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
        }
    }

    private func recordLocked(for accountIdHex: String) -> Record {
        cache[accountIdHex]
            ?? Record(
                version: 1,
                accountIdHex: accountIdHex,
                dismissedPostLinkSlotIds: []
            )
    }

    private func loadIfNeededLocked() -> Bool {
        if loaded { return true }
        let all: [Record]
        do {
            all = try records.loadAll()
        } catch {
            linkedDevicesNoticeLogger.error(
                "Failed to load linked-devices notice state: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return false
        }
        for record in all where record.version == 1 {
            cache[record.accountIdHex.lowercased()] = record
        }
        loaded = true
        return true
    }

    private func saveLocked(_ record: Record) {
        let key = record.accountIdHex.lowercased()
        cache[key] = record
        do {
            try records.write(record, forKey: key)
        } catch {
            linkedDevicesNoticeLogger.error(
                "Failed to persist linked-devices notice state: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }
}

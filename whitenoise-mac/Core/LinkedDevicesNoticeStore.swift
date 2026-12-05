//
//  LinkedDevicesNoticeStore.swift
//  whitenoise-mac
//
//  Protected local persistence for dismissed linked-device notices:
//  - Per-device-slot dismissals of the post-link sidebar notice.
//

import Foundation

nonisolated final class LinkedDevicesNoticeFileStore: @unchecked Sendable {
    private struct Record: Codable {
        let version: Int
        let accountIdHex: String
        var dismissedPostLinkSlotIds: [String]
        var ignoredSignInSlotIds: [String] = []

        enum CodingKeys: String, CodingKey {
            case version
            case accountIdHex
            case dismissedPostLinkSlotIds
            case ignoredSignInSlotIds
        }

        init(
            version: Int,
            accountIdHex: String,
            dismissedPostLinkSlotIds: [String],
            ignoredSignInSlotIds: [String] = []
        ) {
            self.version = version
            self.accountIdHex = accountIdHex
            self.dismissedPostLinkSlotIds = dismissedPostLinkSlotIds
            self.ignoredSignInSlotIds = ignoredSignInSlotIds
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            accountIdHex = try container.decode(String.self, forKey: .accountIdHex)
            dismissedPostLinkSlotIds =
                try container.decodeIfPresent([String].self, forKey: .dismissedPostLinkSlotIds) ?? []
            ignoredSignInSlotIds = try container.decodeIfPresent([String].self, forKey: .ignoredSignInSlotIds) ?? []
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
        guard let all = try? records.loadAll() else { return false }
        for record in all where record.version == 1 {
            cache[record.accountIdHex.lowercased()] = record
        }
        loaded = true
        return true
    }

    private func saveLocked(_ record: Record) {
        let key = record.accountIdHex.lowercased()
        cache[key] = record
        try? records.write(record, forKey: key)
    }
}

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
        /// Legacy field retained for decoding v1 files written before automatic activation retired
        /// the per-group ready banner.
        var dismissedReadyGroupIds: [String]?
        var dismissedPostLinkSlotIds: [String]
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

    private func recordLocked(for accountIdHex: String) -> Record {
        cache[accountIdHex]
            ?? Record(
                version: 1,
                accountIdHex: accountIdHex,
                dismissedReadyGroupIds: nil,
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

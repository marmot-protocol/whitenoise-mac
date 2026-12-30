//
//  ReadAloudAutoReadFileStore.swift
//  whitenoise-mac
//
//  Protected persistence for the chats each account opted into Auto-Read.
//

import Foundation
import OSLog

private nonisolated let autoReadStoreLogger = Logger(
    subsystem: "com.whitenoise.readaloud",
    category: "ReadAloudAutoReadStore"
)

nonisolated protocol ReadAloudAutoReadStoring: AnyObject {
    /// Empty when nothing is stored; throws when what is stored cannot be read.
    func load(forAccountId accountId: String) throws -> Set<String>
    func write(_ groupIds: Set<String>, forAccountId accountId: String) throws
}

extension ReadAloudAutoReadStoring {
    /// Changes one chat's choice and keeps the others as they are stored now, which may be more than
    /// could be read when the account opened. Returns them all.
    nonisolated func setAutoRead(
        _ isOn: Bool, groupIdHex: String, forAccountId accountId: String
    ) throws -> Set<String> {
        var groupIds = try load(forAccountId: accountId)
        if isOn { groupIds.insert(groupIdHex) } else { groupIds.remove(groupIdHex) }
        try write(groupIds, forAccountId: accountId)
        return groupIds
    }
}

/// Which chats a person listens to is kept in the protected local metadata store, not in
/// UserDefaults, one record per account.
nonisolated final class ReadAloudAutoReadFileStore: ReadAloudAutoReadStoring {
    private struct Record: Codable {
        let version: Int
        let accountId: String
        let groupIds: [String]
    }

    private static let currentVersion = 1
    private static let directoryName = "Read Aloud"
    private let records: ProtectedLocalMetadataFileStore<Record>

    init(fileManager: FileManager = .default, storageRootPath: String) {
        records = ProtectedLocalMetadataFileStore(
            directoryName: Self.directoryName,
            fileManager: fileManager,
            directoryURL: URL(fileURLWithPath: storageRootPath, isDirectory: true)
                .appendingPathComponent(Self.directoryName, isDirectory: true)
        )
    }

    func load(forAccountId accountId: String) throws -> Set<String> {
        guard let record = try records.load(forKey: accountId),
            record.version == Self.currentVersion, record.accountId == accountId
        else { return [] }
        return Set(record.groupIds)
    }

    func write(_ groupIds: Set<String>, forAccountId accountId: String) throws {
        guard !groupIds.isEmpty else {
            try records.remove(forKey: accountId)
            return
        }
        do {
            try records.write(
                Record(version: Self.currentVersion, accountId: accountId, groupIds: groupIds.sorted()),
                forKey: accountId
            )
        } catch {
            // The record is replaced in one step, and marked after that. When only marking it failed
            // the choice is saved, and must not be reported as if the old one were still in force.
            guard (try? load(forAccountId: accountId)) == groupIds else { throw error }
            autoReadStoreLogger.error(
                "Saved Auto-Read choices without their file attributes: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    /// Moves a chat's choice to the chat MDK replaced it with.
    static func moveChat(
        from oldGroupIdHex: String, to newGroupIdHex: String, accountId: String, storageRootPath: String
    ) {
        do {
            let store = ReadAloudAutoReadFileStore(storageRootPath: storageRootPath)
            var groupIds = try store.load(forAccountId: accountId)
            guard groupIds.remove(oldGroupIdHex) != nil else { return }
            groupIds.insert(newGroupIdHex)
            try store.write(groupIds, forAccountId: accountId)
        } catch {
            autoReadStoreLogger.error(
                "Failed to move a replaced chat's Auto-Read choice: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    /// Forgets a deleted chat's choice, so its id does not stay behind on this Mac.
    static func forgetChat(_ groupIdHex: String, accountId: String, storageRootPath: String) {
        do {
            let store = ReadAloudAutoReadFileStore(storageRootPath: storageRootPath)
            var groupIds = try store.load(forAccountId: accountId)
            guard groupIds.remove(groupIdHex) != nil else { return }
            try store.write(groupIds, forAccountId: accountId)
        } catch {
            autoReadStoreLogger.error(
                "Failed to forget a deleted chat's Auto-Read choice: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    /// The chats opted in. Choices that cannot be read are off: nothing speaks unasked.
    static func chats(accountId: String, storageRootPath: String) -> Set<String> {
        do {
            return try ReadAloudAutoReadFileStore(storageRootPath: storageRootPath).load(forAccountId: accountId)
        } catch {
            autoReadStoreLogger.error(
                "Failed to read the chats with Auto-Read on: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return []
        }
    }

    /// Forgets a removed account's choices. Ordinary sign-out keeps them, like pinned chats.
    static func purge(accountId: String, storageRootPath: String) {
        do {
            try ReadAloudAutoReadFileStore(storageRootPath: storageRootPath).write([], forAccountId: accountId)
        } catch {
            autoReadStoreLogger.error(
                "Failed to purge Auto-Read choices for an account: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }
}

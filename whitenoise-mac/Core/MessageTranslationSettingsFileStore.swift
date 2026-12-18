//
//  MessageTranslationSettingsFileStore.swift
//  whitenoise-mac
//
//  Protected persistence for each account's message translation settings.
//

import Foundation
import OSLog

private nonisolated let translationSettingsStoreLogger = Logger(
    subsystem: "com.whitenoise.translation",
    category: "MessageTranslationSettingsStore"
)

/// One account's translation settings as stored. `targetLanguage` is a `Locale.Language`
/// identifier; nil means "follow the app language".
nonisolated struct MessageTranslationSettingsRecord: Equatable, Sendable {
    var targetLanguage: String?
}

nonisolated protocol MessageTranslationSettingsStoring: AnyObject {
    func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord?
    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws
    func remove(forAccountId accountId: String) throws
}

/// Kept in the protected local metadata store rather than UserDefaults, one versioned record per
/// account, so the record can grow (automatic translation's per-group choices) without moving
/// between stores.
nonisolated final class MessageTranslationSettingsFileStore: MessageTranslationSettingsStoring {
    private struct Record: Codable {
        let version: Int
        let accountId: String
        let targetLanguage: String?
    }

    private static let currentVersion = 1
    private static let directoryName = "Message Translation"
    private let records: ProtectedLocalMetadataFileStore<Record>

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

    func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord? {
        let record = try records.loadAll().first {
            $0.version == Self.currentVersion && $0.accountId == accountId
        }
        return record.map { MessageTranslationSettingsRecord(targetLanguage: $0.targetLanguage) }
    }

    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws {
        try records.write(
            Record(version: Self.currentVersion, accountId: accountId, targetLanguage: settings.targetLanguage),
            forKey: accountId
        )
    }

    func remove(forAccountId accountId: String) throws {
        try records.remove(forKey: accountId)
    }

    /// Forgets a removed account's settings. Called on account removal, where the owner is gone;
    /// ordinary sign-out keeps them, like pinned chats and remembered direct peers.
    static func purge(accountId: String, storageRootPath: String) {
        do {
            try MessageTranslationSettingsFileStore(storageRootPath: storageRootPath).remove(forAccountId: accountId)
        } catch {
            translationSettingsStoreLogger.error(
                "Failed to purge translation settings for an account: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }
}

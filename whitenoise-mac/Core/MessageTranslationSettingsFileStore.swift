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
    /// Whether received messages are translated without being asked, in chats with no choice of
    /// their own. Off until the person turns it on.
    var isAutomatic = false
    /// The chats that do not follow `isAutomatic`, by group id: true is always on, false always off.
    var automaticByChat: [String: Bool] = [:]

    /// Gives a replaced chat's choice to its successor, unless that one has its own.
    mutating func moveChat(from oldGroupIdHex: String, to newGroupIdHex: String) {
        guard oldGroupIdHex != newGroupIdHex, let choice = automaticByChat.removeValue(forKey: oldGroupIdHex)
        else { return }
        automaticByChat[newGroupIdHex] = automaticByChat[newGroupIdHex] ?? choice
    }

    /// Whether every choice is the default, so there is nothing to keep.
    var isDefault: Bool { self == MessageTranslationSettingsRecord() }
}

nonisolated protocol MessageTranslationSettingsStoring: AnyObject {
    func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord?
    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws
    func remove(forAccountId accountId: String) throws
}

extension MessageTranslationSettingsStoring {
    /// Changes one choice and keeps the others as they are stored now. A record left with nothing
    /// but defaults is removed.
    nonisolated func update(
        forAccountId accountId: String,
        _ change: (inout MessageTranslationSettingsRecord) -> Void
    ) throws {
        var record = try load(forAccountId: accountId) ?? MessageTranslationSettingsRecord()
        change(&record)
        if record.isDefault {
            try remove(forAccountId: accountId)
        } else {
            try write(record, forAccountId: accountId)
        }
    }
}

/// Kept in the protected local metadata store rather than UserDefaults, one versioned record per
/// account: the target language and the automatic choices, which name the chats they are for.
nonisolated final class MessageTranslationSettingsFileStore: MessageTranslationSettingsStoring {
    private struct Record: Codable {
        let version: Int
        let accountId: String
        let targetLanguage: String?
        /// Absent in records written before automatic translation existed.
        let isAutomatic: Bool?
        let automaticByChat: [String: Bool]?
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
        guard let record = try records.load(forKey: accountId),
            record.version == Self.currentVersion, record.accountId == accountId
        else { return nil }
        return MessageTranslationSettingsRecord(
            targetLanguage: record.targetLanguage,
            isAutomatic: record.isAutomatic ?? false,
            automaticByChat: record.automaticByChat ?? [:])
    }

    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws {
        try records.write(
            Record(
                version: Self.currentVersion,
                accountId: accountId,
                targetLanguage: settings.targetLanguage,
                isAutomatic: settings.isAutomatic,
                automaticByChat: settings.automaticByChat),
            forKey: accountId
        )
    }

    func remove(forAccountId accountId: String) throws {
        try records.remove(forKey: accountId)
    }

    /// Forgets a deleted chat's automatic choice, so its id does not stay behind on this Mac.
    static func forgetChat(_ groupIdHex: String, accountId: String, storageRootPath: String) {
        do {
            let store = MessageTranslationSettingsFileStore(storageRootPath: storageRootPath)
            guard let record = try store.load(forAccountId: accountId), record.automaticByChat[groupIdHex] != nil
            else { return }
            try store.update(forAccountId: accountId) { $0.automaticByChat[groupIdHex] = nil }
        } catch {
            translationSettingsStoreLogger.error(
                "Failed to forget a deleted chat's translation choice: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    /// Moves a chat's automatic choice to the chat MDK replaced it with.
    static func moveChat(
        from oldGroupIdHex: String, to newGroupIdHex: String, accountId: String, storageRootPath: String
    ) {
        do {
            let store = MessageTranslationSettingsFileStore(storageRootPath: storageRootPath)
            guard let record = try store.load(forAccountId: accountId), record.automaticByChat[oldGroupIdHex] != nil
            else { return }
            try store.update(forAccountId: accountId) { $0.moveChat(from: oldGroupIdHex, to: newGroupIdHex) }
        } catch {
            translationSettingsStoreLogger.error(
                "Failed to move a replaced chat's translation choice: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    /// The chats with an automatic choice of their own.
    static func chatsWithChoice(accountId: String, storageRootPath: String) -> Set<String> {
        do {
            let store = MessageTranslationSettingsFileStore(storageRootPath: storageRootPath)
            return Set(try store.load(forAccountId: accountId)?.automaticByChat.keys.map { $0 } ?? [])
        } catch {
            translationSettingsStoreLogger.error(
                "Failed to read the chats with a translation choice: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return []
        }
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

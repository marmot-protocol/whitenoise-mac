//
//  ProtectedLocalMetadataFileStore.swift
//  whitenoise-mac
//
//  Shared protected-file mechanics for local-only account and conversation metadata.
//

import CryptoKit
import Foundation
import OSLog

private nonisolated let protectedLocalMetadataLogger = Logger(
    subsystem: "com.whitenoise.storage",
    category: "ProtectedLocalMetadata"
)

/// Privacy-safe error helpers for local storage and cache logs. Foundation filesystem errors often
/// embed filenames or SHA-256 digest paths inside `localizedDescription`, so public log fields
/// report only domain and code.
nonisolated enum StorageErrorDiagnostics {
    static func isNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOENT)
        }
        return false
    }

    static func publicSummary(for error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) (\(nsError.code))"
    }
}

nonisolated final class ProtectedLocalMetadataFileStore<Record: Codable> {
    private let directoryName: String
    private let fileManager: FileManager
    private let configuredDirectoryURL: URL?

    init(
        directoryName: String,
        fileManager: FileManager = .default,
        directoryURL: URL? = nil
    ) {
        self.directoryName = directoryName
        self.fileManager = fileManager
        configuredDirectoryURL = directoryURL
    }

    func loadAll() throws -> [Record] {
        let directory = try directoryURL()
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return urls.compactMap { url in
            guard url.pathExtension == "json" else { return nil }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { return nil }
                let data = try Data(contentsOf: url)
                return try JSONDecoder().decode(Record.self, from: data)
            } catch {
                if !StorageErrorDiagnostics.isNotFound(error) {
                    protectedLocalMetadataLogger.error(
                        "Failed to read or decode local metadata record in \(self.directoryName, privacy: .public): \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                }
                return nil
            }
        }
    }

    /// The record kept under `key`, nil when there is none. Unlike `loadAll`, a file that is there and
    /// cannot be read right now throws, so that nobody takes it for no record and writes over it. One
    /// that was read and makes no sense never will, and counts as none.
    func load(forKey key: String) throws -> Record? {
        let data: Data
        do {
            data = try Data(contentsOf: recordURL(forKey: key, directory: directoryURL()))
        } catch let error where StorageErrorDiagnostics.isNotFound(error) {
            return nil
        }
        do {
            return try JSONDecoder().decode(Record.self, from: data)
        } catch {
            protectedLocalMetadataLogger.error(
                "Failed to decode local metadata record in \(self.directoryName, privacy: .public): \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return nil
        }
    }

    func write(_ record: Record, forKey key: String) throws {
        let directory = try preparedDirectoryURL()
        let url = recordURL(forKey: key, directory: directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        do {
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: url.path
            )
        } catch {
            protectedLocalMetadataLogger.error(
                "Failed to set complete file protection on local metadata file in \(self.directoryName, privacy: .public): \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
        try excludeFromBackup(url)
    }

    func remove(forKey key: String) throws {
        let directory = try directoryURL()
        let url = recordURL(forKey: key, directory: directory)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func removeAll() throws {
        let directory = try directoryURL()
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.removeItem(at: directory)
    }

    private func directoryURL() throws -> URL {
        if let configuredDirectoryURL { return configuredDirectoryURL }
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return
            base
            .appendingPathComponent(AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    private func preparedDirectoryURL() throws -> URL {
        let directory = try directoryURL()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: directory.path
            )
        } catch {
            protectedLocalMetadataLogger.error(
                "Failed to set complete file protection on local metadata directory \(self.directoryName, privacy: .public): \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
        try excludeFromBackup(directory)
        return directory
    }

    private func recordURL(forKey key: String, directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("json")
    }

    private func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }
}

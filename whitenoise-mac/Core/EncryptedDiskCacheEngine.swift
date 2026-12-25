//
//  EncryptedDiskCacheEngine.swift
//  whitenoise-mac
//
//  Shared encrypted, generation-gated, bounded LRU on-disk cache engine used by both
//  `MessageMediaDiskCache` and `LinkPreviewDiskCache`. Owns Keychain key memoization, AES-GCM
//  sealing/opening, atomic staging + replacement rollback, concurrent purge coordination,
//  incremental footprint tracking, and eviction of the entries unused longest.
//

import CryptoKit
import Foundation
import OSLog
import Security

nonisolated protocol EncryptedDiskCacheMetadata: Codable, Sendable {
    var version: Int { get }
    var accountDigest: String { get }
}

nonisolated struct EncryptedDiskCacheFootprint: Equatable, Sendable {
    static let zero = EncryptedDiskCacheFootprint(entryCount: 0, byteCount: 0)

    let entryCount: Int
    let byteCount: UInt64

    static func + (lhs: Self, rhs: Self) -> Self {
        let (bytes, overflow) = lhs.byteCount.addingReportingOverflow(rhs.byteCount)
        return Self(
            entryCount: lhs.entryCount + rhs.entryCount,
            byteCount: overflow ? .max : bytes
        )
    }
}

nonisolated enum EncryptedDiskCacheKeychainError: LocalizedError {
    case keychainReadFailed(OSStatus)
    case keychainWriteFailed(OSStatus)
    case randomKeyGenerationFailed(OSStatus)
    case invalidKeychainData
    case invalidSealedBox

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed(let status):
            return "Unable to read cache encryption key from Keychain (\(status))."
        case .keychainWriteFailed(let status):
            return "Unable to store cache encryption key in Keychain (\(status))."
        case .randomKeyGenerationFailed(let status):
            return "Unable to generate a cache encryption key (\(status))."
        case .invalidKeychainData:
            return "The cache encryption key stored in Keychain is invalid."
        case .invalidSealedBox:
            return "The cached payload is not a valid encrypted record."
        }
    }
}

nonisolated struct EncryptedDiskCacheKeychain: Sendable {
    static let keyByteCount = 32

    let service: String
    let account: String

    func symmetricKey() throws -> SymmetricKey {
        if let stored = try storedKeyData() {
            guard stored.count == Self.keyByteCount else {
                throw EncryptedDiskCacheKeychainError.invalidKeychainData
            }
            return SymmetricKey(data: stored)
        }

        let generated = try randomKeyData()
        do {
            try storeKeyData(generated)
        } catch EncryptedDiskCacheKeychainError.keychainWriteFailed(errSecDuplicateItem) {
            if let stored = try storedKeyData(), stored.count == Self.keyByteCount {
                return SymmetricKey(data: stored)
            }
            throw EncryptedDiskCacheKeychainError.invalidKeychainData
        }
        return SymmetricKey(data: generated)
    }

    func deleteKey() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private func storedKeyData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw EncryptedDiskCacheKeychainError.keychainReadFailed(status)
        }
        guard let data = result as? Data else {
            throw EncryptedDiskCacheKeychainError.invalidKeychainData
        }
        return data
    }

    private func storeKeyData(_ data: Data) throws {
        var query = baseQuery()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw EncryptedDiskCacheKeychainError.keychainWriteFailed(status)
        }
    }

    private func randomKeyData() throws -> Data {
        var data = Data(count: Self.keyByteCount)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, baseAddress)
        }
        guard status == errSecSuccess else {
            throw EncryptedDiskCacheKeychainError.randomKeyGenerationFailed(status)
        }
        return data
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

private actor EncryptedDiskCacheStagingCoordinator {
    func perform(_ operation: @Sendable () -> Void) {
        operation()
    }
}

nonisolated final class EncryptedDiskCacheEngine<Metadata: EncryptedDiskCacheMetadata>: @unchecked Sendable {
    typealias DirectoryResolver = @Sendable () throws -> URL
    typealias KeyProvider = @Sendable () throws -> SymmetricKey
    typealias KeyDeleter = @Sendable () -> Void
    typealias TimestampProvider = @Sendable () -> TimeInterval

    nonisolated struct Configuration: Sendable {
        let metadataFileName: String
        let payloadFileName: String
        let metadataAADPrefix: String
        let payloadAADPrefix: String
        let fileProtection: Data.WritingOptions
        let logCategory: String
        let supportedMetadataVersion: Int

        init(
            metadataFileName: String = "metadata.bin",
            payloadFileName: String = "payload.bin",
            metadataAADPrefix: String,
            payloadAADPrefix: String,
            fileProtection: Data.WritingOptions,
            logCategory: String,
            supportedMetadataVersion: Int = 1
        ) {
            self.metadataFileName = metadataFileName
            self.payloadFileName = payloadFileName
            self.metadataAADPrefix = metadataAADPrefix
            self.payloadAADPrefix = payloadAADPrefix
            self.fileProtection = fileProtection
            self.logCategory = logCategory
            self.supportedMetadataVersion = supportedMetadataVersion
        }
    }

    nonisolated struct EvictionPolicy: Sendable {
        let maxEntryCount: Int
        let maxTotalBytes: UInt64

        init(maxEntryCount: Int, maxTotalBytes: UInt64) {
            self.maxEntryCount = Swift.max(0, maxEntryCount)
            self.maxTotalBytes = maxTotalBytes
        }
    }

    nonisolated struct Hooks: Sendable {
        var beforeStagingSweep: @Sendable () -> Void = {}
        var beforePreparedEntryMove: @Sendable () throws -> Void = {}
        var didScanCommittedFootprint: @Sendable () -> Void = {}

        static var none: Hooks { Hooks() }
    }

    var resolvedDirectoryURL: URL? { try? directoryResolver() }

    private let configuration: Configuration
    private let log: Logger
    private let directoryResolver: DirectoryResolver
    private let keyProvider: KeyProvider
    private let keyDeleter: KeyDeleter
    private let keyLock = NSLock()
    private var cachedSymmetricKey: SymmetricKey?
    private let timestampProvider: TimestampProvider
    private let evictionPolicy: EvictionPolicy
    // Preparation and commit share one actor-isolated synchronous operation so at most one staged
    // encrypted payload exists in `staging/` per cache instance at a time.
    private let stagingCoordinator = EncryptedDiskCacheStagingCoordinator()
    private let sessionStartedAtUnixSeconds: TimeInterval
    private let lock = NSLock()
    // Serializes filesystem create/remove/move work across commits and purges without blocking
    // fast generation checks on `lock`.
    private let fileMutationLock = NSLock()
    // Cache reads and writes arrive from arbitrary caller tasks across conversations and accounts,
    // so there is no single owning task a purge can cancel. Advancing these counters under `lock`
    // before acquiring `fileMutationLock` guarantees a concurrent store or read that started before
    // a purge can never commit or return stale data after the purge completes.
    private var globalGeneration = 0
    private var accountGenerations: [String: Int] = [:]
    private var purgeSequence = 0
    private var purgeTasks: [Int: ActivePurge] = [:]
    private var didSweepStagingDirectories = false
    private let hooks: Hooks
    // Updated incrementally under `fileMutationLock` on commit and eviction; invalidated when
    // read-path deletions, account purges, or failed commits remove an unknown subset.
    private var trackedFootprint: EncryptedDiskCacheFootprint?

    init(
        configuration: Configuration,
        directoryResolver: @escaping DirectoryResolver,
        keyProvider: @escaping KeyProvider,
        keyDeleter: @escaping KeyDeleter,
        timestampProvider: @escaping TimestampProvider = { Date().timeIntervalSince1970 },
        evictionPolicy: EvictionPolicy,
        sessionStartedAtUnixSeconds: TimeInterval = Date().timeIntervalSince1970,
        hooks: Hooks = .none
    ) {
        self.configuration = configuration
        self.log = Logger(subsystem: "com.whitenoise.media", category: configuration.logCategory)
        self.directoryResolver = directoryResolver
        self.keyProvider = keyProvider
        self.keyDeleter = keyDeleter
        self.timestampProvider = timestampProvider
        self.evictionPolicy = evictionPolicy
        self.sessionStartedAtUnixSeconds = sessionStartedAtUnixSeconds
        self.hooks = hooks
    }

    func read(
        accountDigest: String,
        cacheID: @escaping @Sendable (SymmetricKey) -> String,
        validateMetadata: @escaping @Sendable (Metadata, TimeInterval) -> Bool,
        requiresPayload: @escaping @Sendable (Metadata) -> Bool
    ) async -> (metadata: Metadata, payload: Data?)? {
        await waitForActivePurge(affecting: accountDigest)
        guard let start = beginAccess(for: accountDigest) else { return nil }

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
        } catch {
            log.error(
                "Failed to resolve cache directory for read: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return nil
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)
        do {
            symmetricKey = try encryptionKey()
        } catch {
            log.error(
                "Failed to obtain cache encryption key for read: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return nil
        }

        let resolvedCacheID = cacheID(symmetricKey)
        let now = timestampProvider()
        let result = await Task.detached(priority: .utility) { [self] in
            readEntry(
                cacheID: resolvedCacheID,
                root: root,
                symmetricKey: symmetricKey,
                now: now,
                start: start,
                validateMetadata: validateMetadata,
                requiresPayload: requiresPayload
            )
        }.value

        guard isCurrent(start) else { return nil }
        return result
    }

    func store(
        accountDigest: String,
        cacheID: @escaping @Sendable (SymmetricKey) -> String,
        metadata: @escaping @Sendable (_ cachedAtUnixSeconds: TimeInterval) -> Metadata,
        payload: Data?,
        validatePayload: (@Sendable () -> Bool)? = nil
    ) async {
        guard let start = beginAccess(for: accountDigest) else { return }
        guard !Task.isCancelled else { return }

        let root: URL
        do {
            root = try directoryResolver()
        } catch {
            log.error(
                "Failed to resolve cache directory for write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)
        guard !Task.isCancelled, isCurrent(start) else { return }

        await stagingCoordinator.perform { [self] in
            guard !Task.isCancelled, isCurrent(start) else { return }
            if let validatePayload, !validatePayload() { return }
            guard !Task.isCancelled, isCurrent(start) else { return }

            let symmetricKey: SymmetricKey
            do {
                symmetricKey = try encryptionKey()
            } catch {
                log.error(
                    "Failed to obtain cache encryption key for write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
                return
            }
            guard !Task.isCancelled, isCurrent(start) else { return }

            let cachedAt = timestampProvider()
            let resolvedCacheID = cacheID(symmetricKey)
            let record = metadata(cachedAt)
            guard
                let prepared = prepareStagedEntry(
                    record: record,
                    payload: payload,
                    cacheID: resolvedCacheID,
                    root: root,
                    symmetricKey: symmetricKey,
                    cachedAtUnixSeconds: cachedAt
                )
            else { return }

            guard !Task.isCancelled else {
                discardPreparedEntry(prepared)
                return
            }
            commitPreparedEntry(prepared, start: start)
        }
    }

    /// Synchronously advances the global generation and starts a purge task so no racing store
    /// can land after this call returns, even if the caller does not await completion.
    @discardableResult
    func beginPurgeAll(removeEncryptionKey: Bool = false) -> Task<Void, Never> {
        let root: URL?
        do {
            root = try directoryResolver()
        } catch {
            log.error(
                "Failed to resolve cache directory for purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            root = nil
        }
        let handle = beginPurge(scope: .all) { [self] in
            var removalSucceeded = root != nil
            if let root, FileManager.default.fileExists(atPath: root.path) {
                do {
                    try FileManager.default.removeItem(at: root)
                } catch {
                    log.error(
                        "Failed to remove cache directory during purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                    removalSucceeded = false
                }
            }
            if removeEncryptionKey {
                deleteEncryptionKey()
            }
            trackedFootprint = removalSucceeded ? .zero : nil
        }
        return Task { [self] in
            await handle.task.value
            finishPurge(handle)
        }
    }

    func purgeAll(removeEncryptionKey: Bool = false) async {
        await beginPurgeAll(removeEncryptionKey: removeEncryptionKey).value
    }

    func purgeAccount(
        _ accountDigest: String,
        removeUnreadable: Bool = true,
        matching predicate: (@Sendable (Metadata, _ cacheID: String) -> Bool)? = nil
    ) async {
        await waitForActivePurge()

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
        } catch {
            log.error(
                "Failed to resolve cache directory for account purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)
        do {
            symmetricKey = try encryptionKey()
        } catch {
            log.error(
                "Failed to obtain cache encryption key for account purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            // Without its key the cache cannot tell the entries apart, and some of them have to go.
            await purgeAll()
            return
        }

        let shouldRemove = predicate ?? { metadata, _ in metadata.accountDigest == accountDigest }
        let handle = beginPurge(scope: .account(accountDigest)) { [self] in
            removeEntries(root: root, symmetricKey: symmetricKey, shouldRemove: shouldRemove)
            if removeUnreadable {
                removeUnreadableEntries(root: root, symmetricKey: symmetricKey)
            }
            trackedFootprint = nil
        }
        await handle.task.value
        finishPurge(handle)
    }

    /// Removes entries whose decrypted metadata satisfies `shouldRemove`, preserving entries that
    /// cannot be read or belong to a newer metadata version. Invalidates `trackedFootprint` only
    /// when at least one entry is removed.
    func sweepEntries(matching shouldRemove: @escaping @Sendable (Metadata, TimeInterval) -> Bool) async {
        await waitForActivePurge()

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
            symmetricKey = try encryptionKey()
        } catch {
            return
        }
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let now = timestampProvider()

        await Task.detached(priority: .utility) { [self] in
            fileMutationLock.withLock {
                let removedAny = removeEntries(root: root, symmetricKey: symmetricKey) { metadata, _ in
                    shouldRemove(metadata, now)
                }
                if removedAny {
                    trackedFootprint = nil
                }
            }
        }.value
    }

    func footprint() async -> EncryptedDiskCacheFootprint {
        await waitForActivePurge()

        return await Task.detached(priority: .utility) { [self] in
            let root: URL
            do {
                root = try directoryResolver()
            } catch {
                log.error(
                    "Failed to resolve cache directory for footprint: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
                return .zero
            }
            return fileMutationLock.withLock {
                let scan = cacheScan(root: root)
                return EncryptedDiskCacheFootprint(
                    entryCount: scan.committedFootprint.entryCount,
                    byteCount: Self.addingWithSaturation(
                        scan.committedFootprint.byteCount,
                        scan.stagingByteCount
                    )
                )
            }
        }.value
    }

    static func entryDirectory(for cacheID: String, root: URL) -> URL {
        root
            .appendingPathComponent(String(cacheID.prefix(2)), isDirectory: true)
            .appendingPathComponent(cacheID, isDirectory: true)
    }

    // MARK: - Internal Types

    private nonisolated struct VersionProbe: Decodable {
        let version: Int
    }

    private nonisolated struct PreparedEntry {
        let root: URL
        let stagingDirectory: URL
        let finalDirectory: URL
    }

    private nonisolated enum PurgeScope {
        case all
        case account(String)

        func affects(accountDigest: String) -> Bool {
            switch self {
            case .all:
                return true
            case .account(let target):
                return target == accountDigest
            }
        }
    }

    private nonisolated struct AccessHandle: Sendable {
        let accountDigest: String
        let globalGeneration: Int
        let accountGeneration: Int
    }

    private nonisolated struct ActivePurge {
        let task: Task<Void, Never>
        let scope: PurgeScope
    }

    private nonisolated struct PurgeHandle {
        let task: Task<Void, Never>
        let sequence: Int
    }

    private nonisolated struct CacheEntry {
        let directory: URL
        let lastUsedAtUnixSeconds: TimeInterval
        let byteCount: UInt64
    }

    private nonisolated struct CacheScan {
        let removableEntries: [CacheEntry]
        let committedFootprint: EncryptedDiskCacheFootprint
        let stagingByteCount: UInt64
    }

    private nonisolated enum MetadataStatus {
        case readable(Metadata)
        case corrupt
        case unavailable
    }

    // MARK: - Key & Generation Bookkeeping

    private func encryptionKey() throws -> SymmetricKey {
        try keyLock.withLock {
            if let cachedSymmetricKey {
                return cachedSymmetricKey
            }
            let symmetricKey = try keyProvider()
            cachedSymmetricKey = symmetricKey
            return symmetricKey
        }
    }

    private func deleteEncryptionKey() {
        keyLock.withLock {
            keyDeleter()
            cachedSymmetricKey = nil
        }
    }

    private func waitForActivePurge(affecting accountDigest: String? = nil) async {
        while true {
            let purges = activePurgeTasks(affecting: accountDigest)
            guard !purges.isEmpty else { return }
            for purge in purges {
                await purge.task.value
                finishPurge(purge)
            }
        }
    }

    private func activePurgeTasks(affecting accountDigest: String?) -> [PurgeHandle] {
        lock.lock()
        defer { lock.unlock() }
        return purgeTasks.compactMap { sequence, purge in
            if let accountDigest, !purge.scope.affects(accountDigest: accountDigest) {
                return nil
            }
            return PurgeHandle(task: purge.task, sequence: sequence)
        }
    }

    private func beginAccess(for accountDigest: String) -> AccessHandle? {
        lock.lock()
        defer { lock.unlock() }
        guard !purgeTasks.values.contains(where: { $0.scope.affects(accountDigest: accountDigest) }) else {
            return nil
        }
        return AccessHandle(
            accountDigest: accountDigest,
            globalGeneration: globalGeneration,
            accountGeneration: accountGenerations[accountDigest, default: 0]
        )
    }

    private func beginPurge(scope: PurgeScope, _ work: @escaping @Sendable () -> Void) -> PurgeHandle {
        lock.lock()
        switch scope {
        case .all:
            globalGeneration += 1
            accountGenerations.removeAll(keepingCapacity: true)
        case .account(let accountDigest):
            accountGenerations[accountDigest, default: 0] += 1
        }
        purgeSequence += 1
        let sequence = purgeSequence
        let fileMutationLock = self.fileMutationLock
        let stagingCoordinator = self.stagingCoordinator
        let task = Task.detached(priority: .utility) {
            await stagingCoordinator.perform {}
            fileMutationLock.withLock {
                work()
            }
        }
        purgeTasks[sequence] = ActivePurge(task: task, scope: scope)
        lock.unlock()
        return PurgeHandle(task: task, sequence: sequence)
    }

    private func finishPurge(_ handle: PurgeHandle) {
        lock.lock()
        purgeTasks[handle.sequence] = nil
        lock.unlock()
    }

    private func isCurrent(_ handle: AccessHandle) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return globalGeneration == handle.globalGeneration
            && accountGenerations[handle.accountDigest, default: 0] == handle.accountGeneration
    }

    // MARK: - Read & Staging

    private func readEntry(
        cacheID: String,
        root: URL,
        symmetricKey: SymmetricKey,
        now: TimeInterval,
        start: AccessHandle,
        validateMetadata: (Metadata, TimeInterval) -> Bool,
        requiresPayload: (Metadata) -> Bool
    ) -> (metadata: Metadata, payload: Data?)? {
        let entryDirectory = Self.entryDirectory(for: cacheID, root: root)
        let metadataURL = entryDirectory.appendingPathComponent(configuration.metadataFileName)
        let payloadURL = entryDirectory.appendingPathComponent(configuration.payloadFileName)

        let metadataData: Data
        do {
            metadataData = try Data(contentsOf: metadataURL)
        } catch {
            if !StorageErrorDiagnostics.isNotFound(error) {
                log.error(
                    "Failed to read cache metadata: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
            return nil
        }

        let metadata: Metadata
        do {
            let metadataPlaintext = try Self.open(
                metadataData,
                using: symmetricKey,
                authenticatedBy: metadataAAD(for: cacheID)
            )
            metadata = try JSONDecoder().decode(Metadata.self, from: metadataPlaintext)
        } catch {
            log.error(
                "Failed to decrypt or decode cache metadata; reclaiming entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }

        guard metadata.version == configuration.supportedMetadataVersion,
            validateMetadata(metadata, now)
        else {
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }

        guard requiresPayload(metadata) else {
            Self.touch(entryDirectory, now: now)
            return (metadata, nil)
        }

        let payloadData: Data
        do {
            payloadData = try Data(contentsOf: payloadURL)
        } catch {
            if !StorageErrorDiagnostics.isNotFound(error) {
                log.error(
                    "Failed to read cache payload: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
            return nil
        }

        do {
            let plaintext = try Self.open(
                payloadData,
                using: symmetricKey,
                authenticatedBy: payloadAAD(for: cacheID)
            )
            Self.touch(entryDirectory, now: now)
            return (metadata, plaintext)
        } catch {
            log.error(
                "Failed to decrypt cache payload; reclaiming entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }
    }

    /// Notes that an entry was used, at most once an hour: eviction starts with the one unused longest.
    private static func touch(_ entryDirectory: URL, now: TimeInterval) {
        let values = try? entryDirectory.resourceValues(forKeys: [.contentModificationDateKey])
        let lastUsed = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard now - lastUsed >= 3_600 else { return }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)],
            ofItemAtPath: entryDirectory.path
        )
    }

    private func removeEntryAfterFailedRead(entryDirectory: URL, root: URL, start: AccessHandle) {
        fileMutationLock.lock()
        defer { fileMutationLock.unlock() }

        guard isCurrent(start), FileManager.default.fileExists(atPath: entryDirectory.path) else { return }
        do {
            try FileManager.default.removeItem(at: entryDirectory)
            trackedFootprint = nil
            Self.removeEmptyDirectory(entryDirectory.deletingLastPathComponent())
            Self.removeEmptyDirectory(root)
        } catch {
            if !StorageErrorDiagnostics.isNotFound(error) {
                log.error(
                    "Failed to remove corrupt cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
        }
    }

    private func prepareStagedEntry(
        record: Metadata,
        payload: Data?,
        cacheID: String,
        root: URL,
        symmetricKey: SymmetricKey,
        cachedAtUnixSeconds: TimeInterval
    ) -> PreparedEntry? {
        let stagingDirectory =
            root
            .appendingPathComponent("staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let finalDirectory = Self.entryDirectory(for: cacheID, root: root)

        do {
            try Self.prepareDirectory(root)
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

            let writeOptions: Data.WritingOptions = [.atomic, configuration.fileProtection]
            let metadataPlaintext = try JSONEncoder().encode(record)
            let encryptedMetadata = try Self.seal(
                metadataPlaintext,
                using: symmetricKey,
                authenticatedBy: metadataAAD(for: cacheID)
            )
            try encryptedMetadata.write(
                to: stagingDirectory.appendingPathComponent(configuration.metadataFileName),
                options: writeOptions
            )

            if let payload {
                let encryptedPayload = try Self.seal(
                    payload,
                    using: symmetricKey,
                    authenticatedBy: payloadAAD(for: cacheID)
                )
                try encryptedPayload.write(
                    to: stagingDirectory.appendingPathComponent(configuration.payloadFileName),
                    options: writeOptions
                )
            }

            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: cachedAtUnixSeconds)],
                ofItemAtPath: stagingDirectory.path
            )
            return PreparedEntry(root: root, stagingDirectory: stagingDirectory, finalDirectory: finalDirectory)
        } catch {
            log.error(
                "Failed to stage encrypted cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            discardStagingDirectory(stagingDirectory, root: root)
            return nil
        }
    }

    private func commitPreparedEntry(_ prepared: PreparedEntry, start: AccessHandle) {
        fileMutationLock.lock()
        defer { fileMutationLock.unlock() }

        guard isCurrent(start) else {
            discardPreparedEntry(prepared)
            return
        }

        let isReplacement = FileManager.default.fileExists(atPath: prepared.finalDirectory.path)
        let replacedByteCount = isReplacement ? entryByteCount(at: prepared.finalDirectory) : 0
        let committedByteCount = entryByteCount(at: prepared.stagingDirectory)
        var replacementBackup: URL?

        do {
            try FileManager.default.createDirectory(
                at: prepared.finalDirectory.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if isReplacement {
                let backup =
                    prepared.stagingDirectory.deletingLastPathComponent()
                    .appendingPathComponent("replacement-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.moveItem(at: prepared.finalDirectory, to: backup)
                replacementBackup = backup
            }
            try hooks.beforePreparedEntryMove()
            try FileManager.default.moveItem(at: prepared.stagingDirectory, to: prepared.finalDirectory)
            if let replacementBackup {
                try FileManager.default.removeItem(at: replacementBackup)
                Self.removeEmptyDirectory(replacementBackup.deletingLastPathComponent())
            }
            updateTrackedFootprintAfterCommit(
                isNewEntry: !isReplacement,
                committedByteCount: committedByteCount,
                replacedByteCount: replacedByteCount,
                root: prepared.root
            )
            enforceEvictionPolicy(root: prepared.root)
        } catch {
            log.error(
                "Failed to commit staged cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            discardPreparedEntry(prepared)
            if let replacementBackup, FileManager.default.fileExists(atPath: replacementBackup.path) {
                if FileManager.default.fileExists(atPath: prepared.finalDirectory.path) {
                    try? FileManager.default.removeItem(at: replacementBackup)
                } else {
                    try? FileManager.default.moveItem(at: replacementBackup, to: prepared.finalDirectory)
                }
                Self.removeEmptyDirectory(replacementBackup.deletingLastPathComponent())
            }
            trackedFootprint = nil
        }
    }

    // MARK: - Sweeps, Purges & Eviction

    private func sweepStaleStagingDirectoriesIfNeeded(root: URL) {
        lock.lock()
        if didSweepStagingDirectories {
            lock.unlock()
            return
        }
        lock.unlock()

        fileMutationLock.lock()
        defer { fileMutationLock.unlock() }

        lock.lock()
        if didSweepStagingDirectories {
            lock.unlock()
            return
        }
        let cutoff = sessionStartedAtUnixSeconds
        lock.unlock()

        hooks.beforeStagingSweep()
        removeStaleStagingDirectories(root: root, olderThanUnixSeconds: cutoff)

        lock.lock()
        didSweepStagingDirectories = true
        lock.unlock()
    }

    private func removeStaleStagingDirectories(root: URL, olderThanUnixSeconds cutoff: TimeInterval) {
        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
        guard
            let stagingDirectories = try? FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            )
        else { return }

        for stagingDirectory in stagingDirectories {
            guard Self.isDirectory(stagingDirectory),
                Self.isStaleStagingDirectory(stagingDirectory, olderThanUnixSeconds: cutoff)
            else { continue }
            do {
                try FileManager.default.removeItem(at: stagingDirectory)
            } catch  where !StorageErrorDiagnostics.isNotFound(error) {
                log.error(
                    "Failed to remove stale staging directory: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            } catch {}
        }
        Self.removeEmptyDirectory(stagingRoot)
        Self.removeEmptyDirectory(root)
    }

    @discardableResult
    private func removeEntries(
        root: URL,
        symmetricKey: SymmetricKey,
        shouldRemove: (Metadata, _ cacheID: String) -> Bool
    ) -> Bool {
        guard
            let shardDirectories = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return false }

        var removedAny = false
        for shardDirectory in shardDirectories where shardDirectory.lastPathComponent != "staging" {
            guard
                let entryDirectories = try? FileManager.default.contentsOfDirectory(
                    at: shardDirectory,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
            else { continue }

            for entryDirectory in entryDirectories where Self.isDirectory(entryDirectory) {
                guard case .readable(let metadata) = metadataStatus(in: entryDirectory, symmetricKey: symmetricKey)
                else { continue }
                if shouldRemove(metadata, entryDirectory.lastPathComponent) {
                    do {
                        try FileManager.default.removeItem(at: entryDirectory)
                        removedAny = true
                    } catch  where !StorageErrorDiagnostics.isNotFound(error) {
                        log.error(
                            "Failed to remove cache entry during purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                        )
                    } catch {}
                    Self.removeEmptyDirectory(shardDirectory)
                }
            }
        }
        Self.removeEmptyDirectory(root)
        return removedAny
    }

    private func removeUnreadableEntries(root: URL, symmetricKey: SymmetricKey) {
        guard
            let shardDirectories = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return }

        for shardDirectory in shardDirectories where shardDirectory.lastPathComponent != "staging" {
            guard Self.isDirectory(shardDirectory),
                let entryDirectories = try? FileManager.default.contentsOfDirectory(
                    at: shardDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            else { continue }

            for entryDirectory in entryDirectories where Self.isDirectory(entryDirectory) {
                guard case .corrupt = metadataStatus(in: entryDirectory, symmetricKey: symmetricKey) else {
                    continue
                }
                do {
                    try FileManager.default.removeItem(at: entryDirectory)
                } catch  where !StorageErrorDiagnostics.isNotFound(error) {
                    log.error(
                        "Failed to remove unreadable cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                } catch {}
                Self.removeEmptyDirectory(shardDirectory)
            }
        }
        Self.removeEmptyDirectory(root)
    }

    private func metadataStatus(in entryDirectory: URL, symmetricKey: SymmetricKey) -> MetadataStatus {
        let cacheID = entryDirectory.lastPathComponent
        let metadataURL = entryDirectory.appendingPathComponent(configuration.metadataFileName)
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { return .corrupt }

        let metadataData: Data
        do {
            metadataData = try Data(contentsOf: metadataURL)
        } catch {
            return .unavailable
        }

        guard
            let metadataPlaintext = try? Self.open(
                metadataData,
                using: symmetricKey,
                authenticatedBy: metadataAAD(for: cacheID)
            )
        else { return .corrupt }

        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: metadataPlaintext),
            probe.version != configuration.supportedMetadataVersion
        {
            return .unavailable
        }

        guard let metadata = try? JSONDecoder().decode(Metadata.self, from: metadataPlaintext) else {
            return .corrupt
        }
        return .readable(metadata)
    }

    private func updateTrackedFootprintAfterCommit(
        isNewEntry: Bool,
        committedByteCount: UInt64,
        replacedByteCount: UInt64,
        root: URL
    ) {
        if trackedFootprint == nil {
            trackedFootprint = committedFootprint(root: root)
            hooks.didScanCommittedFootprint()
            return
        }

        let tracked = trackedFootprint!
        let entryCount = isNewEntry ? tracked.entryCount + 1 : tracked.entryCount
        let withoutReplaced =
            tracked.byteCount > replacedByteCount ? tracked.byteCount - replacedByteCount : 0
        trackedFootprint = EncryptedDiskCacheFootprint(
            entryCount: entryCount,
            byteCount: Self.addingWithSaturation(withoutReplaced, committedByteCount)
        )
    }

    private func enforceEvictionPolicy(root: URL) {
        guard let tracked = trackedFootprint else { return }
        let trackedTotalBytes = Self.addingWithSaturation(tracked.byteCount, stagingByteCount(root: root))
        guard
            tracked.entryCount > evictionPolicy.maxEntryCount
                || trackedTotalBytes > evictionPolicy.maxTotalBytes
        else { return }

        let scan = cacheScan(root: root)
        var entries = scan.removableEntries
        var committedBytes = scan.committedFootprint.byteCount
        var totalBytes = Self.addingWithSaturation(committedBytes, scan.stagingByteCount)
        var remainingCount = scan.committedFootprint.entryCount

        guard remainingCount > evictionPolicy.maxEntryCount || totalBytes > evictionPolicy.maxTotalBytes else {
            trackedFootprint = EncryptedDiskCacheFootprint(entryCount: remainingCount, byteCount: committedBytes)
            return
        }

        entries.sort {
            if $0.lastUsedAtUnixSeconds == $1.lastUsedAtUnixSeconds {
                return $0.directory.path < $1.directory.path
            }
            return $0.lastUsedAtUnixSeconds < $1.lastUsedAtUnixSeconds
        }

        for entry in entries {
            guard
                remainingCount > evictionPolicy.maxEntryCount
                    || totalBytes > evictionPolicy.maxTotalBytes
            else { break }

            do {
                try FileManager.default.removeItem(at: entry.directory)
                remainingCount -= 1
                committedBytes = committedBytes > entry.byteCount ? committedBytes - entry.byteCount : 0
                totalBytes = totalBytes > entry.byteCount ? totalBytes - entry.byteCount : 0
                Self.removeEmptyDirectory(entry.directory.deletingLastPathComponent())
            } catch {
                if !StorageErrorDiagnostics.isNotFound(error) {
                    log.error(
                        "Failed to evict cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                }
                continue
            }
        }
        Self.removeEmptyDirectory(root)
        trackedFootprint = EncryptedDiskCacheFootprint(entryCount: remainingCount, byteCount: committedBytes)
    }

    private func committedFootprint(root: URL) -> EncryptedDiskCacheFootprint {
        guard
            let shardDirectories = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return .zero }

        var entryCount = 0
        var byteCount: UInt64 = 0
        for shardDirectory in shardDirectories where shardDirectory.lastPathComponent != "staging" {
            guard Self.isDirectory(shardDirectory),
                let entryDirectories = try? FileManager.default.contentsOfDirectory(
                    at: shardDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            else { continue }

            for entryDirectory in entryDirectories where Self.isDirectory(entryDirectory) {
                entryCount += 1
                byteCount = Self.addingWithSaturation(byteCount, entryByteCount(at: entryDirectory))
            }
        }
        return EncryptedDiskCacheFootprint(entryCount: entryCount, byteCount: byteCount)
    }

    private func cacheScan(root: URL) -> CacheScan {
        let stagedBytes = stagingByteCount(root: root)
        guard
            let shardDirectories = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return CacheScan(removableEntries: [], committedFootprint: .zero, stagingByteCount: stagedBytes)
        }

        var entries: [CacheEntry] = []
        var entryCount = 0
        var byteCount: UInt64 = 0
        for shardDirectory in shardDirectories where shardDirectory.lastPathComponent != "staging" {
            guard Self.isDirectory(shardDirectory),
                let entryDirectories = try? FileManager.default.contentsOfDirectory(
                    at: shardDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            else { continue }

            for entryDirectory in entryDirectories where Self.isDirectory(entryDirectory) {
                let bytes = entryByteCount(at: entryDirectory)
                let timestamp = evictionTimestamp(for: entryDirectory)
                entryCount += 1
                byteCount = Self.addingWithSaturation(byteCount, bytes)
                entries.append(
                    CacheEntry(directory: entryDirectory, lastUsedAtUnixSeconds: timestamp, byteCount: bytes))
            }
        }
        return CacheScan(
            removableEntries: entries,
            committedFootprint: EncryptedDiskCacheFootprint(entryCount: entryCount, byteCount: byteCount),
            stagingByteCount: stagedBytes
        )
    }

    private func evictionTimestamp(for entryDirectory: URL) -> TimeInterval {
        let metadataURL = entryDirectory.appendingPathComponent(configuration.metadataFileName)
        guard
            (try? metadataURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let modifiedAt = try? entryDirectory.resourceValues(
                forKeys: [.contentModificationDateKey]
            ).contentModificationDate
        else {
            return -Double.infinity
        }
        return modifiedAt.timeIntervalSince1970
    }

    private func stagingByteCount(root: URL) -> UInt64 {
        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
        guard
            let stagingDirectories = try? FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return 0 }

        return stagingDirectories.reduce(into: UInt64(0)) { byteCount, stagingDirectory in
            guard Self.isDirectory(stagingDirectory) else { return }
            byteCount = Self.addingWithSaturation(byteCount, entryByteCount(at: stagingDirectory))
        }
    }

    private func entryByteCount(at entryDirectory: URL) -> UInt64 {
        Self.addingWithSaturation(
            Self.fileByteCount(at: entryDirectory.appendingPathComponent(configuration.metadataFileName)),
            Self.fileByteCount(at: entryDirectory.appendingPathComponent(configuration.payloadFileName))
        )
    }

    private func discardPreparedEntry(_ prepared: PreparedEntry) {
        discardStagingDirectory(prepared.stagingDirectory, root: prepared.root)
    }

    private func discardStagingDirectory(_ stagingDirectory: URL, root: URL) {
        do {
            try FileManager.default.removeItem(at: stagingDirectory)
        } catch  where !StorageErrorDiagnostics.isNotFound(error) {
            log.error(
                "Failed to discard staging directory: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        } catch {}
        Self.removeEmptyDirectory(stagingDirectory.deletingLastPathComponent())
        Self.removeEmptyDirectory(root)
    }

    // MARK: - Filesystem & Crypto Helpers

    private func metadataAAD(for cacheID: String) -> Data {
        Data("\(configuration.metadataAADPrefix)|\(cacheID)".utf8)
    }

    private func payloadAAD(for cacheID: String) -> Data {
        Data("\(configuration.payloadAADPrefix)|\(cacheID)".utf8)
    }

    private static func isStaleStagingDirectory(_ directory: URL, olderThanUnixSeconds cutoff: TimeInterval) -> Bool {
        let values = try? directory.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let timestamp =
            values?.contentModificationDate?.timeIntervalSince1970
            ?? values?.creationDate?.timeIntervalSince1970
            ?? 0
        return timestamp < cutoff
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func fileByteCount(at url: URL) -> UInt64 {
        guard
            let values = try? url.resourceValues(forKeys: [
                .totalFileAllocatedSizeKey,
                .fileAllocatedSizeKey,
                .fileSizeKey,
            ])
        else { return 0 }

        let byteCount = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
        return UInt64(Swift.max(0, byteCount))
    }

    private static func addingWithSaturation(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    private static func prepareDirectory(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var rootURL = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try rootURL.setResourceValues(values)
    }

    private static func removeEmptyDirectory(_ directory: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
            contents.isEmpty
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    private static func seal(_ data: Data, using key: SymmetricKey, authenticatedBy aad: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: aad).combined else {
            throw EncryptedDiskCacheKeychainError.invalidSealedBox
        }
        return combined
    }

    private static func open(_ data: Data, using key: SymmetricKey, authenticatedBy aad: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

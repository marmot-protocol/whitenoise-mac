//
//  LinkPreviewDiskCache.swift
//  whitenoise-mac
//
//  Encrypted, HMAC-keyed, bounded LRU on-disk cache for link preview metadata and downsampled
//  preview images. Neither page URLs nor image URLs are stored on disk: every entry is addressed
//  by an HMAC-SHA256 digest derived from the cache's Keychain symmetric key, and both metadata and
//  image payloads are AES-GCM sealed at rest.
//

import CryptoKit
import Foundation
import OSLog
import Security

nonisolated enum LinkPreviewDiskCacheError: LocalizedError {
    case keychainReadFailed(OSStatus)
    case keychainWriteFailed(OSStatus)
    case randomKeyGenerationFailed(OSStatus)
    case invalidKeychainData
    case invalidSealedBox

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed(let status):
            return "Unable to read the link preview cache encryption key from Keychain (\(status))."
        case .keychainWriteFailed(let status):
            return "Unable to store the link preview cache encryption key in Keychain (\(status))."
        case .randomKeyGenerationFailed(let status):
            return "Unable to generate a link preview cache encryption key (\(status))."
        case .invalidKeychainData:
            return "The link preview cache encryption key stored in Keychain is invalid."
        case .invalidSealedBox:
            return "The cached link preview payload is not a valid encrypted record."
        }
    }
}

nonisolated struct LinkPreviewDiskCacheFootprint: Equatable, Sendable {
    static let zero = LinkPreviewDiskCacheFootprint(entryCount: 0, byteCount: 0)

    let entryCount: Int
    let byteCount: UInt64
}

nonisolated enum LinkPreviewDiskCacheLookup: Equatable, Sendable {
    /// Entry was not present, expired, or unreadable.
    case miss
    /// Negative cache hit: this page had no preview metadata.
    case noPreview
    /// Positive cache hit: page title and optional downsampled preview image bytes.
    case preview(title: String?, imageData: Data?)
}

nonisolated enum LinkPreviewDiskCacheKeychain {
    private static let service = AppFlavor.current.linkPreviewCacheKeychainService
    private static let account = "link-preview-cache-v1"
    private static let keyByteCount = 32

    static func symmetricKey() throws -> SymmetricKey {
        if let stored = try storedKeyData() {
            guard stored.count == keyByteCount else {
                throw LinkPreviewDiskCacheError.invalidKeychainData
            }
            return SymmetricKey(data: stored)
        }

        let generated = try randomKeyData()
        do {
            try storeKeyData(generated)
        } catch LinkPreviewDiskCacheError.keychainWriteFailed(errSecDuplicateItem) {
            if let stored = try storedKeyData(), stored.count == keyByteCount {
                return SymmetricKey(data: stored)
            }
            throw LinkPreviewDiskCacheError.invalidKeychainData
        }
        return SymmetricKey(data: generated)
    }

    static func deleteKey() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func storedKeyData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw LinkPreviewDiskCacheError.keychainReadFailed(status)
        }
        guard let data = result as? Data else {
            throw LinkPreviewDiskCacheError.invalidKeychainData
        }
        return data
    }

    private static func storeKeyData(_ data: Data) throws {
        var query = baseQuery()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = data

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw LinkPreviewDiskCacheError.keychainWriteFailed(status)
        }
    }

    private static func randomKeyData() throws -> Data {
        var data = Data(count: keyByteCount)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, baseAddress)
        }
        guard status == errSecSuccess else {
            throw LinkPreviewDiskCacheError.randomKeyGenerationFailed(status)
        }
        return data
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

private actor LinkPreviewDiskCacheStagingCoordinator {
    func perform(_ operation: @Sendable () -> Void) {
        operation()
    }
}

nonisolated final class LinkPreviewDiskCache: @unchecked Sendable {
    typealias DirectoryResolver = @Sendable () throws -> URL
    typealias KeyProvider = @Sendable () throws -> SymmetricKey
    typealias KeyDeleter = @Sendable () -> Void
    typealias TimestampProvider = @Sendable () -> TimeInterval

    nonisolated struct EvictionPolicy: Sendable {
        static let standard = EvictionPolicy(
            maxEntryCount: 2_000,
            maxTotalBytes: 64 * 1024 * 1024,
            positiveTTLSeconds: 14 * 24 * 60 * 60,
            negativeTTLSeconds: 24 * 60 * 60
        )

        let maxEntryCount: Int
        let maxTotalBytes: UInt64
        let positiveTTLSeconds: TimeInterval
        let negativeTTLSeconds: TimeInterval

        init(
            maxEntryCount: Int,
            maxTotalBytes: UInt64,
            positiveTTLSeconds: TimeInterval = 14 * 24 * 60 * 60,
            negativeTTLSeconds: TimeInterval = 24 * 60 * 60
        ) {
            self.maxEntryCount = Swift.max(0, maxEntryCount)
            self.maxTotalBytes = maxTotalBytes
            self.positiveTTLSeconds = Swift.max(0, positiveTTLSeconds)
            self.negativeTTLSeconds = Swift.max(0, negativeTTLSeconds)
        }
    }

    #if DEBUG
        static let shared = AppLaunchConfiguration.isRunningUnderTest ? testProcessScoped() : LinkPreviewDiskCache()

        private static func testProcessScoped() -> LinkPreviewDiskCache {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "whitenoise-mac-tests", directoryHint: .isDirectory)
                .appending(
                    path: "shared-link-preview-cache-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
                    directoryHint: .isDirectory
                )
            return LinkPreviewDiskCache(
                directoryResolver: { root },
                keyProvider: { SymmetricKey(data: Data(repeating: 0x6B, count: 32)) },
                keyDeleter: {}
            )
        }
    #else
        static let shared = LinkPreviewDiskCache()
    #endif

    /// The directory this cache reads and writes, or nil when it cannot be resolved.
    var resolvedDirectoryURL: URL? { try? directoryResolver() }

    private static let log = Logger(subsystem: "com.whitenoise.media", category: "LinkPreviewDiskCache")
    private static let directoryName = "WhiteNoiseLinkPreviewCache"
    private static let versionDirectoryName = "v1"
    private static let metadataFileName = "metadata.bin"
    private static let imageFileName = "image.bin"
    /// Throttle mtime updates on reads so repeated reads within an hour do not churn metadata writes.
    private static let accessTouchIntervalSeconds: TimeInterval = 3_600

    private let directoryResolver: DirectoryResolver
    private let keyProvider: KeyProvider
    private let keyDeleter: KeyDeleter
    private let keyLock = NSLock()
    private var cachedSymmetricKey: SymmetricKey?
    private let timestampProvider: TimestampProvider
    private let evictionPolicy: EvictionPolicy
    private let stagingCoordinator = LinkPreviewDiskCacheStagingCoordinator()
    private let sessionStartedAtUnixSeconds: TimeInterval
    private let lock = NSLock()
    private let fileMutationLock = NSLock()
    private var globalGeneration = 0
    private var accountGenerations: [String: Int] = [:]
    private var purgeSequence = 0
    private var purgeTasks: [Int: ActivePurge] = [:]
    private var didSweepStagingDirectories = false

    init(
        directoryResolver: @escaping DirectoryResolver = LinkPreviewDiskCache.defaultDirectoryURL,
        keyProvider: @escaping KeyProvider = LinkPreviewDiskCacheKeychain.symmetricKey,
        keyDeleter: @escaping KeyDeleter = LinkPreviewDiskCacheKeychain.deleteKey,
        timestampProvider: @escaping TimestampProvider = { Date().timeIntervalSince1970 },
        evictionPolicy: EvictionPolicy = .standard,
        sessionStartedAtUnixSeconds: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.directoryResolver = directoryResolver
        self.keyProvider = keyProvider
        self.keyDeleter = keyDeleter
        self.timestampProvider = timestampProvider
        self.evictionPolicy = evictionPolicy
        self.sessionStartedAtUnixSeconds = sessionStartedAtUnixSeconds
    }

    static func defaultDirectoryURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return directoryURL(baseURL: base)
    }

    static func directoryURL(baseURL: URL) -> URL {
        baseURL
            .appendingPathComponent(AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(versionDirectoryName, isDirectory: true)
    }

    // MARK: - Page Previews

    func cachedPagePreview(for url: URL, accountId: String) async -> LinkPreviewDiskCacheLookup {
        let accountScope = Self.accountScopeDigest(for: accountId)
        await waitForActivePurge(affecting: accountScope)
        guard let start = beginAccess(for: accountScope) else { return .miss }

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
            symmetricKey = try encryptionKey()
        } catch {
            Self.log.error(
                "Failed to prepare link preview cache for read: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return .miss
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)

        let cacheID = Self.hmacEntryID(
            domain: "link-preview-page-v1",
            accountScope: accountScope,
            url: url,
            key: symmetricKey
        )
        let now = timestampProvider()
        let result = await Task.detached(priority: .utility) { [self] in
            readPagePreview(
                cacheID: cacheID,
                accountDigest: accountScope,
                root: root,
                symmetricKey: symmetricKey,
                now: now,
                start: start
            )
        }.value

        guard isCurrent(start) else { return .miss }
        return result
    }

    func storePagePreview(
        for url: URL,
        accountId: String,
        title: String?,
        imageData: Data?,
        hasPreview: Bool
    ) async {
        let accountScope = Self.accountScopeDigest(for: accountId)
        guard let start = beginAccess(for: accountScope) else { return }
        guard !Task.isCancelled else { return }

        let root: URL
        do {
            root = try directoryResolver()
        } catch {
            Self.log.error(
                "Failed to resolve link preview cache directory for write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)
        guard !Task.isCancelled, isCurrent(start) else { return }

        await stagingCoordinator.perform { [self] in
            guard !Task.isCancelled, isCurrent(start) else { return }

            let symmetricKey: SymmetricKey
            do {
                symmetricKey = try encryptionKey()
            } catch {
                Self.log.error(
                    "Failed to obtain link preview cache encryption key for write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
                return
            }
            guard !Task.isCancelled, isCurrent(start) else { return }

            let cacheID = Self.hmacEntryID(
                domain: "link-preview-page-v1",
                accountScope: accountScope,
                url: url,
                key: symmetricKey
            )
            let record = StoredRecord(
                version: 1,
                kind: RecordKind.page.rawValue,
                accountDigest: accountScope,
                hasPreview: hasPreview,
                title: hasPreview ? title : nil,
                hasImage: hasPreview && imageData != nil,
                cachedAtUnixSeconds: timestampProvider()
            )
            guard
                let prepared = Self.prepareStagedEntry(
                    record: record,
                    imageData: hasPreview ? imageData : nil,
                    cacheID: cacheID,
                    root: root,
                    symmetricKey: symmetricKey
                )
            else { return }

            guard !Task.isCancelled else {
                Self.discardPreparedEntry(prepared)
                return
            }
            commitPreparedEntry(prepared, start: start)
        }
    }

    // MARK: - Standalone Preview Images (e.g. Nostr article covers)

    func cachedImageData(for url: URL, accountId: String) async -> Data? {
        let accountScope = Self.accountScopeDigest(for: accountId)
        await waitForActivePurge(affecting: accountScope)
        guard let start = beginAccess(for: accountScope) else { return nil }

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
            symmetricKey = try encryptionKey()
        } catch {
            Self.log.error(
                "Failed to prepare link preview image cache for read: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return nil
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)

        let cacheID = Self.hmacEntryID(
            domain: "link-preview-image-v1",
            accountScope: accountScope,
            url: url,
            key: symmetricKey
        )
        let now = timestampProvider()
        let result = await Task.detached(priority: .utility) { [self] in
            readStandaloneImage(
                cacheID: cacheID,
                accountDigest: accountScope,
                root: root,
                symmetricKey: symmetricKey,
                now: now,
                start: start
            )
        }.value

        guard isCurrent(start) else { return nil }
        return result
    }

    func storeImageData(_ imageData: Data, for url: URL, accountId: String) async {
        guard !imageData.isEmpty else { return }
        let accountScope = Self.accountScopeDigest(for: accountId)
        guard let start = beginAccess(for: accountScope) else { return }
        guard !Task.isCancelled else { return }

        let root: URL
        do {
            root = try directoryResolver()
        } catch {
            Self.log.error(
                "Failed to resolve link preview cache directory for image write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)
        guard !Task.isCancelled, isCurrent(start) else { return }

        await stagingCoordinator.perform { [self] in
            guard !Task.isCancelled, isCurrent(start) else { return }

            let symmetricKey: SymmetricKey
            do {
                symmetricKey = try encryptionKey()
            } catch {
                Self.log.error(
                    "Failed to obtain link preview cache encryption key for image write: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
                return
            }
            guard !Task.isCancelled, isCurrent(start) else { return }

            let cacheID = Self.hmacEntryID(
                domain: "link-preview-image-v1",
                accountScope: accountScope,
                url: url,
                key: symmetricKey
            )
            let record = StoredRecord(
                version: 1,
                kind: RecordKind.image.rawValue,
                accountDigest: accountScope,
                hasPreview: true,
                title: nil,
                hasImage: true,
                cachedAtUnixSeconds: timestampProvider()
            )
            guard
                let prepared = Self.prepareStagedEntry(
                    record: record,
                    imageData: imageData,
                    cacheID: cacheID,
                    root: root,
                    symmetricKey: symmetricKey
                )
            else { return }

            guard !Task.isCancelled else {
                Self.discardPreparedEntry(prepared)
                return
            }
            commitPreparedEntry(prepared, start: start)
        }
    }

    // MARK: - Purging & Footprint

    /// Starts a full purge synchronously advancing the cache generation so no in-flight write can
    /// land after this call returns, even if the caller does not await completion.
    @discardableResult
    func beginPurgeAll(removeEncryptionKey: Bool = false) -> Task<Void, Never> {
        let root: URL?
        do {
            root = try directoryResolver()
        } catch {
            Self.log.error(
                "Failed to resolve link preview cache directory for purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            root = nil
        }
        let handle = beginPurge(scope: .all) { [self] in
            if let root, FileManager.default.fileExists(atPath: root.path) {
                do {
                    try FileManager.default.removeItem(at: root)
                } catch {
                    Self.log.error(
                        "Failed to remove link preview cache directory during purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                }
            }
            if removeEncryptionKey {
                deleteEncryptionKey()
            }
        }
        return Task { [self] in
            await handle.task.value
            finishPurge(handle)
        }
    }

    func purgeAll(removeEncryptionKey: Bool = false) async {
        await beginPurgeAll(removeEncryptionKey: removeEncryptionKey).value
    }

    func purgeAccount(_ accountId: String) async {
        await waitForActivePurge()

        let root: URL
        let symmetricKey: SymmetricKey
        do {
            root = try directoryResolver()
            symmetricKey = try encryptionKey()
        } catch {
            Self.log.error(
                "Failed to prepare link preview cache for account purge: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return
        }
        sweepStaleStagingDirectoriesIfNeeded(root: root)

        let accountDigest = Self.accountScopeDigest(for: accountId)
        let handle = beginPurge(scope: .account(accountDigest)) {
            Self.removeEntries(root: root, symmetricKey: symmetricKey) { $0.accountDigest == accountDigest }
            Self.removeUnreadableEntries(root: root, symmetricKey: symmetricKey)
        }
        await handle.task.value
        finishPurge(handle)
    }

    func footprint() async -> LinkPreviewDiskCacheFootprint {
        await waitForActivePurge()

        return await Task.detached(priority: .utility) { [self] in
            let root: URL
            do {
                root = try directoryResolver()
            } catch {
                return .zero
            }
            return fileMutationLock.withLock {
                let entries = Self.scanEntries(root: root)
                let totalBytes = entries.reduce(UInt64(0)) { partial, entry in
                    let (sum, overflow) = partial.addingReportingOverflow(entry.byteCount)
                    return overflow ? UInt64.max : sum
                }
                return LinkPreviewDiskCacheFootprint(entryCount: entries.count, byteCount: totalBytes)
            }
        }.value
    }

    // MARK: - Key & Digest Helpers

    static func accountScopeDigest(for accountId: String) -> String {
        let normalized = accountId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var data = Data("link-preview-account-v1".utf8)
        data.append(0)
        data.append(contentsOf: normalized.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Keyed HMAC-SHA256 entry identifier so neither raw URLs nor offline URL-guessing probes can
    /// identify cached links on disk without the Keychain key.
    static func hmacEntryID(
        domain: String,
        accountScope: String,
        url: URL,
        key: SymmetricKey
    ) -> String {
        var message = Data(domain.utf8)
        message.append(0)
        message.append(contentsOf: accountScope.utf8)
        message.append(0)
        message.append(contentsOf: url.absoluteString.utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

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

    // MARK: - Internal Types

    private nonisolated enum RecordKind: String {
        case page
        case image
    }

    private nonisolated struct StoredRecord: Codable {
        let version: Int
        let kind: String
        let accountDigest: String
        let hasPreview: Bool
        let title: String?
        let hasImage: Bool
        let cachedAtUnixSeconds: TimeInterval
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

    private nonisolated struct ScannedEntry {
        let directory: URL
        let lastUsedUnixSeconds: TimeInterval
        let byteCount: UInt64
    }

    // MARK: - Generation & Purge Coordination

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

    // MARK: - Read / Write / Eviction

    private func readPagePreview(
        cacheID: String,
        accountDigest: String,
        root: URL,
        symmetricKey: SymmetricKey,
        now: TimeInterval,
        start: AccessHandle
    ) -> LinkPreviewDiskCacheLookup {
        let entryDirectory = Self.entryDirectory(for: cacheID, root: root)
        guard
            let record = readRecord(
                entryDirectory: entryDirectory,
                cacheID: cacheID,
                expectedKind: .page,
                accountDigest: accountDigest,
                root: root,
                symmetricKey: symmetricKey,
                start: start
            )
        else { return .miss }

        let ttl = record.hasPreview ? evictionPolicy.positiveTTLSeconds : evictionPolicy.negativeTTLSeconds
        if now - record.cachedAtUnixSeconds > ttl {
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return .miss
        }

        guard record.hasPreview else {
            touchEntryIfNeeded(entryDirectory: entryDirectory, now: now)
            return .noPreview
        }

        let imageData: Data?
        if record.hasImage {
            guard
                let decrypted = readImage(
                    entryDirectory: entryDirectory,
                    cacheID: cacheID,
                    root: root,
                    symmetricKey: symmetricKey,
                    start: start
                )
            else { return .miss }
            imageData = decrypted
        } else {
            imageData = nil
        }

        touchEntryIfNeeded(entryDirectory: entryDirectory, now: now)
        return .preview(title: record.title, imageData: imageData)
    }

    private func readStandaloneImage(
        cacheID: String,
        accountDigest: String,
        root: URL,
        symmetricKey: SymmetricKey,
        now: TimeInterval,
        start: AccessHandle
    ) -> Data? {
        let entryDirectory = Self.entryDirectory(for: cacheID, root: root)
        guard
            let record = readRecord(
                entryDirectory: entryDirectory,
                cacheID: cacheID,
                expectedKind: .image,
                accountDigest: accountDigest,
                root: root,
                symmetricKey: symmetricKey,
                start: start
            )
        else { return nil }

        if now - record.cachedAtUnixSeconds > evictionPolicy.positiveTTLSeconds {
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }

        guard record.hasImage,
            let imageData = readImage(
                entryDirectory: entryDirectory,
                cacheID: cacheID,
                root: root,
                symmetricKey: symmetricKey,
                start: start
            )
        else { return nil }

        touchEntryIfNeeded(entryDirectory: entryDirectory, now: now)
        return imageData
    }

    private func readRecord(
        entryDirectory: URL,
        cacheID: String,
        expectedKind: RecordKind,
        accountDigest: String,
        root: URL,
        symmetricKey: SymmetricKey,
        start: AccessHandle
    ) -> StoredRecord? {
        let metadataURL = entryDirectory.appendingPathComponent(Self.metadataFileName)
        let metadataData: Data
        do {
            metadataData = try Data(contentsOf: metadataURL)
        } catch {
            if !StorageErrorDiagnostics.isNotFound(error) {
                Self.log.error(
                    "Failed to read link preview cache metadata: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
            return nil
        }

        let record: StoredRecord
        do {
            let plaintext = try Self.open(
                metadataData,
                using: symmetricKey,
                authenticatedBy: Self.metadataAAD(for: cacheID)
            )
            record = try JSONDecoder().decode(StoredRecord.self, from: plaintext)
        } catch {
            Self.log.error(
                "Failed to decrypt link preview metadata; reclaiming entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }

        guard record.version == 1,
            record.kind == expectedKind.rawValue,
            record.accountDigest == accountDigest
        else {
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }
        return record
    }

    private func readImage(
        entryDirectory: URL,
        cacheID: String,
        root: URL,
        symmetricKey: SymmetricKey,
        start: AccessHandle
    ) -> Data? {
        let imageURL = entryDirectory.appendingPathComponent(Self.imageFileName)
        let encrypted: Data
        do {
            encrypted = try Data(contentsOf: imageURL)
        } catch {
            if StorageErrorDiagnostics.isNotFound(error) {
                removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            } else {
                Self.log.error(
                    "Failed to read link preview image payload: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
            return nil
        }

        do {
            return try Self.open(
                encrypted,
                using: symmetricKey,
                authenticatedBy: Self.imageAAD(for: cacheID)
            )
        } catch {
            Self.log.error(
                "Failed to decrypt link preview image; reclaiming entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            removeEntryAfterFailedRead(entryDirectory: entryDirectory, root: root, start: start)
            return nil
        }
    }

    private func touchEntryIfNeeded(entryDirectory: URL, now: TimeInterval) {
        let values = try? entryDirectory.resourceValues(forKeys: [.contentModificationDateKey])
        let lastUsed = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard now - lastUsed >= Self.accessTouchIntervalSeconds else { return }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)],
            ofItemAtPath: entryDirectory.path
        )
    }

    private func removeEntryAfterFailedRead(entryDirectory: URL, root: URL, start: AccessHandle) {
        fileMutationLock.lock()
        defer { fileMutationLock.unlock() }
        guard isCurrent(start), FileManager.default.fileExists(atPath: entryDirectory.path) else { return }
        try? FileManager.default.removeItem(at: entryDirectory)
        Self.removeEmptyDirectory(entryDirectory.deletingLastPathComponent())
        Self.removeEmptyDirectory(root)
    }

    private static func prepareStagedEntry(
        record: StoredRecord,
        imageData: Data?,
        cacheID: String,
        root: URL,
        symmetricKey: SymmetricKey
    ) -> PreparedEntry? {
        let stagingDirectory =
            root
            .appendingPathComponent("staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let finalDirectory = entryDirectory(for: cacheID, root: root)

        do {
            try prepareDirectory(root)
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

            let metadataPlaintext = try JSONEncoder().encode(record)
            let encryptedMetadata = try seal(
                metadataPlaintext,
                using: symmetricKey,
                authenticatedBy: metadataAAD(for: cacheID)
            )
            try encryptedMetadata.write(
                to: stagingDirectory.appendingPathComponent(metadataFileName),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )

            if let imageData {
                let encryptedImage = try seal(
                    imageData,
                    using: symmetricKey,
                    authenticatedBy: imageAAD(for: cacheID)
                )
                try encryptedImage.write(
                    to: stagingDirectory.appendingPathComponent(imageFileName),
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
            }

            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: record.cachedAtUnixSeconds)],
                ofItemAtPath: stagingDirectory.path
            )
            return PreparedEntry(root: root, stagingDirectory: stagingDirectory, finalDirectory: finalDirectory)
        } catch {
            log.error(
                "Failed to stage encrypted link preview entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            discardStagingDirectory(stagingDirectory, root: root)
            return nil
        }
    }

    private func commitPreparedEntry(_ prepared: PreparedEntry, start: AccessHandle) {
        fileMutationLock.lock()
        defer { fileMutationLock.unlock() }

        guard isCurrent(start) else {
            Self.discardPreparedEntry(prepared)
            return
        }

        let isReplacement = FileManager.default.fileExists(atPath: prepared.finalDirectory.path)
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
            try FileManager.default.moveItem(at: prepared.stagingDirectory, to: prepared.finalDirectory)
            if let replacementBackup {
                try? FileManager.default.removeItem(at: replacementBackup)
                Self.removeEmptyDirectory(replacementBackup.deletingLastPathComponent())
            }
            enforceEvictionPolicy(root: prepared.root)
        } catch {
            Self.log.error(
                "Failed to commit staged link preview entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            Self.discardPreparedEntry(prepared)
            if let replacementBackup, FileManager.default.fileExists(atPath: replacementBackup.path) {
                if FileManager.default.fileExists(atPath: prepared.finalDirectory.path) {
                    try? FileManager.default.removeItem(at: replacementBackup)
                } else {
                    try? FileManager.default.moveItem(at: replacementBackup, to: prepared.finalDirectory)
                }
                Self.removeEmptyDirectory(replacementBackup.deletingLastPathComponent())
            }
        }
    }

    private func enforceEvictionPolicy(root: URL) {
        var entries = Self.scanEntries(root: root)
        var totalBytes = entries.reduce(UInt64(0)) { partial, entry in
            let (sum, overflow) = partial.addingReportingOverflow(entry.byteCount)
            return overflow ? UInt64.max : sum
        }
        guard entries.count > evictionPolicy.maxEntryCount || totalBytes > evictionPolicy.maxTotalBytes else {
            return
        }
        entries.sort { lhs, rhs in
            if lhs.lastUsedUnixSeconds != rhs.lastUsedUnixSeconds {
                return lhs.lastUsedUnixSeconds < rhs.lastUsedUnixSeconds
            }
            return lhs.directory.path < rhs.directory.path
        }

        var remainingCount = entries.count
        for entry in entries {
            guard remainingCount > evictionPolicy.maxEntryCount || totalBytes > evictionPolicy.maxTotalBytes else {
                break
            }
            do {
                try FileManager.default.removeItem(at: entry.directory)
                remainingCount -= 1
                totalBytes = totalBytes > entry.byteCount ? totalBytes - entry.byteCount : 0
                Self.removeEmptyDirectory(entry.directory.deletingLastPathComponent())
            } catch {
                if !StorageErrorDiagnostics.isNotFound(error) {
                    Self.log.error(
                        "Failed to evict link preview cache entry: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                    )
                }
            }
        }
        Self.removeEmptyDirectory(root)
    }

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

        Self.removeStaleStagingDirectories(root: root, olderThanUnixSeconds: cutoff)

        lock.lock()
        didSweepStagingDirectories = true
        lock.unlock()
    }

    private static func removeStaleStagingDirectories(root: URL, olderThanUnixSeconds cutoff: TimeInterval) {
        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
        guard
            let items = try? FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            )
        else { return }

        for item in items {
            let values = try? item.resourceValues(forKeys: [
                .isDirectoryKey, .contentModificationDateKey, .creationDateKey,
            ])
            guard values?.isDirectory == true else { continue }
            let timestamp =
                values?.contentModificationDate?.timeIntervalSince1970
                ?? values?.creationDate?.timeIntervalSince1970
                ?? 0
            guard timestamp < cutoff else { continue }
            try? FileManager.default.removeItem(at: item)
        }
        removeEmptyDirectory(stagingRoot)
        removeEmptyDirectory(root)
    }

    private static func removeEntries(
        root: URL,
        symmetricKey: SymmetricKey,
        matching predicate: (StoredRecord) -> Bool
    ) {
        for entry in scanEntries(root: root) {
            let cacheID = entry.directory.lastPathComponent
            let metadataURL = entry.directory.appendingPathComponent(metadataFileName)
            guard let data = try? Data(contentsOf: metadataURL),
                let plaintext = try? open(data, using: symmetricKey, authenticatedBy: metadataAAD(for: cacheID)),
                let record = try? JSONDecoder().decode(StoredRecord.self, from: plaintext)
            else { continue }
            guard predicate(record) else { continue }
            try? FileManager.default.removeItem(at: entry.directory)
            removeEmptyDirectory(entry.directory.deletingLastPathComponent())
        }
        removeEmptyDirectory(root)
    }

    private static func removeUnreadableEntries(root: URL, symmetricKey: SymmetricKey) {
        for entry in scanEntries(root: root) {
            let cacheID = entry.directory.lastPathComponent
            let metadataURL = entry.directory.appendingPathComponent(metadataFileName)
            guard let data = try? Data(contentsOf: metadataURL) else {
                try? FileManager.default.removeItem(at: entry.directory)
                removeEmptyDirectory(entry.directory.deletingLastPathComponent())
                continue
            }
            let readable =
                (try? open(data, using: symmetricKey, authenticatedBy: metadataAAD(for: cacheID)))
                .flatMap { try? JSONDecoder().decode(StoredRecord.self, from: $0) } != nil
            if !readable {
                try? FileManager.default.removeItem(at: entry.directory)
                removeEmptyDirectory(entry.directory.deletingLastPathComponent())
            }
        }
        removeEmptyDirectory(root)
    }

    private static func scanEntries(root: URL) -> [ScannedEntry] {
        guard FileManager.default.fileExists(atPath: root.path),
            let shardDirs = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }

        var results: [ScannedEntry] = []
        for shard in shardDirs {
            guard shard.lastPathComponent != "staging", isDirectory(shard),
                let entryDirs = try? FileManager.default.contentsOfDirectory(
                    at: shard,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                )
            else { continue }

            for entryDir in entryDirs where isDirectory(entryDir) {
                let values = try? entryDir.resourceValues(forKeys: [.contentModificationDateKey])
                let lastUsed = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                let bytes = directoryByteCount(at: entryDir)
                results.append(
                    ScannedEntry(directory: entryDir, lastUsedUnixSeconds: lastUsed, byteCount: bytes)
                )
            }
        }
        return results
    }

    private static func directoryByteCount(at directory: URL) -> UInt64 {
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        else { return 0 }
        var total: UInt64 = 0
        for file in files {
            let values = try? file.resourceValues(
                forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            )
            let size = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? values?.fileSize ?? 0
            if size > 0 {
                let (sum, overflow) = total.addingReportingOverflow(UInt64(size))
                total = overflow ? UInt64.max : sum
            }
        }
        return total
    }

    private static func entryDirectory(for cacheID: String, root: URL) -> URL {
        let shard = String(cacheID.prefix(2))
        return
            root
            .appendingPathComponent(shard, isDirectory: true)
            .appendingPathComponent(cacheID, isDirectory: true)
    }

    private static func prepareDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private static func discardPreparedEntry(_ prepared: PreparedEntry) {
        discardStagingDirectory(prepared.stagingDirectory, root: prepared.root)
    }

    private static func discardStagingDirectory(_ stagingDirectory: URL, root: URL) {
        try? FileManager.default.removeItem(at: stagingDirectory)
        removeEmptyDirectory(stagingDirectory.deletingLastPathComponent())
        removeEmptyDirectory(root)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func removeEmptyDirectory(_ directory: URL) {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
            contents.isEmpty
        else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - CryptoKit AES-GCM

    private static func metadataAAD(for cacheID: String) -> Data {
        Data("link-preview-metadata-v1|\(cacheID)".utf8)
    }

    private static func imageAAD(for cacheID: String) -> Data {
        Data("link-preview-image-v1|\(cacheID)".utf8)
    }

    private static func seal(_ plaintext: Data, using key: SymmetricKey, authenticatedBy aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else {
            throw LinkPreviewDiskCacheError.invalidSealedBox
        }
        return combined
    }

    private static func open(_ ciphertext: Data, using key: SymmetricKey, authenticatedBy aad: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

//
//  LinkPreviewDiskCache.swift
//  whitenoise-mac
//
//  Encrypted, HMAC-keyed, bounded LRU on-disk cache for link preview metadata and downsampled
//  preview images, built on `EncryptedDiskCacheEngine`. Neither page URLs nor image URLs are
//  stored on disk: every entry is addressed by an HMAC-SHA256 digest derived from the cache's
//  Keychain symmetric key, and both metadata and image bytes are AES-GCM sealed at rest.
//

import CryptoKit
import Foundation

typealias LinkPreviewDiskCacheFootprint = EncryptedDiskCacheFootprint

nonisolated enum LinkPreviewDiskCacheLookup: Equatable, Sendable {
    /// Entry was not present, expired, or unreadable.
    case miss
    /// Negative cache hit: this page had no preview metadata.
    case noPreview
    /// Positive cache hit: page title and optional downsampled preview image bytes.
    case preview(title: String?, imageData: Data?)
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

    var resolvedDirectoryURL: URL? { engine.resolvedDirectoryURL }

    private static let directoryName = "WhiteNoiseLinkPreviewCache"
    private static let versionDirectoryName = "v1"
    private static let accessTouchIntervalSeconds: TimeInterval = 3_600
    private static let maximumExpirationSweepIntervalSeconds: TimeInterval = 6 * 3_600
    private static let keychain = EncryptedDiskCacheKeychain(
        service: AppFlavor.current.linkPreviewCacheKeychainService,
        account: "link-preview-cache-v1"
    )

    private let engine: EncryptedDiskCacheEngine<StoredRecord>
    private let timestampProvider: TimestampProvider
    private let positiveTTLSeconds: TimeInterval
    private let negativeTTLSeconds: TimeInterval
    private let expirationSweepIntervalSeconds: TimeInterval
    private let sweepLock = NSLock()
    private var lastExpirationSweepUnixSeconds: TimeInterval?

    init(
        directoryResolver: @escaping DirectoryResolver = LinkPreviewDiskCache.defaultDirectoryURL,
        keyProvider: @escaping KeyProvider = { try LinkPreviewDiskCache.keychain.symmetricKey() },
        keyDeleter: @escaping KeyDeleter = { LinkPreviewDiskCache.keychain.deleteKey() },
        timestampProvider: @escaping TimestampProvider = { Date().timeIntervalSince1970 },
        evictionPolicy: EvictionPolicy = .standard,
        sessionStartedAtUnixSeconds: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.timestampProvider = timestampProvider
        self.positiveTTLSeconds = evictionPolicy.positiveTTLSeconds
        self.negativeTTLSeconds = evictionPolicy.negativeTTLSeconds
        self.expirationSweepIntervalSeconds = min(
            Self.maximumExpirationSweepIntervalSeconds,
            min(evictionPolicy.positiveTTLSeconds, evictionPolicy.negativeTTLSeconds)
        )
        self.engine = EncryptedDiskCacheEngine(
            configuration: .init(
                metadataFileName: "metadata.bin",
                payloadFileName: "image.bin",
                metadataAADPrefix: "link-preview-metadata-v1",
                payloadAADPrefix: "link-preview-image-v1",
                fileProtection: .completeFileProtectionUntilFirstUserAuthentication,
                logCategory: "LinkPreviewDiskCache"
            ),
            directoryResolver: directoryResolver,
            keyProvider: keyProvider,
            keyDeleter: keyDeleter,
            timestampProvider: timestampProvider,
            evictionPolicy: .init(
                maxEntryCount: evictionPolicy.maxEntryCount,
                maxTotalBytes: evictionPolicy.maxTotalBytes
            ),
            sessionStartedAtUnixSeconds: sessionStartedAtUnixSeconds
        )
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

    // MARK: - Reads & Writes

    func cachedPagePreview(for url: URL, accountIdHex: String) async -> LinkPreviewDiskCacheLookup {
        guard let hit = await readEntry(kind: .page, url: url, accountIdHex: accountIdHex) else {
            return .miss
        }
        guard hit.metadata.hasPreview else { return .noPreview }
        return .preview(title: hit.metadata.title, imageData: hit.payload)
    }

    func storePagePreview(
        for url: URL,
        accountIdHex: String,
        title: String?,
        imageData: Data?,
        hasPreview: Bool
    ) async {
        await storeEntry(
            kind: .page,
            url: url,
            accountIdHex: accountIdHex,
            hasPreview: hasPreview,
            title: hasPreview ? title : nil,
            imageData: hasPreview ? imageData : nil
        )
    }

    func cachedImageData(for url: URL, accountIdHex: String) async -> Data? {
        guard let hit = await readEntry(kind: .image, url: url, accountIdHex: accountIdHex),
            hit.metadata.hasImage
        else { return nil }
        return hit.payload
    }

    func storeImageData(_ imageData: Data, for url: URL, accountIdHex: String) async {
        guard !imageData.isEmpty else { return }
        await storeEntry(
            kind: .image,
            url: url,
            accountIdHex: accountIdHex,
            hasPreview: true,
            title: nil,
            imageData: imageData
        )
    }

    // MARK: - Purging & Footprint

    @discardableResult
    func beginPurgeAll(removeEncryptionKey: Bool = false) -> Task<Void, Never> {
        engine.beginPurgeAll(removeEncryptionKey: removeEncryptionKey)
    }

    func purgeAll(removeEncryptionKey: Bool = false) async {
        await engine.purgeAll(removeEncryptionKey: removeEncryptionKey)
    }

    func purgeAccount(_ accountIdHex: String) async {
        await engine.purgeAccount(Self.accountScopeDigest(for: accountIdHex))
    }

    func footprint() async -> LinkPreviewDiskCacheFootprint {
        await sweepExpiredIfNeeded()
        return await engine.footprint()
    }

    /// Removes every entry whose original `cachedAtUnixSeconds` has exceeded its TTL without
    /// requiring callers to look up each URL. Runs automatically on first cache access per launch
    /// and periodically thereafter.
    func sweepExpiredIfNeeded() async {
        let now = timestampProvider()
        let shouldSweep = sweepLock.withLock { () -> Bool in
            if let last = lastExpirationSweepUnixSeconds,
                now - last < expirationSweepIntervalSeconds
            {
                return false
            }
            lastExpirationSweepUnixSeconds = now
            return true
        }
        guard shouldSweep else { return }

        let positiveTTL = positiveTTLSeconds
        let negativeTTL = negativeTTLSeconds
        await engine.sweepEntries { record, sweepNow in
            let ttl = record.hasPreview ? positiveTTL : negativeTTL
            return sweepNow - record.cachedAtUnixSeconds > ttl
        }
    }

    // MARK: - Digest & Shared Entry Helpers

    static func accountScopeDigest(for accountIdHex: String) -> String {
        let normalized = accountIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

    private func readEntry(
        kind: RecordKind,
        url: URL,
        accountIdHex: String
    ) async -> (metadata: StoredRecord, payload: Data?)? {
        await sweepExpiredIfNeeded()
        let accountScope = Self.accountScopeDigest(for: accountIdHex)
        let positiveTTL = positiveTTLSeconds
        let negativeTTL = negativeTTLSeconds
        let domain = kind.hmacDomain
        return await engine.read(
            accountDigest: accountScope,
            cacheID: { key in
                Self.hmacEntryID(domain: domain, accountScope: accountScope, url: url, key: key)
            },
            validateMetadata: { record, now in
                guard record.kind == kind.rawValue, record.accountDigest == accountScope else { return false }
                let ttl = record.hasPreview ? positiveTTL : negativeTTL
                return now - record.cachedAtUnixSeconds <= ttl
            },
            requiresPayload: { record in
                record.hasPreview && record.hasImage
            },
            onHit: { _, entryDirectory, now in
                Self.touchEntryIfNeeded(entryDirectory: entryDirectory, now: now)
            }
        )
    }

    private func storeEntry(
        kind: RecordKind,
        url: URL,
        accountIdHex: String,
        hasPreview: Bool,
        title: String?,
        imageData: Data?
    ) async {
        await sweepExpiredIfNeeded()
        let accountScope = Self.accountScopeDigest(for: accountIdHex)
        let domain = kind.hmacDomain
        await engine.store(
            accountDigest: accountScope,
            cacheID: { key in
                Self.hmacEntryID(domain: domain, accountScope: accountScope, url: url, key: key)
            },
            metadata: { cachedAt in
                StoredRecord(
                    version: 1,
                    kind: kind.rawValue,
                    accountDigest: accountScope,
                    hasPreview: hasPreview,
                    title: title,
                    hasImage: hasPreview && imageData != nil,
                    cachedAtUnixSeconds: cachedAt
                )
            },
            payload: imageData
        )
    }

    private static func touchEntryIfNeeded(entryDirectory: URL, now: TimeInterval) {
        let values = try? entryDirectory.resourceValues(forKeys: [.contentModificationDateKey])
        let lastUsed = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard now - lastUsed >= accessTouchIntervalSeconds else { return }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: now)],
            ofItemAtPath: entryDirectory.path
        )
    }

    private nonisolated enum RecordKind: String, Sendable {
        case page
        case image

        var hmacDomain: String {
            switch self {
            case .page: "link-preview-page-v1"
            case .image: "link-preview-image-v1"
            }
        }
    }

    private nonisolated struct StoredRecord: EncryptedDiskCacheMetadata {
        let version: Int
        let kind: String
        let accountDigest: String
        let hasPreview: Bool
        let title: String?
        let hasImage: Bool
        let cachedAtUnixSeconds: TimeInterval
    }
}

import CryptoKit
import Foundation
import MarmotKit
import Security

nonisolated struct MessageMediaDiskCacheKey: Hashable, Sendable {
    let accountId: String
    let groupIdHex: String
    let ciphertextSha256: String
    let plaintextSha256: String

    init(accountId: String, groupIdHex: String, ciphertextSha256: String, plaintextSha256: String) {
        self.accountId = accountId
        self.groupIdHex = groupIdHex
        self.ciphertextSha256 = ciphertextSha256.lowercased()
        self.plaintextSha256 = plaintextSha256.lowercased()
    }

    init(accountId: String, groupIdHex: String, reference: MediaAttachmentReferenceFfi) {
        self.init(
            accountId: accountId, groupIdHex: groupIdHex,
            ciphertextSha256: reference.ciphertextSha256, plaintextSha256: reference.plaintextSha256)
    }

    var cacheID: String {
        Self.hexDigest("media-cache-v1", accountId, groupIdHex, ciphertextSha256, plaintextSha256)
    }

    var accountDigest: String {
        Self.accountDigest(for: accountId)
    }

    var payloadID: String {
        "disk|\(cacheID)"
    }

    /// The digest bytes are addressed by — `plaintextSha256` in a media reference, and what the cache
    /// verifies a plaintext it read back against. Shared so an attachment staged in the composer and
    /// the published row that carries it are keyed by the same one value.
    static func plaintextDigest(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDigest(_ parts: String...) -> String {
        var data = Data()
        for part in parts {
            data.append(contentsOf: part.utf8)
            data.append(0)
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func accountDigest(for accountId: String) -> String {
        hexDigest("media-cache-account-v1", accountId)
    }
}

enum MessageMediaDiskCacheError: LocalizedError {
    case keychainReadFailed(OSStatus)
    case keychainWriteFailed(OSStatus)
    case randomKeyGenerationFailed(OSStatus)
    case invalidKeychainData
    case invalidSealedBox

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed(let status):
            return String(
                format: L10n.string("Unable to read the media cache encryption key from Keychain (%@)."),
                String(status))
        case .keychainWriteFailed(let status):
            return String(
                format: L10n.string("Unable to store the media cache encryption key in Keychain (%@)."),
                String(status))
        case .randomKeyGenerationFailed(let status):
            return String(
                format: L10n.string("Unable to generate a media cache encryption key (%@)."), String(status))
        case .invalidKeychainData:
            return L10n.string("The media cache encryption key stored in Keychain is invalid.")
        case .invalidSealedBox:
            return L10n.string("The cached media payload is not a valid encrypted record.")
        }
    }
}

typealias MessageMediaDiskCacheFootprint = EncryptedDiskCacheFootprint

nonisolated enum MessageMediaDiskCacheKeychain {
    private static let keychain = EncryptedDiskCacheKeychain(
        service: AppFlavor.current.mediaCacheKeychainService,
        account: "media-cache-v1"
    )

    static func symmetricKey() throws -> SymmetricKey {
        do {
            return try keychain.symmetricKey()
        } catch let error as EncryptedDiskCacheKeychainError {
            throw Self.mappedError(error)
        }
    }

    static func deleteKey() {
        keychain.deleteKey()
    }

    private static func mappedError(_ error: EncryptedDiskCacheKeychainError) -> MessageMediaDiskCacheError {
        switch error {
        case .keychainReadFailed(let status): return .keychainReadFailed(status)
        case .keychainWriteFailed(let status): return .keychainWriteFailed(status)
        case .randomKeyGenerationFailed(let status): return .randomKeyGenerationFailed(status)
        case .invalidKeychainData: return .invalidKeychainData
        case .invalidSealedBox: return .invalidSealedBox
        }
    }
}

nonisolated final class MessageMediaDiskCache: @unchecked Sendable {
    typealias DirectoryResolver = @Sendable () throws -> URL
    typealias KeyProvider = @Sendable () throws -> SymmetricKey
    typealias KeyDeleter = @Sendable () -> Void
    typealias TimestampProvider = @Sendable () -> TimeInterval

    nonisolated struct EvictionPolicy: Sendable {
        static let standard = EvictionPolicy(
            maxEntryCount: 2_048,
            maxTotalBytes: 512 * 1024 * 1024
        )

        let maxEntryCount: Int
        let maxTotalBytes: UInt64

        init(maxEntryCount: Int, maxTotalBytes: UInt64) {
            self.maxEntryCount = Swift.max(0, maxEntryCount)
            self.maxTotalBytes = maxTotalBytes
        }
    }

    /// Points inside the cache's file work where a caller can run code: a test uses them to
    /// pause a store or a staging sweep at an exact step, fail a move, or count footprint scans.
    /// Production passes `.none`, whose closures do nothing, and runs the same code path.
    nonisolated struct Hooks: Sendable {
        /// Runs once, before the first staging sweep removes directories a previous process left.
        var beforeStagingSweep: @Sendable () -> Void = {}
        /// Runs while a commit holds the file-mutation lock, just before the prepared entry is
        /// moved into place. Throwing fails that commit as a failed move would.
        var beforePreparedEntryMove: @Sendable () throws -> Void = {}
        /// Runs after a commit had to rescan the committed footprint because it was not tracked.
        /// Runs while the commit holds the file-mutation lock.
        var didScanCommittedFootprint: @Sendable () -> Void = {}

        static let none = Hooks()
    }

    #if DEBUG
        /// The app-wide cache.
        ///
        /// Under a test run this deliberately resolves somewhere other than the real
        /// Application Support directory and the real Keychain. `WorkspaceState`'s
        /// `mediaDiskCache` parameter defaults to this instance, and the overwhelming
        /// majority of tests never think about media, so a single test that stored one
        /// payload used to leave an encrypted record in the installed app's cache —
        /// where a later run would read it back and pass, or fail, for reasons that had
        /// nothing to do with the test.
        static let shared = AppLaunchConfiguration.isRunningUnderTest ? testProcessScoped() : MessageMediaDiskCache()

        /// A cache scoped to this test process: a fresh temporary directory that no
        /// later run can name, and a fixed in-memory key so nothing prompts for
        /// Keychain access mid-suite.
        ///
        /// This is the floor, not per-test isolation — a test that asserts on cache
        /// contents should still build its own with `makeIsolated`.
        private static func testProcessScoped() -> MessageMediaDiskCache {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "whitenoise-mac-tests", directoryHint: .isDirectory)
                .appending(
                    path: "shared-media-cache-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
                    directoryHint: .isDirectory
                )
            return MessageMediaDiskCache(
                directoryResolver: { root },
                keyProvider: { SymmetricKey(data: Data(repeating: 0x5A, count: 32)) },
                keyDeleter: {}
            )
        }
    #else
        static let shared = MessageMediaDiskCache()
    #endif

    var resolvedDirectoryURL: URL? { engine.resolvedDirectoryURL }

    private static let directoryName = "WhiteNoiseMediaCache"
    private static let versionDirectoryName = "v1"

    private let engine: EncryptedDiskCacheEngine<Metadata>

    init(
        directoryResolver: @escaping DirectoryResolver = MessageMediaDiskCache.defaultDirectoryURL,
        keyProvider: @escaping KeyProvider = MessageMediaDiskCacheKeychain.symmetricKey,
        keyDeleter: @escaping KeyDeleter = MessageMediaDiskCacheKeychain.deleteKey,
        timestampProvider: @escaping TimestampProvider = { Date().timeIntervalSince1970 },
        evictionPolicy: EvictionPolicy = .standard,
        sessionStartedAtUnixSeconds: TimeInterval = Date().timeIntervalSince1970,
        hooks: Hooks = .none
    ) {
        self.engine = EncryptedDiskCacheEngine(
            configuration: .init(
                metadataFileName: "metadata.bin",
                payloadFileName: "payload.bin",
                metadataAADPrefix: "white-noise-media-cache-metadata-v1",
                payloadAADPrefix: "white-noise-media-cache-payload-v1",
                fileProtection: .completeFileProtection,
                logCategory: "MessageMediaDiskCache"
            ),
            directoryResolver: directoryResolver,
            keyProvider: keyProvider,
            keyDeleter: keyDeleter,
            timestampProvider: timestampProvider,
            evictionPolicy: .init(
                maxEntryCount: evictionPolicy.maxEntryCount,
                maxTotalBytes: evictionPolicy.maxTotalBytes
            ),
            sessionStartedAtUnixSeconds: sessionStartedAtUnixSeconds,
            hooks: .init(
                beforeStagingSweep: hooks.beforeStagingSweep,
                beforePreparedEntryMove: hooks.beforePreparedEntryMove,
                didScanCommittedFootprint: hooks.didScanCommittedFootprint
            )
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

    static func entryDirectory(for key: MessageMediaDiskCacheKey, root: URL) -> URL {
        EncryptedDiskCacheEngine<Metadata>.entryDirectory(for: key.cacheID, root: root)
    }

    func cachedDownload(for key: MessageMediaDiskCacheKey) async -> MessageMediaDownload? {
        guard
            let hit = await engine.read(
                accountDigest: key.accountDigest,
                cacheID: { _ in key.cacheID },
                validateMetadata: { metadata, _ in
                    metadata.accountDigest == key.accountDigest
                        && metadata.ciphertextSha256 == key.ciphertextSha256
                        && metadata.plaintextSha256 == key.plaintextSha256
                },
                requiresPayload: { _ in true }
            ),
            let plaintext = hit.payload
        else { return nil }

        let metadata = hit.metadata
        return MessageMediaDownload(
            payload: DownloadedMediaPayload(id: key.payloadID, data: plaintext),
            fileName: metadata.fileName,
            mediaType: metadata.mediaType,
            sizeBytes: metadata.sizeBytes,
            verifiedKind: VerificationCoding.decodeKind(metadata.verifiedKind),
            verifiedOpenClass: VerificationCoding.decodeOpenClass(metadata.verifiedOpenClass),
            verifiedDeclaredMatch: VerificationCoding.decodeDeclaredMatch(metadata.verifiedDeclaredMatch),
            declaredMediaType: metadata.declaredMediaType
        )
    }

    func store(_ download: MessageMediaDownload, for key: MessageMediaDiskCacheKey) async {
        let plaintext = download.payload.data

        await engine.store(
            accountDigest: key.accountDigest,
            cacheID: { _ in key.cacheID },
            metadata: { cachedAt in
                Metadata(
                    version: 1,
                    accountDigest: key.accountDigest,
                    ciphertextSha256: key.ciphertextSha256,
                    plaintextSha256: key.plaintextSha256,
                    fileName: download.fileName,
                    mediaType: download.mediaType,
                    sizeBytes: download.sizeBytes,
                    cachedAtUnixSeconds: cachedAt,
                    verifiedKind: VerificationCoding.encode(download.verifiedKind),
                    verifiedOpenClass: VerificationCoding.encode(download.verifiedOpenClass),
                    verifiedDeclaredMatch: VerificationCoding.encode(download.verifiedDeclaredMatch),
                    declaredMediaType: download.declaredMediaType
                )
            },
            payload: plaintext,
            validatePayload: {
                MessageMediaDiskCacheKey.plaintextDigest(for: plaintext) == key.plaintextSha256
            }
        )
    }

    func purgeAll(removeEncryptionKey: Bool = false) async {
        await engine.purgeAll(removeEncryptionKey: removeEncryptionKey)
    }

    func footprint() async -> MessageMediaDiskCacheFootprint {
        await engine.footprint()
    }

    func purgeAccount(_ accountId: String) async {
        await engine.purgeAccount(MessageMediaDiskCacheKey.accountDigest(for: accountId))
    }

    /// Removes this account's entries for the given encrypted payloads, leaving the rest of the cache
    /// alone: what a discarded failed send (MarmotKit 0.17 `discardFailedSend`) reports it carried.
    func purgeEntries(accountId: String, ciphertextSha256s: [String]) async {
        let hashes = Set(ciphertextSha256s.map { $0.lowercased() })
        guard !hashes.isEmpty else { return }
        let accountDigest = MessageMediaDiskCacheKey.accountDigest(for: accountId)
        await engine.purgeAccount(accountDigest, removeUnreadable: false) { metadata, _ in
            metadata.accountDigest == accountDigest && hashes.contains(metadata.ciphertextSha256.lowercased())
        }
    }

    /// Removes this account's entries for one chat's photos and files. An entry does not say which chat
    /// it is from, but its name is made from the chat's id.
    func purgeChat(_ groupIdHex: String, accountId: String) async {
        let accountDigest = MessageMediaDiskCacheKey.accountDigest(for: accountId)
        await engine.purgeAccount(accountDigest, removeUnreadable: false) { metadata, cacheID in
            cacheID
                == MessageMediaDiskCacheKey(
                    accountId: accountId, groupIdHex: groupIdHex,
                    ciphertextSha256: metadata.ciphertextSha256, plaintextSha256: metadata.plaintextSha256
                ).cacheID
        }
    }

    private nonisolated struct Metadata: EncryptedDiskCacheMetadata {
        let version: Int
        let accountDigest: String
        let ciphertextSha256: String
        let plaintextSha256: String
        let fileName: String
        let mediaType: String
        let sizeBytes: UInt64
        let cachedAtUnixSeconds: TimeInterval
        let verifiedKind: String?
        let verifiedOpenClass: String?
        let verifiedDeclaredMatch: String?
        let declaredMediaType: String?
    }

    private nonisolated enum VerificationCoding {
        static func encode(_ kind: AttachmentKindFfi?) -> String? {
            guard let kind else { return nil }
            switch kind {
            case .jpeg: return "jpeg"
            case .png: return "png"
            case .gif: return "gif"
            case .webp: return "webp"
            case .heic: return "heic"
            case .avif: return "avif"
            case .mp4: return "mp4"
            case .m4a: return "m4a"
            case .mp3: return "mp3"
            case .ogg: return "ogg"
            case .wave: return "wave"
            case .pdf: return "pdf"
            case .plainText: return "plainText"
            case .zip: return "zip"
            case .apk: return "apk"
            case .executable: return "executable"
            case .unknown: return "unknown"
            @unknown default: return "unknown"
            }
        }

        static func decodeKind(_ raw: String?) -> AttachmentKindFfi? {
            guard let raw else { return nil }
            switch raw {
            case "jpeg": return .jpeg
            case "png": return .png
            case "gif": return .gif
            case "webp": return .webp
            case "heic": return .heic
            case "avif": return .avif
            case "mp4": return .mp4
            case "m4a": return .m4a
            case "mp3": return .mp3
            case "ogg": return .ogg
            case "wave": return .wave
            case "pdf": return .pdf
            case "plainText": return .plainText
            case "zip": return .zip
            case "apk": return .apk
            case "executable": return .executable
            case "unknown": return .unknown
            default: return nil
            }
        }

        static func encode(_ openClass: AttachmentOpenClassFfi?) -> String? {
            guard let openClass else { return nil }
            switch openClass {
            case .media: return "media"
            case .document: return "document"
            case .archive: return "archive"
            case .runsCode: return "runsCode"
            @unknown default: return "runsCode"
            }
        }

        static func decodeOpenClass(_ raw: String?) -> AttachmentOpenClassFfi? {
            guard let raw else { return nil }
            switch raw {
            case "media": return .media
            case "document": return .document
            case "archive": return .archive
            case "runsCode": return .runsCode
            default: return nil
            }
        }

        static func encode(_ declaredMatch: AttachmentDeclaredMatchFfi?) -> String? {
            guard let declaredMatch else { return nil }
            switch declaredMatch {
            case .matches: return "matches"
            case .differs: return "differs"
            case .unrecognized: return "unrecognized"
            @unknown default: return "unrecognized"
            }
        }

        static func decodeDeclaredMatch(_ raw: String?) -> AttachmentDeclaredMatchFfi? {
            guard let raw else { return nil }
            switch raw {
            case "matches": return .matches
            case "differs": return .differs
            case "unrecognized": return .unrecognized
            default: return nil
            }
        }
    }
}

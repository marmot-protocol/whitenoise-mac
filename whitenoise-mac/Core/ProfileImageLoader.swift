//
//  ProfileImageLoader.swift
//  whitenoise-mac
//
//  The one way the app fetches a kind:0 profile `picture` URL: through MDK, never its own socket.
//

import Foundation
import MarmotKit

/// Fetches kind:0 profile pictures through MDK's `downloadProfileImage`, then decodes and
/// downsamples them on the host.
///
/// A `picture` URL is untrusted peer metadata. MDK fetches it under its own dial-safe HTTPS
/// policy, address pinning and bounded streaming — the same rules it applies to the avatars it
/// acquires for chat rows and identity sidecars — so the Mac no longer keeps a second fetcher with
/// different limits for the same URLs. White Noise for iOS loads these bytes only through MDK too.
///
/// There is no URLSession fallback. With no runtime installed (before bootstrap, previews, the
/// unit-test host) or when MDK refuses or fails the fetch, the caller draws its placeholder: the
/// initials avatar. Giphy, link previews and group image search keep `RemoteImageLoader`.
///
/// Process-wide like `RemoteImageLoader.shared`, because avatars draw in every window, sheet and
/// popover. The app shell installs the open runtime (`install(runtime:)`); nothing else does.
nonisolated final class ProfileImageLoader: @unchecked Sendable {
    typealias Download =
        @Sendable (
            _ accountRef: String,
            _ profileAccountIdHex: String,
            _ url: String,
            _ maxBytes: UInt64
        ) async throws -> Data

    /// Task-local rather than a constant only so that a test can give one task tree a loader of its
    /// own, which no account switch in a test running alongside empties. Nothing in the app sets it.
    @TaskLocal static var shared: ProfileImageLoader = ProfileImageLoader()
    let wipeSignal = ImageCacheWipeSignal()

    /// The byte cap handed to MDK for one picture: iOS's `RemoteImageFetch.maximumImageBytes`, so
    /// a picture that draws on one White Noise client draws on the other.
    static let maxBytes: UInt64 = 2 * 1_024 * 1_024
    static let defaultSourceCacheTotalCostLimit = 16 * 1_024 * 1_024
    /// How many self-uploaded pictures to keep primed. See `prime(url:data:)`.
    static let primedSourceLimit = 4
    /// Maximum number of same-epoch retries when `prime(url:data:)` supersedes an in-flight load
    /// for the same URL. Keeps recovery bounded even under repeated priming.
    static let maxPrimeRetries = 4
    /// How long a URL that failed is left alone before a view may ask MDK for it again, so an
    /// avatar that 404s is not refetched every time its row scrolls back on screen.
    static let defaultFailureRetryInterval: TimeInterval = 5 * 60

    private struct PrimedSource {
        let url: String
        let data: Data
    }

    private nonisolated enum DownloadOutcome: Sendable {
        case bytes(Data)
        case heldForBlockedAccount
        case failed
    }

    private enum FetchResult {
        case bytes(Data, accountRef: String, epoch: Int, urlVersion: Int)
        case supersededByPrime(epoch: Int)
        case obsoleteEpoch
        case unavailable
    }

    private enum VersionState {
        case current
        case supersededByPrime
        case obsoleteEpoch
    }

    private let lock = NSLock()
    private let decoder: RemoteImageLoader
    private let now: @Sendable () -> Date
    private let failureRetryInterval: TimeInterval
    private let beforeDecode: (@Sendable () async -> Void)?
    private var download: Download?
    private var activeAccountRef: String?
    private var sourceCache: RemoteImageLoader.BoundedSourceByteCache
    private var primedSources: [PrimedSource] = []
    private var failedAt: [String: Date] = [:]
    private var inFlight: [String: Task<DownloadOutcome, Never>] = [:]
    /// Per-URL generation bumped by `prime(url:data:)` so replacing a picture at an already-decoded
    /// URL invalidates prior decoded bitmaps and disowns in-flight loads of the old bytes.
    private var urlVersions: [String: Int] = [:]
    /// Bumped by `clearCache()` and `install`. A download is shared by every view showing that URL,
    /// so no caller's cancellation can stop it; a privacy wipe or a runtime swap has to be able to
    /// disown one already running, so its bytes never land in a cache the wipe just emptied.
    private var epoch = 0

    init(
        decoder: RemoteImageLoader = .shared,
        sourceCacheTotalCostLimit: Int = ProfileImageLoader.defaultSourceCacheTotalCostLimit,
        failureRetryInterval: TimeInterval = ProfileImageLoader.defaultFailureRetryInterval,
        now: @escaping @Sendable () -> Date = Date.init,
        accountRef: String? = nil,
        download: Download? = nil,
        beforeDecode: (@Sendable () async -> Void)? = nil
    ) {
        self.decoder = decoder
        self.sourceCache = RemoteImageLoader.BoundedSourceByteCache(totalCostLimit: sourceCacheTotalCostLimit)
        self.failureRetryInterval = failureRetryInterval
        self.now = now
        self.activeAccountRef = accountRef
        self.download = download
        self.beforeDecode = beforeDecode
    }

    /// Routes fetches to `runtime`, or stops fetching when it is nil (the runtime closed).
    func install(runtime: (any MarmotRuntime)?, accountRef: String? = nil) {
        install(
            download: runtime.map { runtime in
                { @Sendable accountRef, profileAccountIdHex, url, maxBytes in
                    try await runtime.downloadProfileImage(
                        accountRef: accountRef,
                        profileAccountIdHex: profileAccountIdHex,
                        url: url,
                        maxBytes: maxBytes
                    )
                }
            },
            accountRef: accountRef
        )
    }

    func install(download: Download?, accountRef: String? = nil) {
        lock.lock()
        let previousEpoch = epoch
        self.download = download
        self.activeAccountRef = accountRef
        epoch &+= 1
        // A failure, cached image, or primed upload belonged to the runtime/account that set it.
        sourceCache.removeAll()
        primedSources.removeAll()
        failedAt.removeAll()
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
        decoder.removeLocalDecodedImages(forLocalImageIDPrefix: Self.epochKeyPrefix(previousEpoch))
    }

    /// The URL `image(for:)` would fetch for `raw`, or nil when `RemoteImageURLPolicy` refuses it.
    /// Re-sanitized here even though callers pass sanitized URLs: this is the last stop before MDK.
    static func sanitizedURL(_ url: URL) -> URL? {
        RemoteImageURLPolicy.sanitizedURL(from: url.absoluteString)
    }

    /// The decoded picture for `url` at `maxPixelSize` if one is already in memory. Synchronous
    /// and network-free, so a view can draw a warm avatar on its first frame.
    func decodedImage(
        for url: URL,
        profileAccountIdHex: String = "",
        accountRef: String? = nil,
        maxPixelSize: CGFloat
    ) -> LoadedImage? {
        guard let url = Self.sanitizedURL(url) else { return nil }
        let key = currentDecodeKey(for: url, profileAccountIdHex: profileAccountIdHex, accountRef: accountRef)
        return decoder.decodedImage(forLocalImageID: key, maxPixelSize: maxPixelSize)
    }

    /// Fetches `url` through MDK (or memory) and downsamples it to `maxPixelSize`. Nil means draw
    /// the placeholder: the URL is refused, no runtime is installed, MDK failed or held it for a
    /// blocked account, or the bytes are not an image.
    ///
    /// When `prime(url:data:)` supersedes an in-flight load for the same URL within the same epoch,
    /// retries (bounded by `maxPrimeRetries`) against the newly primed bytes without starting a new
    /// network fetch. A privacy wipe or runtime swap (`epoch` change) is never retried.
    func image(
        for url: URL,
        profileAccountIdHex: String = "",
        accountRef: String? = nil,
        maxPixelSize: CGFloat
    ) async -> LoadedImage? {
        guard let url = Self.sanitizedURL(url) else { return nil }
        var requiredEpoch: Int?

        for attempt in 0...Self.maxPrimeRetries {
            guard !Task.isCancelled else { return nil }
            let isPrimeRetry = attempt > 0
            if let (cached, cachedEpoch, cachedVersion) = decodedImageWithVersion(
                for: url,
                profileAccountIdHex: profileAccountIdHex,
                accountRef: accountRef,
                maxPixelSize: maxPixelSize,
                requiredEpoch: requiredEpoch
            ) {
                switch versionState(for: url, expectedEpoch: cachedEpoch, expectedVersion: cachedVersion) {
                case .current:
                    return cached
                case .supersededByPrime:
                    requiredEpoch = cachedEpoch
                    continue
                case .obsoleteEpoch:
                    return nil
                }
            }

            let fetched: (data: Data, accountRef: String, epoch: Int, urlVersion: Int)
            switch await data(
                for: url,
                profileAccountIdHex: profileAccountIdHex,
                accountRef: accountRef,
                requiredEpoch: requiredEpoch,
                primedOnly: isPrimeRetry
            ) {
            case .bytes(let data, let resolvedAccountRef, let epoch, let urlVersion):
                fetched = (data, resolvedAccountRef, epoch, urlVersion)
                requiredEpoch = epoch
            case .supersededByPrime(let epoch):
                requiredEpoch = epoch
                continue
            case .obsoleteEpoch, .unavailable:
                return nil
            }

            if let beforeDecode {
                await beforeDecode()
            }
            guard !Task.isCancelled else { return nil }

            switch versionState(for: url, expectedEpoch: fetched.epoch, expectedVersion: fetched.urlVersion) {
            case .current:
                break
            case .supersededByPrime:
                continue
            case .obsoleteEpoch:
                return nil
            }

            let key = Self.decodeKey(
                for: url,
                accountRef: fetched.accountRef,
                profileAccountIdHex: profileAccountIdHex,
                epoch: fetched.epoch,
                urlVersion: fetched.urlVersion
            )
            guard let loaded = await decoder.image(for: fetched.data, cacheKey: key, maxPixelSize: maxPixelSize) else {
                guard !Task.isCancelled else { return nil }
                switch versionState(for: url, expectedEpoch: fetched.epoch, expectedVersion: fetched.urlVersion) {
                case .current:
                    recordFailure(
                        for: url,
                        accountRef: fetched.accountRef,
                        profileAccountIdHex: profileAccountIdHex,
                        epoch: fetched.epoch,
                        urlVersion: fetched.urlVersion
                    )
                    return nil
                case .supersededByPrime:
                    continue
                case .obsoleteEpoch:
                    return nil
                }
            }

            switch storeIfCurrent(
                fetched.data,
                for: url,
                accountRef: fetched.accountRef,
                profileAccountIdHex: profileAccountIdHex,
                epoch: fetched.epoch,
                urlVersion: fetched.urlVersion
            ) {
            case .current:
                return loaded
            case .supersededByPrime:
                decoder.removeLocalDecodedImages(forLocalImageIDPrefix: "\(key)|")
                continue
            case .obsoleteEpoch:
                decoder.removeLocalDecodedImages(forLocalImageIDPrefix: "\(key)|")
                return nil
            }
        }
        return nil
    }

    /// Registers bytes the app itself just uploaded to `url`, so the avatars that are about to
    /// point at it draw them now instead of waiting on a round trip to a server that may not be
    /// serving the fresh blob yet. Prime only bytes whose identity at `url` the app established
    /// (the user's own picture); a wrong pairing shows one image under another's URL.
    func prime(url: URL, data: Data) {
        guard let url = Self.sanitizedURL(url), !data.isEmpty, UInt64(data.count) <= Self.maxBytes else { return }
        let urlKey = url.absoluteString
        let urlSuffix = "|\(urlKey)"
        lock.lock()
        let currentEpoch = epoch
        let previousVersion = urlVersions[urlKey, default: 0]
        urlVersions[urlKey] = previousVersion &+ 1
        // Drop any account/profile-scoped cached bytes, failure marks, or in-flight fetches for
        // this URL so the primed bytes take effect immediately everywhere.
        var staleTasks: [Task<DownloadOutcome, Never>] = []
        for scopedKey in Array(inFlight.keys) where scopedKey.hasSuffix(urlSuffix) {
            if let task = inFlight.removeValue(forKey: scopedKey) {
                staleTasks.append(task)
            }
        }
        for scopedKey in Array(failedAt.keys) where scopedKey.hasSuffix(urlSuffix) {
            failedAt.removeValue(forKey: scopedKey)
        }
        sourceCache.removeAll()
        primedSources.removeAll { $0.url == urlKey }
        primedSources.append(PrimedSource(url: urlKey, data: data))
        if primedSources.count > Self.primedSourceLimit {
            primedSources.removeFirst(primedSources.count - Self.primedSourceLimit)
        }
        lock.unlock()
        staleTasks.forEach { $0.cancel() }
        let previousURLPrefix = Self.urlVersionKeyPrefix(for: url, epoch: currentEpoch, urlVersion: previousVersion)
        decoder.removeLocalDecodedImages(forLocalImageIDPrefix: previousURLPrefix)
    }

    /// Drops every picture held in memory and disowns downloads in flight. Called by the same
    /// privacy wipes that clear `RemoteImageLoader` (which holds the decoded images).
    func clearCache() {
        lock.lock()
        epoch &+= 1
        sourceCache.removeAll()
        primedSources.removeAll()
        failedAt.removeAll()
        urlVersions.removeAll()
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
        decoder.removeLocalDecodedImages(forLocalImageIDPrefix: Self.decodeKeyPrefix)
        wipeSignal.recordWipe()
    }

    // MARK: - Private

    private static let decodeKeyPrefix = "profile-picture|"

    private static func epochKeyPrefix(_ epoch: Int) -> String {
        "\(decodeKeyPrefix)\(epoch)|"
    }

    private static func urlVersionKeyPrefix(for url: URL, epoch: Int, urlVersion: Int) -> String {
        "\(decodeKeyPrefix)\(epoch)|\(urlVersion)|\(url.absoluteString)|"
    }

    private static func scopedCacheKey(accountRef: String, profileAccountIdHex: String, url: URL) -> String {
        "\(accountRef)|\(profileAccountIdHex.lowercased())|\(url.absoluteString)"
    }

    /// Decoded images live in `RemoteImageLoader`'s local scope under this key, scoped by epoch,
    /// per-URL prime version, account ref, and profile account id so a privacy wipe, account swap,
    /// or fresh `prime(url:data:)` cannot serve or collide with a stale or cross-account decode.
    private static func decodeKey(
        for url: URL,
        accountRef: String,
        profileAccountIdHex: String,
        epoch: Int,
        urlVersion: Int
    ) -> String {
        "\(urlVersionKeyPrefix(for: url, epoch: epoch, urlVersion: urlVersion))\(accountRef)|\(profileAccountIdHex.lowercased())"
    }

    private func currentDecodeKey(for url: URL, profileAccountIdHex: String, accountRef: String?) -> String {
        lock.lock()
        let epoch = self.epoch
        let resolvedAccountRef = accountRef ?? self.activeAccountRef ?? ""
        let urlVersion = urlVersions[url.absoluteString, default: 0]
        lock.unlock()
        return Self.decodeKey(
            for: url,
            accountRef: resolvedAccountRef,
            profileAccountIdHex: profileAccountIdHex,
            epoch: epoch,
            urlVersion: urlVersion
        )
    }

    private func decodedImageWithVersion(
        for url: URL,
        profileAccountIdHex: String,
        accountRef: String?,
        maxPixelSize: CGFloat,
        requiredEpoch: Int?
    ) -> (LoadedImage, epoch: Int, urlVersion: Int)? {
        lock.lock()
        let epoch = self.epoch
        if let requiredEpoch, epoch != requiredEpoch {
            lock.unlock()
            return nil
        }
        let resolvedAccountRef = accountRef ?? self.activeAccountRef ?? ""
        let urlVersion = urlVersions[url.absoluteString, default: 0]
        lock.unlock()
        let key = Self.decodeKey(
            for: url,
            accountRef: resolvedAccountRef,
            profileAccountIdHex: profileAccountIdHex,
            epoch: epoch,
            urlVersion: urlVersion
        )
        guard let loaded = decoder.decodedImage(forLocalImageID: key, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return (loaded, epoch, urlVersion)
    }

    private func versionState(for url: URL, expectedEpoch: Int, expectedVersion: Int) -> VersionState {
        lock.lock()
        defer { lock.unlock() }
        guard self.epoch == expectedEpoch else { return .obsoleteEpoch }
        guard urlVersions[url.absoluteString, default: 0] == expectedVersion else { return .supersededByPrime }
        return .current
    }

    private nonisolated enum DataLookupAction {
        case resolved(FetchResult)
        case awaitTask(Task<DownloadOutcome, Never>, accountRef: String, epoch: Int, urlVersion: Int)
    }

    private func data(
        for url: URL,
        profileAccountIdHex: String,
        accountRef: String?,
        requiredEpoch: Int?,
        primedOnly: Bool
    ) async -> FetchResult {
        let urlKey = url.absoluteString
        let action: DataLookupAction = lock.withLock {
            let epoch = self.epoch
            if let requiredEpoch, epoch != requiredEpoch {
                return .resolved(.obsoleteEpoch)
            }
            let resolvedAccountRef = accountRef ?? self.activeAccountRef ?? ""
            let urlVersion = urlVersions[urlKey, default: 0]
            if let primed = primedSources.last(where: { $0.url == urlKey }) {
                return .resolved(
                    .bytes(primed.data, accountRef: resolvedAccountRef, epoch: epoch, urlVersion: urlVersion))
            }
            if primedOnly {
                return .resolved(.unavailable)
            }
            guard !resolvedAccountRef.isEmpty, !profileAccountIdHex.isEmpty else {
                return .resolved(.unavailable)
            }
            let scopedKey = Self.scopedCacheKey(
                accountRef: resolvedAccountRef,
                profileAccountIdHex: profileAccountIdHex,
                url: url
            )
            if let cached = sourceCache.data(forKey: scopedKey) {
                return .resolved(.bytes(cached, accountRef: resolvedAccountRef, epoch: epoch, urlVersion: urlVersion))
            }
            if let failed = failedAt[scopedKey], now().timeIntervalSince(failed) < failureRetryInterval {
                return .resolved(.unavailable)
            }
            guard let download else {
                return .resolved(.unavailable)
            }
            let task: Task<DownloadOutcome, Never>
            if let existing = inFlight[scopedKey] {
                task = existing
            } else {
                task = Task {
                    do {
                        let data = try await download(resolvedAccountRef, profileAccountIdHex, urlKey, Self.maxBytes)
                        guard !data.isEmpty, UInt64(data.count) <= Self.maxBytes else { return .failed }
                        return .bytes(data)
                    } catch MarmotKitError.HeldForBlockedAccount {
                        return .heldForBlockedAccount
                    } catch {
                        return .failed
                    }
                }
                inFlight[scopedKey] = task
            }
            return .awaitTask(task, accountRef: resolvedAccountRef, epoch: epoch, urlVersion: urlVersion)
        }

        let task: Task<DownloadOutcome, Never>
        let resolvedAccountRef: String
        let epoch: Int
        let urlVersion: Int
        switch action {
        case .resolved(let result):
            return result
        case .awaitTask(let pendingTask, let pendingAccountRef, let pendingEpoch, let pendingURLVersion):
            task = pendingTask
            resolvedAccountRef = pendingAccountRef
            epoch = pendingEpoch
            urlVersion = pendingURLVersion
        }

        let outcome = await task.value
        let scopedKey = Self.scopedCacheKey(
            accountRef: resolvedAccountRef,
            profileAccountIdHex: profileAccountIdHex,
            url: url
        )

        return lock.withLock {
            guard self.epoch == epoch else { return .obsoleteEpoch }
            if inFlight[scopedKey] == task { inFlight.removeValue(forKey: scopedKey) }
            guard urlVersions[urlKey, default: 0] == urlVersion else {
                return .supersededByPrime(epoch: epoch)
            }
            switch outcome {
            case .bytes(let data):
                return .bytes(data, accountRef: resolvedAccountRef, epoch: epoch, urlVersion: urlVersion)
            case .heldForBlockedAccount:
                // Blocked-sender refusal is enforced locally in MDK with no network I/O; do not
                // hold a 5-minute negative cache entry so unblocking recovers immediately.
                return .unavailable
            case .failed:
                failedAt[scopedKey] = now()
                return .unavailable
            }
        }
    }

    private func storeIfCurrent(
        _ data: Data,
        for url: URL,
        accountRef: String,
        profileAccountIdHex: String,
        epoch: Int,
        urlVersion: Int
    ) -> VersionState {
        lock.lock()
        defer { lock.unlock() }
        let urlKey = url.absoluteString
        guard self.epoch == epoch else { return .obsoleteEpoch }
        guard urlVersions[urlKey, default: 0] == urlVersion else { return .supersededByPrime }
        if !primedSources.contains(where: { $0.url == urlKey }) {
            let scopedKey = Self.scopedCacheKey(
                accountRef: accountRef,
                profileAccountIdHex: profileAccountIdHex,
                url: url
            )
            sourceCache.store(data, forKey: scopedKey)
        }
        return .current
    }

    private func recordFailure(
        for url: URL,
        accountRef: String,
        profileAccountIdHex: String,
        epoch: Int,
        urlVersion: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        let urlKey = url.absoluteString
        guard self.epoch == epoch, urlVersions[urlKey, default: 0] == urlVersion else { return }
        let scopedKey = Self.scopedCacheKey(
            accountRef: accountRef,
            profileAccountIdHex: profileAccountIdHex,
            url: url
        )
        failedAt[scopedKey] = now()
    }
}

/// The privacy wipes' one call for every image the process holds from a remote URL: decoded
/// images and Giphy/link-preview bytes (`RemoteImageLoader`) and MDK-fetched profile pictures
/// (`ProfileImageLoader`). One statement, so a wipe cannot clear one and forget the other.
nonisolated enum RemoteImageCaches {
    static func clearAll() {
        ProfileImageLoader.shared.clearCache()
        RemoteImageLoader.shared.clearCache()
    }
}

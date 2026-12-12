//
//  ProfileImageLoader.swift
//  whitenoise-mac
//
//  The one way the app fetches a kind:0 profile `picture` URL: through MDK, never its own socket.
//

import Foundation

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
    typealias Download = @Sendable (_ url: String, _ maxBytes: UInt64) async throws -> Data

    static let shared = ProfileImageLoader()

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

    private enum FetchResult {
        case bytes(Data, epoch: Int, urlVersion: Int)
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
    private var sourceCache: RemoteImageLoader.BoundedSourceByteCache
    private var primedSources: [PrimedSource] = []
    private var failedAt: [String: Date] = [:]
    private var inFlight: [String: Task<Data?, Never>] = [:]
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
        download: Download? = nil,
        beforeDecode: (@Sendable () async -> Void)? = nil
    ) {
        self.decoder = decoder
        self.sourceCache = RemoteImageLoader.BoundedSourceByteCache(totalCostLimit: sourceCacheTotalCostLimit)
        self.failureRetryInterval = failureRetryInterval
        self.now = now
        self.download = download
        self.beforeDecode = beforeDecode
    }

    /// Routes fetches to `runtime`, or stops fetching when it is nil (the runtime closed).
    func install(runtime: (any MarmotRuntime)?) {
        install(
            download: runtime.map { runtime in
                { @Sendable url, maxBytes in try await runtime.downloadProfileImage(url: url, maxBytes: maxBytes) }
            })
    }

    func install(download: Download?) {
        lock.lock()
        let previousEpoch = epoch
        self.download = download
        epoch &+= 1
        // A failure belonged to the runtime that reported it.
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
    func decodedImage(for url: URL, maxPixelSize: CGFloat) -> LoadedImage? {
        guard let url = Self.sanitizedURL(url) else { return nil }
        let key = currentDecodeKey(for: url)
        return decoder.decodedImage(forLocalImageID: key, maxPixelSize: maxPixelSize)
    }

    /// Fetches `url` through MDK (or memory) and downsamples it to `maxPixelSize`. Nil means draw
    /// the placeholder: the URL is refused, no runtime is installed, MDK failed, or the bytes are
    /// not an image.
    ///
    /// When `prime(url:data:)` supersedes an in-flight load for the same URL within the same epoch,
    /// retries (bounded by `maxPrimeRetries`) against the newly primed bytes without starting a new
    /// network fetch. A privacy wipe or runtime swap (`epoch` change) is never retried.
    func image(for url: URL, maxPixelSize: CGFloat) async -> LoadedImage? {
        guard let url = Self.sanitizedURL(url) else { return nil }
        var requiredEpoch: Int?

        for attempt in 0...Self.maxPrimeRetries {
            guard !Task.isCancelled else { return nil }
            let isPrimeRetry = attempt > 0
            if let (cached, cachedEpoch, cachedVersion) = decodedImageWithVersion(
                for: url, maxPixelSize: maxPixelSize, requiredEpoch: requiredEpoch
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

            let fetched: (data: Data, epoch: Int, urlVersion: Int)
            switch await data(for: url, requiredEpoch: requiredEpoch, primedOnly: isPrimeRetry) {
            case .bytes(let data, let epoch, let urlVersion):
                fetched = (data, epoch, urlVersion)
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

            let key = Self.decodeKey(for: url, epoch: fetched.epoch, urlVersion: fetched.urlVersion)
            guard let loaded = await decoder.image(for: fetched.data, cacheKey: key, maxPixelSize: maxPixelSize) else {
                guard !Task.isCancelled else { return nil }
                switch versionState(for: url, expectedEpoch: fetched.epoch, expectedVersion: fetched.urlVersion) {
                case .current:
                    recordFailure(for: url, epoch: fetched.epoch, urlVersion: fetched.urlVersion)
                    return nil
                case .supersededByPrime:
                    continue
                case .obsoleteEpoch:
                    return nil
                }
            }

            switch storeIfCurrent(fetched.data, for: url, epoch: fetched.epoch, urlVersion: fetched.urlVersion) {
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
        let key = url.absoluteString
        lock.lock()
        let currentEpoch = epoch
        let previousVersion = urlVersions[key, default: 0]
        urlVersions[key] = previousVersion &+ 1
        sourceCache.remove(forKey: key)
        failedAt.removeValue(forKey: key)
        let staleTask = inFlight.removeValue(forKey: key)
        primedSources.removeAll { $0.url == key }
        primedSources.append(PrimedSource(url: key, data: data))
        if primedSources.count > Self.primedSourceLimit {
            primedSources.removeFirst(primedSources.count - Self.primedSourceLimit)
        }
        lock.unlock()
        staleTask?.cancel()
        let previousDecodeKey = Self.decodeKey(for: url, epoch: currentEpoch, urlVersion: previousVersion)
        decoder.removeLocalDecodedImages(forLocalImageIDPrefix: "\(previousDecodeKey)|")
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
    }

    // MARK: - Private

    private static let decodeKeyPrefix = "profile-picture|"

    private static func epochKeyPrefix(_ epoch: Int) -> String {
        "\(decodeKeyPrefix)\(epoch)|"
    }

    /// Decoded images live in `RemoteImageLoader`'s local scope under this key, scoped by epoch
    /// and per-URL prime version so a privacy wipe or fresh `prime(url:data:)` cannot serve or
    /// collide with a stale decode.
    private static func decodeKey(for url: URL, epoch: Int, urlVersion: Int) -> String {
        "\(decodeKeyPrefix)\(epoch)|\(urlVersion)|\(url.absoluteString)"
    }

    private func currentDecodeKey(for url: URL) -> String {
        lock.lock()
        let epoch = self.epoch
        let urlVersion = urlVersions[url.absoluteString, default: 0]
        lock.unlock()
        return Self.decodeKey(for: url, epoch: epoch, urlVersion: urlVersion)
    }

    private func decodedImageWithVersion(
        for url: URL,
        maxPixelSize: CGFloat,
        requiredEpoch: Int?
    ) -> (LoadedImage, epoch: Int, urlVersion: Int)? {
        lock.lock()
        let epoch = self.epoch
        if let requiredEpoch, epoch != requiredEpoch {
            lock.unlock()
            return nil
        }
        let urlVersion = urlVersions[url.absoluteString, default: 0]
        lock.unlock()
        let key = Self.decodeKey(for: url, epoch: epoch, urlVersion: urlVersion)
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
        case awaitTask(Task<Data?, Never>, epoch: Int, urlVersion: Int)
    }

    private func data(for url: URL, requiredEpoch: Int?, primedOnly: Bool) async -> FetchResult {
        let key = url.absoluteString
        let action: DataLookupAction = lock.withLock {
            let epoch = self.epoch
            if let requiredEpoch, epoch != requiredEpoch {
                return .resolved(.obsoleteEpoch)
            }
            let urlVersion = urlVersions[key, default: 0]
            if let primed = primedSources.last(where: { $0.url == key }) {
                return .resolved(.bytes(primed.data, epoch: epoch, urlVersion: urlVersion))
            }
            if primedOnly {
                return .resolved(.unavailable)
            }
            if let cached = sourceCache.data(forKey: key) {
                return .resolved(.bytes(cached, epoch: epoch, urlVersion: urlVersion))
            }
            if let failed = failedAt[key], now().timeIntervalSince(failed) < failureRetryInterval {
                return .resolved(.unavailable)
            }
            guard let download else {
                return .resolved(.unavailable)
            }
            let task: Task<Data?, Never>
            if let existing = inFlight[key] {
                task = existing
            } else {
                task = Task {
                    guard let data = try? await download(key, Self.maxBytes),
                        !data.isEmpty, UInt64(data.count) <= Self.maxBytes
                    else { return nil }
                    return data
                }
                inFlight[key] = task
            }
            return .awaitTask(task, epoch: epoch, urlVersion: urlVersion)
        }

        let task: Task<Data?, Never>
        let epoch: Int
        let urlVersion: Int
        switch action {
        case .resolved(let result):
            return result
        case .awaitTask(let pendingTask, let pendingEpoch, let pendingURLVersion):
            task = pendingTask
            epoch = pendingEpoch
            urlVersion = pendingURLVersion
        }

        let data = await task.value

        return lock.withLock {
            guard self.epoch == epoch else { return .obsoleteEpoch }
            if inFlight[key] == task { inFlight.removeValue(forKey: key) }
            guard urlVersions[key, default: 0] == urlVersion else {
                return .supersededByPrime(epoch: epoch)
            }
            guard let data else {
                failedAt[key] = now()
                return .unavailable
            }
            return .bytes(data, epoch: epoch, urlVersion: urlVersion)
        }
    }

    private func storeIfCurrent(_ data: Data, for url: URL, epoch: Int, urlVersion: Int) -> VersionState {
        lock.lock()
        defer { lock.unlock() }
        let key = url.absoluteString
        guard self.epoch == epoch else { return .obsoleteEpoch }
        guard urlVersions[key, default: 0] == urlVersion else { return .supersededByPrime }
        if !primedSources.contains(where: { $0.url == key }) {
            sourceCache.store(data, forKey: key)
        }
        return .current
    }

    private func recordFailure(for url: URL, epoch: Int, urlVersion: Int) {
        lock.lock()
        defer { lock.unlock() }
        let key = url.absoluteString
        guard self.epoch == epoch, urlVersions[key, default: 0] == urlVersion else { return }
        failedAt[key] = now()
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

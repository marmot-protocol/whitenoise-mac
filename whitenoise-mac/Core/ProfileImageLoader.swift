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
    /// How long a URL that failed is left alone before a view may ask MDK for it again, so an
    /// avatar that 404s is not refetched every time its row scrolls back on screen.
    static let defaultFailureRetryInterval: TimeInterval = 5 * 60

    private struct PrimedSource {
        let url: String
        let data: Data
    }

    private let lock = NSLock()
    private let decoder: RemoteImageLoader
    private let now: @Sendable () -> Date
    private let failureRetryInterval: TimeInterval
    private var download: Download?
    private var sourceCache: RemoteImageLoader.BoundedSourceByteCache
    private var primedSources: [PrimedSource] = []
    private var failedAt: [String: Date] = [:]
    private var inFlight: [String: Task<Data?, Never>] = [:]
    /// Bumped by `clearCache()` and `install`. A download is shared by every view showing that URL,
    /// so no caller's cancellation can stop it; a privacy wipe or a runtime swap has to be able to
    /// disown one already running, so its bytes never land in a cache the wipe just emptied.
    private var epoch = 0

    init(
        decoder: RemoteImageLoader = .shared,
        sourceCacheTotalCostLimit: Int = ProfileImageLoader.defaultSourceCacheTotalCostLimit,
        failureRetryInterval: TimeInterval = ProfileImageLoader.defaultFailureRetryInterval,
        now: @escaping @Sendable () -> Date = Date.init,
        download: Download? = nil
    ) {
        self.decoder = decoder
        self.sourceCache = RemoteImageLoader.BoundedSourceByteCache(totalCostLimit: sourceCacheTotalCostLimit)
        self.failureRetryInterval = failureRetryInterval
        self.now = now
        self.download = download
    }

    /// Routes fetches to `runtime`, or stops fetching when it is nil (the runtime closed).
    func install(runtime: (any MarmotRuntime)?) {
        install(
            download: runtime.map { runtime in
                { url, maxBytes in try await runtime.downloadProfileImage(url: url, maxBytes: maxBytes) }
            })
    }

    func install(download: Download?) {
        lock.lock()
        self.download = download
        epoch &+= 1
        // A failure belonged to the runtime that reported it.
        failedAt.removeAll()
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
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
        return decoder.decodedImage(forLocalImageID: Self.decodeKey(for: url), maxPixelSize: maxPixelSize)
    }

    /// Fetches `url` through MDK (or memory) and downsamples it to `maxPixelSize`. Nil means draw
    /// the placeholder: the URL is refused, no runtime is installed, MDK failed, or the bytes are
    /// not an image.
    func image(for url: URL, maxPixelSize: CGFloat) async -> LoadedImage? {
        guard let url = Self.sanitizedURL(url) else { return nil }
        let key = Self.decodeKey(for: url)
        if let cached = decoder.decodedImage(forLocalImageID: key, maxPixelSize: maxPixelSize) {
            return cached
        }
        guard let fetched = await data(for: url) else { return nil }
        guard let loaded = await decoder.image(for: fetched.data, cacheKey: key, maxPixelSize: maxPixelSize) else {
            recordFailure(for: url, epoch: fetched.epoch)
            return nil
        }
        store(fetched.data, for: url, epoch: fetched.epoch)
        return loaded
    }

    /// Registers bytes the app itself just uploaded to `url`, so the avatars that are about to
    /// point at it draw them now instead of waiting on a round trip to a server that may not be
    /// serving the fresh blob yet. Prime only bytes whose identity at `url` the app established
    /// (the user's own picture); a wrong pairing shows one image under another's URL.
    func prime(url: URL, data: Data) {
        guard let url = Self.sanitizedURL(url), !data.isEmpty, UInt64(data.count) <= Self.maxBytes else { return }
        lock.lock()
        defer { lock.unlock() }
        let key = url.absoluteString
        sourceCache.remove(forKey: key)
        failedAt.removeValue(forKey: key)
        primedSources.removeAll { $0.url == key }
        primedSources.append(PrimedSource(url: key, data: data))
        if primedSources.count > Self.primedSourceLimit {
            primedSources.removeFirst(primedSources.count - Self.primedSourceLimit)
        }
    }

    /// Drops every picture held in memory and disowns downloads in flight. Called by the same
    /// privacy wipes that clear `RemoteImageLoader` (which holds the decoded images).
    func clearCache() {
        lock.lock()
        epoch &+= 1
        sourceCache.removeAll()
        primedSources.removeAll()
        failedAt.removeAll()
        let tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    // MARK: - Private

    /// Decoded images live in `RemoteImageLoader`'s local scope under this key.
    private static func decodeKey(for url: URL) -> String {
        "profile-picture|\(url.absoluteString)"
    }

    private func data(for url: URL) async -> (data: Data, epoch: Int)? {
        let key = url.absoluteString
        lock.lock()
        let epoch = self.epoch
        if let primed = primedSources.last(where: { $0.url == key }) {
            lock.unlock()
            return (primed.data, epoch)
        }
        if let cached = sourceCache.data(forKey: key) {
            lock.unlock()
            return (cached, epoch)
        }
        if let failed = failedAt[key], now().timeIntervalSince(failed) < failureRetryInterval {
            lock.unlock()
            return nil
        }
        guard let download else {
            lock.unlock()
            return nil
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
        lock.unlock()

        let data = await task.value

        lock.lock()
        defer { lock.unlock() }
        guard self.epoch == epoch else { return nil }
        if inFlight[key] == task { inFlight.removeValue(forKey: key) }
        guard let data else {
            failedAt[key] = now()
            return nil
        }
        return (data, epoch)
    }

    private func store(_ data: Data, for url: URL, epoch: Int) {
        lock.lock()
        defer { lock.unlock() }
        let key = url.absoluteString
        guard self.epoch == epoch, !primedSources.contains(where: { $0.url == key }) else { return }
        sourceCache.store(data, forKey: key)
    }

    private func recordFailure(for url: URL, epoch: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard self.epoch == epoch else { return }
        failedAt[url.absoluteString] = now()
    }
}

/// The privacy wipes' one call for every image the process holds from a remote URL: decoded
/// images and Giphy/link-preview bytes (`RemoteImageLoader`) and MDK-fetched profile pictures
/// (`ProfileImageLoader`). One statement, so a wipe cannot clear one and forget the other.
nonisolated enum RemoteImageCaches {
    static func clearAll() {
        RemoteImageLoader.shared.clearCache()
        ProfileImageLoader.shared.clearCache()
    }
}

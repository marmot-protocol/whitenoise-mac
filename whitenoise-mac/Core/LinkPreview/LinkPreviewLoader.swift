//
//  LinkPreviewLoader.swift
//  whitenoise-mac
//
//  Fetches and caches link previews (HTML metadata + downsampled preview images) across two tiers:
//  a dedicated in-memory cache for zero-flash chat switches, backed by an encrypted, HMAC-keyed
//  on-disk cache (`LinkPreviewDiskCache`) so previews survive eviction and app restarts without
//  storing raw links on disk or repeatedly re-contacting third-party hosts.
//

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class LinkPreviewLoader {
    /// A page fetch: the body and final response, or nil when the fetch itself failed.
    typealias PageFetch = @Sendable (URLRequest) async -> (Data, URLResponse)?
    /// A preview image byte fetch: the bounded response body, or nil on failure.
    typealias ImageFetch = @Sendable (URL) async -> Data?

    /// A `LinkPreviewMetadata?` that `NSCache` can hold — a cached nil means "this page has
    /// nothing to preview", which is worth remembering so it is not fetched again.
    private final class CachedMetadata: NSObject {
        let metadata: LinkPreviewMetadata?

        init(_ metadata: LinkPreviewMetadata?) {
            self.metadata = metadata
        }
    }

    private struct InFlight<Result: Sendable> {
        let owner: UUID
        let task: Task<Result, Never>
    }

    /// `failed` is not cached, so a page that timed out is tried again the next time it is shown;
    /// `loaded(nil)` is, because asking again would get the same answer.
    nonisolated enum FetchOutcome: Equatable, Sendable {
        case loaded(LinkPreviewMetadata?)
        case failed
    }

    private nonisolated enum MetadataResolution: Sendable {
        case diskHit(LinkPreviewMetadata?, LoadedImage?)
        case network(FetchOutcome)
    }

    private nonisolated struct ImageResolution: Sendable {
        let image: LoadedImage?
        let encodedDiskBytes: Data?
        let fromDisk: Bool
    }

    static let shared = LinkPreviewLoader(diskCache: .shared)

    nonisolated static let htmlMIMETypes: Set<String> = ["text/html", "application/xhtml+xml"]
    nonisolated private static let acceptHeader = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1"
    /// Widest Retina pixel dimension a preview card draws (`516pt × 2x`). Stored thumbnails are
    /// downsampled to at most this size (never upscaled) so disk footprint stays small and decodes
    /// stay fast across 1x and 2x displays.
    nonisolated static let maximumPreviewImagePixels: CGFloat = 1032
    nonisolated static let defaultDecodedImageCacheCountLimit = 128
    nonisolated static let defaultDecodedImageCacheCostLimit = 48 * 1024 * 1024
    nonisolated static let defaultImageFailureRetryInterval: TimeInterval = 5 * 60
    private static let maxTrackedImageFailures = 256

    private let metadataCache: NSCache<NSString, CachedMetadata> = {
        let cache = NSCache<NSString, CachedMetadata>()
        cache.countLimit = 300
        return cache
    }()
    private let imageCache: NSCache<NSString, NSImage>
    private var inFlightMetadata: [String: InFlight<MetadataResolution>] = [:]
    private var inFlightImages: [String: InFlight<ImageResolution>] = [:]
    private var failedImageAt: [String: Date] = [:]
    private var failedImageOrder: [String] = []

    private let fetch: PageFetch
    private let imageFetch: ImageFetch
    private let diskCache: LinkPreviewDiskCache?
    private let imageFailureRetryInterval: TimeInterval
    private let now: @Sendable () -> Date

    init(
        fetch: @escaping PageFetch = { await RemoteImageLoader.shared.page(for: $0) },
        imageFetch: @escaping ImageFetch = { await RemoteImageLoader.shared.data(for: $0) },
        diskCache: LinkPreviewDiskCache? = nil,
        imageCacheCountLimit: Int = LinkPreviewLoader.defaultDecodedImageCacheCountLimit,
        imageCacheCostLimit: Int = LinkPreviewLoader.defaultDecodedImageCacheCostLimit,
        imageFailureRetryInterval: TimeInterval = LinkPreviewLoader.defaultImageFailureRetryInterval,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fetch = fetch
        self.imageFetch = imageFetch
        self.diskCache = diskCache
        self.imageFailureRetryInterval = max(0, imageFailureRetryInterval)
        self.now = now
        let imageCache = NSCache<NSString, NSImage>()
        imageCache.countLimit = imageCacheCountLimit
        imageCache.totalCostLimit = imageCacheCostLimit
        self.imageCache = imageCache
    }

    // MARK: - Synchronous L1 Lookups (Zero-Flash Rendering)

    /// The cached metadata for `url`, if warm in memory: `.some(nil)` means the page has no preview.
    func cachedMetadata(for url: URL, accountIdHex: String = "") -> LinkPreviewMetadata?? {
        let key = Self.memoryKey(domain: "page", url: url, accountIdHex: accountIdHex)
        return metadataCache.object(forKey: key as NSString).map(\.metadata)
    }

    /// The decoded preview image for `pageURL` if warm in memory.
    func cachedImage(forPageURL pageURL: URL, accountIdHex: String = "") -> NSImage? {
        let key = Self.memoryKey(domain: "page-image", url: pageURL, accountIdHex: accountIdHex)
        return imageCache.object(forKey: key as NSString)
    }

    /// The decoded standalone cover image for `imageURL` (e.g. a Nostr article cover) if warm in memory.
    func cachedStandaloneImage(for imageURL: URL, accountIdHex: String = "") -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let key = Self.memoryKey(domain: "standalone-image", url: imageURL, accountIdHex: accountIdHex)
        return imageCache.object(forKey: key as NSString)
    }

    // MARK: - Async Loads (L1 Memory -> L2 Encrypted Disk -> L3 Network)

    /// The preview metadata for `url`, checked against L1 memory, then L2 encrypted disk, and
    /// fetched at most once at a time no matter how many bubbles link it.
    func metadata(for url: URL, accountIdHex: String = "") async -> LinkPreviewMetadata? {
        let metaKey = Self.memoryKey(domain: "page", url: url, accountIdHex: accountIdHex)
        let imageKey = Self.memoryKey(domain: "page-image", url: url, accountIdHex: accountIdHex)
        if let cached = metadataCache.object(forKey: metaKey as NSString) {
            return cached.metadata
        }
        if let existing = inFlightMetadata[metaKey] {
            let resolution = await existing.task.value
            // If `clearCache()` cancelled and removed this entry while we waited, drop the result.
            guard !existing.task.isCancelled else { return nil }
            switch resolution {
            case .diskHit(let metadata, _):
                return metadata
            case .network(.loaded(let metadata)):
                return metadata
            case .network(.failed):
                return nil
            }
        }

        let owner = UUID()
        let diskCache = self.diskCache
        let fetch = self.fetch
        let task = Task<MetadataResolution, Never> {
            if let diskCache {
                let lookup = await diskCache.cachedPagePreview(for: url, accountIdHex: accountIdHex)
                switch lookup {
                case .noPreview:
                    return .diskHit(nil, nil)
                case .preview(let title, let imageData):
                    if let imageData {
                        if let decoded = await Self.decodeImageOffMain(
                            data: imageData,
                            maxPixelSize: Self.maximumPreviewImagePixels,
                            encodeForDisk: false
                        ) {
                            let metadata = LinkPreviewMetadata(title: title, imageURL: nil, hasImage: true)
                            return .diskHit(metadata, decoded.image)
                        }
                        // Corrupt image bytes on disk: fall through to network fetch to refresh.
                    } else {
                        let metadata = LinkPreviewMetadata(title: title, imageURL: nil, hasImage: false)
                        return .diskHit(metadata, nil)
                    }
                case .miss:
                    break
                }
            }
            let outcome = await Self.fetchMetadata(for: url, fetch: fetch)
            return .network(outcome)
        }
        inFlightMetadata[metaKey] = InFlight(owner: owner, task: task)
        let resolution = await task.value

        // `clearCache()` drops every in-flight entry and cancels its task, so a fetch that finishes
        // after a wipe no longer owns its key and must not repopulate memory or disk.
        guard inFlightMetadata[metaKey]?.owner == owner else { return nil }
        inFlightMetadata[metaKey] = nil

        switch resolution {
        case .diskHit(let metadata, let loadedImage):
            metadataCache.setObject(CachedMetadata(metadata), forKey: metaKey as NSString)
            if let loadedImage {
                storeImageInMemory(loadedImage.nsImage, forKey: imageKey)
            }
            return metadata

        case .network(.failed):
            return nil

        case .network(.loaded(let metadata)):
            metadataCache.setObject(CachedMetadata(metadata), forKey: metaKey as NSString)
            if let diskCache {
                // Persist negative hits and text-only previews immediately. Previews that carry an
                // `imageURL` are persisted atomically once the preview image finishes downloading
                // so disk never stores a partial entry without its image.
                if let metadata {
                    if metadata.imageURL == nil {
                        await diskCache.storePagePreview(
                            for: url,
                            accountIdHex: accountIdHex,
                            title: metadata.title,
                            imageData: nil,
                            hasPreview: true
                        )
                    }
                } else {
                    await diskCache.storePagePreview(
                        for: url,
                        accountIdHex: accountIdHex,
                        title: nil,
                        imageData: nil,
                        hasPreview: false
                    )
                }
            }
            return metadata
        }
    }

    /// Loads the preview image for `pageURL`, reading L1 memory, then L2 encrypted disk, and only
    /// hitting the network on a miss. Successful downloads are downsampled and persisted alongside
    /// the page's title under the HMAC-hashed page URL.
    func image(
        forPageURL pageURL: URL,
        metadata: LinkPreviewMetadata,
        accountIdHex: String = ""
    ) async -> NSImage? {
        guard metadata.hasImage else { return nil }
        let imageKey = Self.memoryKey(domain: "page-image", url: pageURL, accountIdHex: accountIdHex)
        let diskCache = self.diskCache
        let fetch = self.fetch
        let initialImageURL = metadata.imageURL
        let title = metadata.title

        return await loadImage(
            key: imageKey,
            diskRead: {
                guard let diskCache,
                    case .preview(_, let bytes?) = await diskCache.cachedPagePreview(
                        for: pageURL,
                        accountIdHex: accountIdHex
                    )
                else { return nil }
                return bytes
            },
            resolveImageURL: {
                if let initialImageURL { return initialImageURL }
                // If metadata came from disk (no stored `imageURL`) and disk no longer holds the
                // entry, re-fetch HTML once to recover the image URL.
                if case .loaded(let refreshed?) = await Self.fetchMetadata(for: pageURL, fetch: fetch) {
                    return refreshed.imageURL
                }
                return nil
            },
            diskWrite: { encodedBytes in
                await diskCache?.storePagePreview(
                    for: pageURL,
                    accountIdHex: accountIdHex,
                    title: title,
                    imageData: encodedBytes,
                    hasPreview: true
                )
            }
        )
    }

    /// Loads a standalone preview image (such as a Nostr article cover) through L1 memory, L2
    /// encrypted HMAC-keyed disk cache, and finally `imageFetch` (pinned `RemoteMediaTransport`).
    func standaloneImage(for imageURL: URL, accountIdHex: String = "") async -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let imageKey = Self.memoryKey(domain: "standalone-image", url: imageURL, accountIdHex: accountIdHex)
        let diskCache = self.diskCache

        return await loadImage(
            key: imageKey,
            diskRead: {
                await diskCache?.cachedImageData(for: imageURL, accountIdHex: accountIdHex)
            },
            resolveImageURL: { imageURL },
            diskWrite: { encodedBytes in
                await diskCache?.storeImageData(encodedBytes, for: imageURL, accountIdHex: accountIdHex)
            }
        )
    }

    // MARK: - Cache Clearing, Purging & Footprint

    func diskFootprint() async -> LinkPreviewDiskCacheFootprint {
        await diskCache?.footprint() ?? .zero
    }

    /// Clears every in-memory preview entry and cancels in-flight fetches so none can repopulate L1.
    func clearCache() {
        metadataCache.removeAllObjects()
        imageCache.removeAllObjects()
        failedImageAt.removeAll()
        failedImageOrder.removeAll()
        inFlightMetadata.values.forEach { $0.task.cancel() }
        inFlightMetadata.removeAll()
        inFlightImages.values.forEach { $0.task.cancel() }
        inFlightImages.removeAll()
    }

    /// Synchronously clears in-memory caches and starts a generation-gated disk purge. Used when
    /// the user disables "Show Link Previews" so cached previews are dropped immediately with no
    /// window for an in-flight fetch to write back.
    @discardableResult
    func clearCacheAndPurgeDisk(removeEncryptionKey: Bool = false) -> Task<Void, Never>? {
        clearCache()
        return diskCache?.beginPurgeAll(removeEncryptionKey: removeEncryptionKey)
    }

    /// Clears L1 memory and awaits full removal of the encrypted disk cache.
    func purgeAll(removeEncryptionKey: Bool = false) async {
        clearCache()
        await diskCache?.purgeAll(removeEncryptionKey: removeEncryptionKey)
    }

    /// Clears L1 memory and purges one account's encrypted link preview entries on disk.
    func purgeAccount(_ accountIdHex: String) async {
        clearCache()
        await diskCache?.purgeAccount(accountIdHex)
    }

    // MARK: - Network Parsing & Shared Image Pipeline

    /// Fetches `url` and parses its `<head>`, off the main actor. Only HTML is parsed, against the
    /// URL the redirects ended at so relative image paths resolve the way a browser would.
    nonisolated static func fetchMetadata(for url: URL, fetch: PageFetch) async -> FetchOutcome {
        guard let validated = LinkPreviewMetadata.fetchableURL(url.absoluteString) else { return .loaded(nil) }
        guard let (data, response) = await fetch(request(for: validated)) else { return .failed }
        guard let mimeType = response.mimeType?.lowercased(), htmlMIMETypes.contains(mimeType) else {
            return .loaded(nil)
        }
        let baseURL = response.url ?? validated
        let metadata = await Task.detached(priority: .utility) {
            LinkPreviewMetadata.parse(html: data, baseURL: baseURL)
        }.value
        return .loaded(metadata)
    }

    /// Only `Accept` is honored: the pinned transport sends no cookies and keeps no HTTP cache,
    /// so the request carries nothing else.
    nonisolated static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(acceptHeader, forHTTPHeaderField: "Accept")
        return request
    }

    private func loadImage(
        key: String,
        diskRead: @escaping @Sendable () async -> Data?,
        resolveImageURL: @escaping @Sendable () async -> URL?,
        diskWrite: @escaping @Sendable (Data) async -> Void
    ) async -> NSImage? {
        if let cached = imageCache.object(forKey: key as NSString) {
            return cached
        }
        if isInImageFailureCooldown(forKey: key) {
            return nil
        }
        if let existing = inFlightImages[key] {
            let resolution = await existing.task.value
            guard !existing.task.isCancelled else { return nil }
            return resolution.image?.nsImage
        }

        let owner = UUID()
        let imageFetch = self.imageFetch
        let hasDiskCache = self.diskCache != nil
        let task = Task<ImageResolution, Never> {
            if let diskBytes = await diskRead(),
                let decoded = await Self.decodeImageOffMain(
                    data: diskBytes,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: false
                )
            {
                return ImageResolution(image: decoded.image, encodedDiskBytes: nil, fromDisk: true)
            }

            guard let targetURL = await resolveImageURL(),
                RemoteImageURLPolicy.isAllowed(targetURL),
                let rawData = await imageFetch(targetURL),
                let decoded = await Self.decodeImageOffMain(
                    data: rawData,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: hasDiskCache
                )
            else {
                return ImageResolution(image: nil, encodedDiskBytes: nil, fromDisk: false)
            }
            return ImageResolution(
                image: decoded.image,
                encodedDiskBytes: decoded.encodedData,
                fromDisk: false
            )
        }

        inFlightImages[key] = InFlight(owner: owner, task: task)
        let resolution = await task.value

        guard inFlightImages[key]?.owner == owner else { return nil }
        inFlightImages[key] = nil

        guard let loaded = resolution.image else {
            if !Task.isCancelled {
                recordImageFailure(forKey: key)
            }
            return nil
        }

        clearImageFailure(forKey: key)
        storeImageInMemory(loaded.nsImage, forKey: key)

        if !resolution.fromDisk, let encodedBytes = resolution.encodedDiskBytes {
            await diskWrite(encodedBytes)
        }
        return loaded.nsImage
    }

    private nonisolated static func memoryKey(domain: String, url: URL, accountIdHex: String) -> String {
        let normalizedAccount = accountIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(domain)|\(normalizedAccount)|\(url.absoluteString)"
    }

    private func storeImageInMemory(_ image: NSImage, forKey key: String) {
        let cost = RemoteImageLoader.decodedCost(
            for: image,
            fallbackLimit: Self.defaultDecodedImageCacheCostLimit
        )
        imageCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func isInImageFailureCooldown(forKey key: String) -> Bool {
        guard imageFailureRetryInterval > 0, let failedAt = failedImageAt[key] else { return false }
        if now().timeIntervalSince(failedAt) < imageFailureRetryInterval {
            return true
        }
        clearImageFailure(forKey: key)
        return false
    }

    private func recordImageFailure(forKey key: String) {
        guard imageFailureRetryInterval > 0 else { return }
        if failedImageAt[key] == nil {
            failedImageOrder.append(key)
            if failedImageOrder.count > Self.maxTrackedImageFailures {
                let evicted = failedImageOrder.removeFirst()
                failedImageAt.removeValue(forKey: evicted)
            }
        }
        failedImageAt[key] = now()
    }

    private func clearImageFailure(forKey key: String) {
        guard failedImageAt.removeValue(forKey: key) != nil else { return }
        failedImageOrder.removeAll { $0 == key }
    }

    private nonisolated static func decodeImageOffMain(
        data: Data,
        maxPixelSize: CGFloat,
        encodeForDisk: Bool
    ) async -> (image: LoadedImage, encodedData: Data?)? {
        await Task.detached(priority: .utility) {
            guard
                let cgImage = RemoteImageLoader.downsampleCGImage(
                    data: data,
                    maxPixelSize: maxPixelSize,
                    capToSource: true
                )
            else { return nil }
            let nsImage = DownsampledImageSizing.image(fromDownsampled: cgImage)
            let encodedData = encodeForDisk ? encodeCompressedImage(cgImage) : nil
            return (LoadedImage(nsImage: nsImage), encodedData)
        }.value
    }

    private nonisolated static func encodeCompressedImage(_ cgImage: CGImage) -> Data? {
        let alpha = cgImage.alphaInfo
        let hasAlpha = alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast
        let uti = (hasAlpha ? UTType.png : UTType.jpeg).identifier as CFString
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, uti, 1, nil) else { return nil }
        let properties: CFDictionary? =
            hasAlpha
            ? nil
            : ([kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationAddImage(destination, cgImage, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let bytes = buffer as Data
        return bytes.isEmpty ? nil : bytes
    }
}

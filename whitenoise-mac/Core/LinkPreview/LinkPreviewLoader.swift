//
//  LinkPreviewLoader.swift
//  whitenoise-mac
//
//  Fetches and caches link previews (HTML metadata + downsampled preview images) across two tiers:
//  a dedicated in-memory cache keyed by hashed URLs for zero-flash chat switches, backed by an
//  encrypted, HMAC-keyed on-disk cache (`LinkPreviewDiskCache`) so previews survive eviction and
//  app restarts without storing raw links on disk or repeatedly re-contacting third-party hosts.
//

import AppKit
import CryptoKit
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

    private struct InFlightMetadata {
        let owner: UUID
        let generation: UInt64
        let task: Task<MetadataResolution, Never>
    }

    private struct InFlightImage {
        let owner: UUID
        let generation: UInt64
        let task: Task<ImageResolution, Never>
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
    /// Same decompression-bomb ceiling as `RemoteImageLoader`.
    nonisolated private static let maxSourceImagePixels = 64_000_000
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
    private var inFlightMetadata: [String: InFlightMetadata] = [:]
    private var inFlightImages: [String: InFlightImage] = [:]
    private var failedImageAt: [String: Date] = [:]
    private var failedImageOrder: [String] = []
    private var generation: UInt64 = 0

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
    func cachedMetadata(for url: URL, accountId: String = "") -> LinkPreviewMetadata?? {
        let key = Self.hashedMemoryKey(domain: "page", url: url, accountId: accountId)
        return metadataCache.object(forKey: key as NSString).map(\.metadata)
    }

    /// The decoded preview image for `pageURL` if warm in memory.
    func cachedImage(forPageURL pageURL: URL, accountId: String = "") -> NSImage? {
        let key = Self.hashedMemoryKey(domain: "page-image", url: pageURL, accountId: accountId)
        return imageCache.object(forKey: key as NSString)
    }

    /// The decoded standalone cover image for `imageURL` (e.g. a Nostr article cover) if warm in memory.
    func cachedStandaloneImage(for imageURL: URL, accountId: String = "") -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let key = Self.hashedMemoryKey(domain: "standalone-image", url: imageURL, accountId: accountId)
        return imageCache.object(forKey: key as NSString)
    }

    // MARK: - Async Loads (L1 Memory -> L2 Encrypted Disk -> L3 Network)

    /// The preview metadata for `url`, checked against L1 memory, then L2 encrypted disk, and
    /// fetched at most once at a time no matter how many bubbles link it.
    func metadata(for url: URL, accountId: String = "") async -> LinkPreviewMetadata? {
        let metaKey = Self.hashedMemoryKey(domain: "page", url: url, accountId: accountId)
        let imageKey = Self.hashedMemoryKey(domain: "page-image", url: url, accountId: accountId)
        if let cached = metadataCache.object(forKey: metaKey as NSString) {
            return cached.metadata
        }
        if let existing = inFlightMetadata[metaKey] {
            let resolution = await existing.task.value
            guard generation == existing.generation else { return nil }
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
        let loadGeneration = generation
        let diskCache = self.diskCache
        let fetch = self.fetch
        let task = Task<MetadataResolution, Never> {
            if let diskCache {
                let lookup = await diskCache.cachedPagePreview(for: url, accountId: accountId)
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
        inFlightMetadata[metaKey] = InFlightMetadata(owner: owner, generation: loadGeneration, task: task)
        let resolution = await task.value

        // A wipe or cache clear bumps `generation` and drops in-flight entries, so a fetch that
        // finishes afterwards must not repopulate memory or disk.
        guard generation == loadGeneration, inFlightMetadata[metaKey]?.owner == owner else { return nil }
        inFlightMetadata[metaKey] = nil

        switch resolution {
        case .diskHit(let metadata, let loadedImage):
            metadataCache.setObject(CachedMetadata(metadata), forKey: metaKey as NSString)
            if let loadedImage {
                storeImageInMemory(loadedImage.nsImage, forHashedKey: imageKey)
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
                            accountId: accountId,
                            title: metadata.title,
                            imageData: nil,
                            hasPreview: true
                        )
                    }
                } else {
                    await diskCache.storePagePreview(
                        for: url,
                        accountId: accountId,
                        title: nil,
                        imageData: nil,
                        hasPreview: false
                    )
                }
            }
            guard generation == loadGeneration else { return nil }
            return metadata
        }
    }

    /// Loads the preview image for `pageURL`, reading L1 memory, then L2 encrypted disk, and only
    /// hitting the network on a miss. Successful downloads are downsampled and persisted alongside
    /// the page's title under the HMAC-hashed page URL.
    func image(
        forPageURL pageURL: URL,
        metadata: LinkPreviewMetadata,
        accountId: String = ""
    ) async -> NSImage? {
        guard metadata.hasImage else { return nil }
        let imageKey = Self.hashedMemoryKey(domain: "page-image", url: pageURL, accountId: accountId)
        if let cached = imageCache.object(forKey: imageKey as NSString) {
            return cached
        }
        if isInImageFailureCooldown(forHashedKey: imageKey) {
            return nil
        }
        if let existing = inFlightImages[imageKey] {
            let resolution = await existing.task.value
            guard generation == existing.generation else { return nil }
            return resolution.image?.nsImage
        }

        let owner = UUID()
        let loadGeneration = generation
        let diskCache = self.diskCache
        let fetch = self.fetch
        let imageFetch = self.imageFetch
        let initialImageURL = metadata.imageURL
        let task = Task<ImageResolution, Never> {
            // If RAM evicted the bitmap while metadata remained warm, try L2 disk before network.
            if let diskCache,
                case .preview(_, let diskBytes?) = await diskCache.cachedPagePreview(for: pageURL, accountId: accountId),
                let decoded = await Self.decodeImageOffMain(
                    data: diskBytes,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: false
                )
            {
                return ImageResolution(image: decoded.image, encodedDiskBytes: nil, fromDisk: true)
            }

            // If metadata came from disk (so it holds no `imageURL`) and disk no longer has the
            // entry, re-fetch HTML once to recover the image URL.
            let targetImageURL: URL?
            if let initialImageURL {
                targetImageURL = initialImageURL
            } else if case .loaded(let refreshed?) = await Self.fetchMetadata(for: pageURL, fetch: fetch) {
                targetImageURL = refreshed.imageURL
            } else {
                targetImageURL = nil
            }

            guard let targetImageURL,
                RemoteImageURLPolicy.isAllowed(targetImageURL),
                let rawData = await imageFetch(targetImageURL),
                let decoded = await Self.decodeImageOffMain(
                    data: rawData,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: diskCache != nil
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

        inFlightImages[imageKey] = InFlightImage(owner: owner, generation: loadGeneration, task: task)
        let resolution = await task.value

        guard generation == loadGeneration, inFlightImages[imageKey]?.owner == owner else { return nil }
        inFlightImages[imageKey] = nil

        guard let loaded = resolution.image else {
            if !Task.isCancelled {
                recordImageFailure(forHashedKey: imageKey)
            }
            return nil
        }

        clearImageFailure(forHashedKey: imageKey)
        storeImageInMemory(loaded.nsImage, forHashedKey: imageKey)

        if let diskCache, !resolution.fromDisk, let encodedBytes = resolution.encodedDiskBytes {
            await diskCache.storePagePreview(
                for: pageURL,
                accountId: accountId,
                title: metadata.title,
                imageData: encodedBytes,
                hasPreview: true
            )
            guard generation == loadGeneration else { return nil }
        }
        return loaded.nsImage
    }

    /// Loads a standalone preview image (such as a Nostr article cover) through L1 memory, L2
    /// encrypted HMAC-keyed disk cache, and finally `imageFetch` (pinned `RemoteMediaTransport`).
    func standaloneImage(for imageURL: URL, accountId: String = "") async -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let imageKey = Self.hashedMemoryKey(domain: "standalone-image", url: imageURL, accountId: accountId)
        if let cached = imageCache.object(forKey: imageKey as NSString) {
            return cached
        }
        if isInImageFailureCooldown(forHashedKey: imageKey) {
            return nil
        }
        if let existing = inFlightImages[imageKey] {
            let resolution = await existing.task.value
            guard generation == existing.generation else { return nil }
            return resolution.image?.nsImage
        }

        let owner = UUID()
        let loadGeneration = generation
        let diskCache = self.diskCache
        let imageFetch = self.imageFetch
        let task = Task<ImageResolution, Never> {
            if let diskCache,
                let diskBytes = await diskCache.cachedImageData(for: imageURL, accountId: accountId),
                let decoded = await Self.decodeImageOffMain(
                    data: diskBytes,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: false
                )
            {
                return ImageResolution(image: decoded.image, encodedDiskBytes: nil, fromDisk: true)
            }

            guard let rawData = await imageFetch(imageURL),
                let decoded = await Self.decodeImageOffMain(
                    data: rawData,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: diskCache != nil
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

        inFlightImages[imageKey] = InFlightImage(owner: owner, generation: loadGeneration, task: task)
        let resolution = await task.value

        guard generation == loadGeneration, inFlightImages[imageKey]?.owner == owner else { return nil }
        inFlightImages[imageKey] = nil

        guard let loaded = resolution.image else {
            if !Task.isCancelled {
                recordImageFailure(forHashedKey: imageKey)
            }
            return nil
        }

        clearImageFailure(forHashedKey: imageKey)
        storeImageInMemory(loaded.nsImage, forHashedKey: imageKey)

        if let diskCache, !resolution.fromDisk, let encodedBytes = resolution.encodedDiskBytes {
            await diskCache.storeImageData(encodedBytes, for: imageURL, accountId: accountId)
            guard generation == loadGeneration else { return nil }
        }
        return loaded.nsImage
    }

    // MARK: - Cache Clearing & Purging

    /// Clears every in-memory preview entry and cancels in-flight fetches so none can repopulate L1.
    func clearCache() {
        generation &+= 1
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
    func purgeAccount(_ accountId: String) async {
        clearCache()
        await diskCache?.purgeAccount(accountId)
    }

    // MARK: - Network Parsing & Image Processing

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

    nonisolated static func hashedMemoryKey(domain: String, url: URL, accountId: String) -> String {
        let normalizedAccount = accountId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var data = Data("link-preview-mem-v1".utf8)
        data.append(0)
        data.append(contentsOf: domain.utf8)
        data.append(0)
        data.append(contentsOf: normalizedAccount.utf8)
        data.append(0)
        data.append(contentsOf: url.absoluteString.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func storeImageInMemory(_ image: NSImage, forHashedKey key: String) {
        imageCache.setObject(image, forKey: key as NSString, cost: Self.decodedCost(for: image))
    }

    private func isInImageFailureCooldown(forHashedKey key: String) -> Bool {
        guard imageFailureRetryInterval > 0, let failedAt = failedImageAt[key] else { return false }
        if now().timeIntervalSince(failedAt) < imageFailureRetryInterval {
            return true
        }
        clearImageFailure(forHashedKey: key)
        return false
    }

    private func recordImageFailure(forHashedKey key: String) {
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

    private func clearImageFailure(forHashedKey key: String) {
        guard failedImageAt.removeValue(forKey: key) != nil else { return }
        failedImageOrder.removeAll { $0 == key }
    }

    private nonisolated static func decodedCost(for image: NSImage) -> Int {
        let representation = image.representations.first
        let width = max(1, representation?.pixelsWide ?? Int(ceil(image.size.width)))
        let height = max(1, representation?.pixelsHigh ?? Int(ceil(image.size.height)))
        guard width <= Int.max / max(height, 1) / 4 else {
            return defaultDecodedImageCacheCostLimit
        }
        return width * height * 4
    }

    private nonisolated static func decodeImageOffMain(
        data: Data,
        maxPixelSize: CGFloat,
        encodeForDisk: Bool
    ) async -> (image: LoadedImage, encodedData: Data?)? {
        await Task.detached(priority: .utility) {
            downsampleAndEncode(data: data, maxPixelSize: maxPixelSize, encodeForDisk: encodeForDisk)
        }.value
    }

    private nonisolated static func downsampleAndEncode(
        data: Data,
        maxPixelSize: CGFloat,
        encodeForDisk: Bool
    ) -> (image: LoadedImage, encodedData: Data?)? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = MediaContentSniffer.imageSource(for: data, options: sourceOptions) else { return nil }
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0,
            height <= maxSourceImagePixels / width
        else { return nil }

        // Never upscale smaller preview images beyond their natural pixel dimensions.
        let targetMaxPixel = min(max(width, height), Int(max(1, maxPixelSize.rounded(.up))))
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetMaxPixel,
            ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let nsImage = DownsampledImageSizing.image(fromDownsampled: cgImage)
        let encodedData = encodeForDisk ? encodeCompressedImage(cgImage) : nil
        return (LoadedImage(nsImage: nsImage), encodedData)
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

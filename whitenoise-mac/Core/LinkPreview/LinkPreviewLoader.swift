//
//  LinkPreviewLoader.swift
//  whitenoise-mac
//
//  Fetches and caches link previews (HTML metadata + downsampled preview images) across two tiers:
//  a dedicated account-partitioned in-memory cache for zero-flash chat switches, backed by an
//  encrypted, HMAC-keyed on-disk cache (`LinkPreviewDiskCache`) so previews survive eviction and
//  app restarts without storing raw links on disk or repeatedly re-contacting third-party hosts.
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

    private final class AccountMemoryCache {
        let metadata: NSCache<NSString, CachedMetadata>
        let images: NSCache<NSString, NSImage>

        init() {
            let metadata = NSCache<NSString, CachedMetadata>()
            metadata.countLimit = 300
            self.metadata = metadata

            let images = NSCache<NSString, NSImage>()
            images.countLimit = LinkPreviewLoader.defaultDecodedImageCacheCountLimit
            images.totalCostLimit = LinkPreviewLoader.defaultDecodedImageCacheCostLimit
            self.images = images
        }
    }

    private struct InFlight<Result: Sendable> {
        let owner: UUID
        let accountScope: String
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

    private nonisolated struct ResolvedImageTarget: Sendable {
        let imageURL: URL
        let refreshedMetadata: LinkPreviewMetadata?
    }

    private nonisolated struct ImageLoadResult: Sendable {
        let image: LoadedImage
        let refreshedMetadata: LinkPreviewMetadata?
    }

    /// Task-local rather than a constant only so that a test can give one task tree a loader of its
    /// own, which no cache clear in a test running alongside empties. Nothing in the app sets it.
    @TaskLocal nonisolated static var shared = LinkPreviewLoader(diskCache: .shared)

    nonisolated static let htmlMIMETypes: Set<String> = ["text/html", "application/xhtml+xml"]
    nonisolated private static let acceptHeader = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.1"
    /// Widest Retina pixel dimension a preview card draws (`516pt × 2x`). Stored thumbnails are
    /// downsampled to at most this size (never upscaled) so disk footprint stays small and decodes
    /// stay fast across 1x and 2x displays.
    nonisolated static let maximumPreviewImagePixels: CGFloat = 1032
    nonisolated static let defaultDecodedImageCacheCountLimit = 128
    nonisolated static let defaultDecodedImageCacheCostLimit = 48 * 1024 * 1024

    private var cachesByAccount: [String: AccountMemoryCache] = [:]
    private var inFlightMetadata: [String: InFlight<MetadataResolution>] = [:]
    private var inFlightImages: [String: InFlight<ImageLoadResult?>] = [:]
    /// Unlinked account hex IDs already purged during this launch, so repeated app activations do
    /// not rescan the encrypted cache for an old unlinked profile.
    private var purgedUnlinkedAccounts: Set<String> = []

    private let fetch: PageFetch
    private let imageFetch: ImageFetch
    private let diskCache: LinkPreviewDiskCache?

    nonisolated init(
        fetch: @escaping PageFetch = { await RemoteImageLoader.shared.page(for: $0) },
        imageFetch: @escaping ImageFetch = { await RemoteImageLoader.shared.fetchImageData(for: $0) },
        diskCache: LinkPreviewDiskCache? = nil
    ) {
        self.fetch = fetch
        self.imageFetch = imageFetch
        self.diskCache = diskCache
    }

    // MARK: - Synchronous L1 Lookups (Zero-Flash Rendering)

    /// The cached metadata for `url`, if warm in memory: `.some(nil)` means the page has no preview.
    func cachedMetadata(for url: URL, accountIdHex: String) -> LinkPreviewMetadata?? {
        let scope = Self.normalizedAccountScope(accountIdHex)
        let key = Self.memoryKey(domain: "page", url: url, accountScope: scope)
        return cachesByAccount[scope]?.metadata.object(forKey: key as NSString).map(\.metadata)
    }

    /// The decoded preview image for `pageURL` if warm in memory.
    func cachedImage(forPageURL pageURL: URL, accountIdHex: String) -> NSImage? {
        let scope = Self.normalizedAccountScope(accountIdHex)
        let key = Self.memoryKey(domain: "page-image", url: pageURL, accountScope: scope)
        return cachesByAccount[scope]?.images.object(forKey: key as NSString)
    }

    /// The decoded standalone cover image for `imageURL` (e.g. a Nostr article cover) if warm in memory.
    func cachedStandaloneImage(for imageURL: URL, accountIdHex: String) -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let scope = Self.normalizedAccountScope(accountIdHex)
        let key = Self.memoryKey(domain: "standalone-image", url: imageURL, accountScope: scope)
        return cachesByAccount[scope]?.images.object(forKey: key as NSString)
    }

    // MARK: - Async Loads (L1 Memory -> L2 Encrypted Disk -> L3 Network)

    /// The preview metadata for `url`, checked against L1 memory, then L2 encrypted disk, and
    /// fetched at most once at a time no matter how many bubbles link it.
    func metadata(for url: URL, accountIdHex: String) async -> LinkPreviewMetadata? {
        let scope = Self.normalizedAccountScope(accountIdHex)
        let metaKey = Self.memoryKey(domain: "page", url: url, accountScope: scope)
        let imageKey = Self.memoryKey(domain: "page-image", url: url, accountScope: scope)
        if let cached = cachesByAccount[scope]?.metadata.object(forKey: metaKey as NSString) {
            return cached.metadata
        }
        if let existing = inFlightMetadata[metaKey] {
            let resolution = await existing.task.value
            // If `clearCache()` or `purgeAccount()` cancelled this entry while we waited, drop it.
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
        // The shared task owns disk persistence through completion so cancelling one initiating
        // SwiftUI view (e.g. leaving a chat mid-load) does not prevent persisting the fetched
        // preview, while `clearCache()` / `purgeAccount()` cancels this shared task directly.
        let task = Task<MetadataResolution, Never> {
            if let diskCache {
                let lookup = await diskCache.cachedPagePreview(for: url, accountIdHex: scope)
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
            if !Task.isCancelled, let diskCache, case .loaded(let metadata) = outcome {
                // Persist negative hits and text-only previews immediately. Previews that carry an
                // `imageURL` are persisted atomically once the preview image finishes downloading
                // so disk never stores a partial entry without its image.
                if let metadata {
                    if metadata.imageURL == nil {
                        await diskCache.storePagePreview(
                            for: url,
                            accountIdHex: scope,
                            title: metadata.title,
                            imageData: nil,
                            hasPreview: true
                        )
                    }
                } else {
                    await diskCache.storePagePreview(
                        for: url,
                        accountIdHex: scope,
                        title: nil,
                        imageData: nil,
                        hasPreview: false
                    )
                }
            }
            return .network(outcome)
        }
        inFlightMetadata[metaKey] = InFlight(owner: owner, accountScope: scope, task: task)
        let resolution = await task.value

        guard inFlightMetadata[metaKey]?.owner == owner else { return nil }
        inFlightMetadata[metaKey] = nil

        switch resolution {
        case .diskHit(let metadata, let loadedImage):
            let accountCache = memoryCache(forAccountScope: scope)
            accountCache.metadata.setObject(CachedMetadata(metadata), forKey: metaKey as NSString)
            if let loadedImage {
                storeImageInMemory(loadedImage.nsImage, forKey: imageKey, in: accountCache)
            }
            return metadata

        case .network(.failed):
            return nil

        case .network(.loaded(let metadata)):
            memoryCache(forAccountScope: scope).metadata.setObject(
                CachedMetadata(metadata), forKey: metaKey as NSString
            )
            return metadata
        }
    }

    /// Loads the preview image for `pageURL`, reading L1 memory, then L2 encrypted disk, and only
    /// hitting the network on a miss. Successful downloads are downsampled and persisted alongside
    /// the page's title under the HMAC-hashed page URL.
    func image(
        forPageURL pageURL: URL,
        metadata: LinkPreviewMetadata,
        accountIdHex: String
    ) async -> NSImage? {
        guard metadata.hasImage else { return nil }
        let scope = Self.normalizedAccountScope(accountIdHex)
        let metaKey = Self.memoryKey(domain: "page", url: pageURL, accountScope: scope)
        let imageKey = Self.memoryKey(domain: "page-image", url: pageURL, accountScope: scope)
        let diskCache = self.diskCache
        let fetch = self.fetch
        let initialImageURL = metadata.imageURL
        let initialTitle = metadata.title

        return await loadImage(
            key: imageKey,
            accountScope: scope,
            metadataKeyToUpdate: metaKey,
            diskRead: {
                guard let diskCache,
                    case .preview(_, let bytes?) = await diskCache.cachedPagePreview(
                        for: pageURL,
                        accountIdHex: scope
                    )
                else { return nil }
                return bytes
            },
            resolveTarget: {
                if let initialImageURL {
                    return ResolvedImageTarget(imageURL: initialImageURL, refreshedMetadata: nil)
                }
                // If metadata came from disk (no stored `imageURL`) and disk no longer holds the
                // entry, re-fetch HTML once to recover the image URL and refreshed title together.
                if case .loaded(let refreshed?) = await Self.fetchMetadata(for: pageURL, fetch: fetch),
                    let refreshedURL = refreshed.imageURL
                {
                    return ResolvedImageTarget(imageURL: refreshedURL, refreshedMetadata: refreshed)
                }
                return nil
            },
            diskWrite: { encodedBytes, refreshedMetadata in
                await diskCache?.storePagePreview(
                    for: pageURL,
                    accountIdHex: scope,
                    title: refreshedMetadata?.title ?? initialTitle,
                    imageData: encodedBytes,
                    hasPreview: true
                )
            }
        )
    }

    /// Loads a standalone preview image (such as a Nostr article cover) through L1 memory, L2
    /// encrypted HMAC-keyed disk cache, and finally `imageFetch` (pinned `RemoteMediaTransport`).
    func standaloneImage(for imageURL: URL, accountIdHex: String) async -> NSImage? {
        guard RemoteImageURLPolicy.isAllowed(imageURL) else { return nil }
        let scope = Self.normalizedAccountScope(accountIdHex)
        let imageKey = Self.memoryKey(domain: "standalone-image", url: imageURL, accountScope: scope)
        let diskCache = self.diskCache

        return await loadImage(
            key: imageKey,
            accountScope: scope,
            metadataKeyToUpdate: nil,
            diskRead: {
                await diskCache?.cachedImageData(for: imageURL, accountIdHex: scope)
            },
            resolveTarget: { ResolvedImageTarget(imageURL: imageURL, refreshedMetadata: nil) },
            diskWrite: { encodedBytes, _ in
                await diskCache?.storeImageData(encodedBytes, for: imageURL, accountIdHex: scope)
            }
        )
    }

    // MARK: - Cache Clearing, Purging & Footprint

    func diskFootprint() async -> LinkPreviewDiskCacheFootprint {
        await diskCache?.footprint() ?? .zero
    }

    /// Clears every in-memory preview entry and cancels in-flight fetches so none can repopulate L1.
    func clearCache() {
        cachesByAccount.removeAll()
        purgedUnlinkedAccounts.removeAll()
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

    /// Clears only this account's L1 memory entries and in-flight fetches, leaving other signed-in
    /// accounts untouched, and purges this account's encrypted disk entries.
    func purgeAccount(_ accountIdHex: String) async {
        let scope = Self.normalizedAccountScope(accountIdHex)
        cachesByAccount.removeValue(forKey: scope)
        for (key, entry) in inFlightMetadata where entry.accountScope == scope {
            entry.task.cancel()
            inFlightMetadata.removeValue(forKey: key)
        }
        for (key, entry) in inFlightImages where entry.accountScope == scope {
            entry.task.cancel()
            inFlightImages.removeValue(forKey: key)
        }
        await diskCache?.purgeAccount(scope)
    }

    /// Purges each currently unlinked account once per launch, pruning the tracking set whenever an
    /// account is no longer unlinked so a later unlink in the same session still purges.
    func purgeUnlinkedAccounts(_ accountIdHexes: Set<String>) async {
        let normalized = Set(accountIdHexes.map(Self.normalizedAccountScope))
        purgedUnlinkedAccounts.formIntersection(normalized)
        for accountIdHex in normalized where purgedUnlinkedAccounts.insert(accountIdHex).inserted {
            await purgeAccount(accountIdHex)
        }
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
        accountScope: String,
        metadataKeyToUpdate: String?,
        diskRead: @escaping @Sendable () async -> Data?,
        resolveTarget: @escaping @Sendable () async -> ResolvedImageTarget?,
        diskWrite: @escaping @Sendable (Data, LinkPreviewMetadata?) async -> Void
    ) async -> NSImage? {
        if let cached = cachesByAccount[accountScope]?.images.object(forKey: key as NSString) {
            return cached
        }
        if let existing = inFlightImages[key] {
            let result = await existing.task.value
            guard !existing.task.isCancelled else { return nil }
            return result?.image.nsImage
        }

        let owner = UUID()
        let imageFetch = self.imageFetch
        let hasDiskCache = self.diskCache != nil
        // The shared task owns disk persistence through completion so cancelling the initiating
        // view (e.g. switching chats before the image finishes) cannot abort persistence for
        // remaining waiters or future visits, while `clearCache()` / `purgeAccount()` cancels it.
        let task = Task<ImageLoadResult?, Never> {
            if let diskBytes = await diskRead(),
                let decoded = await Self.decodeImageOffMain(
                    data: diskBytes,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: false
                )
            {
                return ImageLoadResult(image: decoded.image, refreshedMetadata: nil)
            }

            guard let target = await resolveTarget(),
                RemoteImageURLPolicy.isAllowed(target.imageURL),
                let rawData = await imageFetch(target.imageURL),
                let decoded = await Self.decodeImageOffMain(
                    data: rawData,
                    maxPixelSize: Self.maximumPreviewImagePixels,
                    encodeForDisk: hasDiskCache
                )
            else {
                return nil
            }
            if !Task.isCancelled, let encodedBytes = decoded.encodedData {
                await diskWrite(encodedBytes, target.refreshedMetadata)
            }
            return ImageLoadResult(image: decoded.image, refreshedMetadata: target.refreshedMetadata)
        }

        inFlightImages[key] = InFlight(owner: owner, accountScope: accountScope, task: task)
        let result = await task.value

        guard inFlightImages[key]?.owner == owner else { return nil }
        inFlightImages[key] = nil

        guard let result else { return nil }
        let accountCache = memoryCache(forAccountScope: accountScope)
        if let metadataKeyToUpdate, let refreshed = result.refreshedMetadata {
            accountCache.metadata.setObject(CachedMetadata(refreshed), forKey: metadataKeyToUpdate as NSString)
        }
        storeImageInMemory(result.image.nsImage, forKey: key, in: accountCache)
        return result.image.nsImage
    }

    private func memoryCache(forAccountScope scope: String) -> AccountMemoryCache {
        if let existing = cachesByAccount[scope] { return existing }
        let created = AccountMemoryCache()
        cachesByAccount[scope] = created
        return created
    }

    private nonisolated static func normalizedAccountScope(_ accountIdHex: String) -> String {
        accountIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private nonisolated static func memoryKey(domain: String, url: URL, accountScope: String) -> String {
        "\(domain)|\(accountScope)|\(url.absoluteString)"
    }

    private func storeImageInMemory(_ image: NSImage, forKey key: String, in accountCache: AccountMemoryCache) {
        let cost = RemoteImageLoader.decodedCost(
            for: image,
            fallbackLimit: Self.defaultDecodedImageCacheCostLimit
        )
        accountCache.images.setObject(image, forKey: key as NSString, cost: cost)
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

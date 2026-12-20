import AppKit
import CryptoKit
import Foundation
import ImageIO
import MarmotKit
import Testing
import UniformTypeIdentifiers
import os

@testable import whitenoise_mac

struct LinkPreviewTests {
    private let base = URL(string: "https://example.com/articles/one")!

    private func parse(_ html: String) -> LinkPreviewMetadata? {
        LinkPreviewMetadata.parse(html: Data(html.utf8), baseURL: base)
    }

    private func document(_ blocks: [MarkdownDisplayBlock]) -> MarkdownDisplayDocument {
        MarkdownDisplayDocument(
            blocks: blocks.enumerated().map { MarkdownDisplayBlockNode(id: $0.offset, block: $0.element) },
            truncated: false
        )
    }

    private static func htmlResponse(_ url: URL, contentType: String = "text/html; charset=utf-8") -> URLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": contentType])!
    }

    @Test func readsOpenGraphTitleAndResolvesRelativeImage() throws {
        let metadata = try #require(
            parse(
                """
                <html><head>
                <meta property="og:title" content="Tom &amp; Jerry&#39;s &#x201C;Day&#x201D;">
                <meta content='/img/cover.jpg' property='og:image'>
                <title>Fallback</title>
                </head><body></body></html>
                """))
        #expect(metadata.title == "Tom & Jerry's \u{201C}Day\u{201D}")
        #expect(metadata.imageURL == URL(string: "https://example.com/img/cover.jpg"))
    }

    @Test func fallsBackToTwitterThenDocumentTitle() throws {
        let twitter = try #require(
            parse(#"<head><meta name="twitter:title" content="Tweet title"><title>Doc</title></head>"#))
        #expect(twitter.title == "Tweet title")
        #expect(twitter.imageURL == nil)

        let document = try #require(parse("<head><title>\n  Document   title \n</title></head>"))
        #expect(document.title == "Document title")
    }

    @Test func prefersSecureImageAndRejectsUnsafeImageURLs() throws {
        let secure = try #require(
            parse(
                """
                <head>
                <meta property="og:image" content="https://cdn.example.com/plain.png">
                <meta property="og:image:secure_url" content="https://cdn.example.com/secure.png">
                </head>
                """))
        #expect(secure.imageURL == URL(string: "https://cdn.example.com/secure.png"))

        for unsafe in [
            "http://cdn.example.com/a.png", "https://127.0.0.1/a.png", "https://10.0.0.4/a.png",
            "javascript:alert(1)", "https://cdn.example.com:8443/a.png", "https://user@cdn.example.com/a.png",
        ] {
            #expect(parse(#"<head><meta property="og:image" content="\#(unsafe)"></head>"#) == nil)
        }
    }

    @Test func findsMetadataBehindLargeInlineHeadScripts() throws {
        let script = "<script>" + String(repeating: "x", count: 900 * 1024) + "</script>"
        let metadata = try #require(
            parse(#"<head>\#(script)<meta property="og:image" content="https://i.example.com/v.jpg"></head>"#))
        #expect(metadata.imageURL == URL(string: "https://i.example.com/v.jpg"))
    }

    @Test func ignoresMetadataAfterTheHeadAndReturnsNilWhenEmpty() {
        #expect(parse(#"<head></head><body><meta property="og:title" content="Body"></body>"#) == nil)
        #expect(parse("<html><body>No metadata</body></html>") == nil)
        #expect(parse(#"<head><meta property="og:title" content="   "></head>"#) == nil)
    }

    @Test func boundsAndSanitizesTheTitle() throws {
        let long = String(repeating: "a", count: 1_000)
        let metadata = try #require(parse(#"<head><meta property="og:title" content="\u{202E}\#(long)"></head>"#))
        let title = try #require(metadata.title)
        #expect(title.count == LinkPreviewMetadata.maximumTitleLength)
        #expect(!title.unicodeScalars.contains("\u{202E}"))
    }

    @Test func previewURLPicksTheFirstFetchableLink() {
        var text = AttributedString("mail http https")
        text[text.range(of: "mail")!].link = URL(string: "mailto:someone@example.com")
        text[text.range(of: "http ")!].link = URL(string: "http://insecure.example.com")
        text[text.range(of: "https")!].link = URL(string: "https://secure.example.com/page")

        #expect(
            LinkPreviewMetadata.previewURL(in: document([.paragraph(text)]))
                == URL(string: "https://secure.example.com/page"))
        #expect(LinkPreviewMetadata.previewURL(in: nil) == nil)
        #expect(LinkPreviewMetadata.previewURL(in: document([.codeBlock("https://example.com")])) == nil)
    }

    @Test func previewURLLooksInsideQuotesAndLists() {
        var linked = AttributedString("site")
        linked.link = URL(string: "https://nested.example.com")
        let quote = MarkdownDisplayBlock.blockQuote([MarkdownDisplayBlockNode(id: 0, block: .paragraph(linked))])
        #expect(
            LinkPreviewMetadata.previewURL(in: document([.paragraph(AttributedString("plain")), quote]))
                == URL(string: "https://nested.example.com"))
    }

    @Test func fetchParsesOnlyHTMLResponsesAgainstTheFinalURL() async throws {
        let html = Data(#"<head><meta property="og:image" content="cover.png"></head>"#.utf8)
        let finalURL = URL(string: "https://final.example.com/dir/page")!

        let parsed = await LinkPreviewLoader.fetchMetadata(for: base) { request in
            #expect(request.value(forHTTPHeaderField: "Accept")?.hasPrefix("text/html") == true)
            return (html, Self.htmlResponse(finalURL))
        }
        #expect(
            parsed
                == .loaded(
                    LinkPreviewMetadata(title: nil, imageURL: URL(string: "https://final.example.com/dir/cover.png"))))

        let image = await LinkPreviewLoader.fetchMetadata(for: base) { _ in
            (html, Self.htmlResponse(finalURL, contentType: "image/png"))
        }
        #expect(image == .loaded(nil))

        let failed = await LinkPreviewLoader.fetchMetadata(for: base) { _ in nil }
        #expect(failed == .failed)
    }

    @Test func fetchNeverContactsUnsafeHosts() async {
        for raw in [
            "http://example.com", "https://localhost/page", "https://192.168.1.1/", "https://example.com:8443/",
        ] {
            let result = await LinkPreviewLoader.fetchMetadata(for: URL(string: raw)!) { _ in
                Issue.record("fetched \(raw)")
                return nil
            }
            #expect(result == .loaded(nil))
        }
    }

    @MainActor
    @Test func loaderCachesAnswersButRetriesFailures() async {
        let counter = FetchCounter()
        let html = Data(#"<head><title>Cached</title></head>"#.utf8)
        let url = URL(string: "https://cache.example.com/a")!
        let failing = URL(string: "https://cache.example.com/down")!
        let loader = LinkPreviewLoader { request in
            await counter.increment()
            guard request.url != failing else { return nil }
            return (html, Self.htmlResponse(request.url!))
        }

        #expect(await loader.metadata(for: url)?.title == "Cached")
        #expect(await loader.metadata(for: url)?.title == "Cached")
        #expect(loader.cachedMetadata(for: url) == .some(LinkPreviewMetadata(title: "Cached", imageURL: nil)))

        #expect(await loader.metadata(for: failing) == nil)
        #expect(loader.cachedMetadata(for: failing) == nil)
        #expect(await loader.metadata(for: failing) == nil)
        #expect(await counter.value == 3)

        loader.clearCache()
        #expect(loader.cachedMetadata(for: url) == nil)
    }

    @Test func cardHostDropsTheWWWPrefix() {
        #expect(LinkPreviewCardContent.host(for: URL(string: "https://www.example.com/a")!) == "example.com")
        #expect(LinkPreviewCardContent.host(for: URL(string: "https://news.example.com")!) == "news.example.com")
    }

    @MainActor
    @Test func previewsAreOffByDefaultAndPersistTheChoice() throws {
        let suiteName = "LinkPreviewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = LinkPreviewPreference(defaults: defaults)
        #expect(!initial.showsPreviews)

        initial.setShowsPreviews(true)
        #expect(LinkPreviewPreference(defaults: defaults).showsPreviews)

        initial.reset()
        #expect(!LinkPreviewPreference(defaults: defaults).showsPreviews)
    }

    // MARK: - Encrypted Hashed Disk Cache & Synchronous Warm Lookups

    private static func makeTestPNGData(width: Int = 32, height: Int = 20) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let buffer = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, cgImage, nil)
        #expect(CGImageDestinationFinalize(destination))
        return buffer as Data
    }

    private static func makeDiskCache(
        root: URL,
        keyByte: UInt8 = 0x42,
        now: @escaping @Sendable () -> TimeInterval = { 1_750_000_000 },
        evictionPolicy: LinkPreviewDiskCache.EvictionPolicy = .standard,
        keyDeleter: @escaping @Sendable () -> Void = {}
    ) -> LinkPreviewDiskCache {
        LinkPreviewDiskCache(
            directoryResolver: { root },
            keyProvider: { SymmetricKey(data: Data(repeating: keyByte, count: 32)) },
            keyDeleter: keyDeleter,
            timestampProvider: now,
            evictionPolicy: evictionPolicy
        )
    }

    @MainActor
    @Test func diskCachePersistsMetadataAndImageAcrossRestartsWithoutStoringRawURLs() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-disk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pageURL = URL(string: "https://secret-host.example.com/private/story?token=abc123")!
        let imageURL = URL(string: "https://cdn.secret-host.example.com/banners/cover-999.png")!
        let secretTitle = "Top Secret Link Title 42"
        let pngBytes = try Self.makeTestPNGData(width: 64, height: 32)
        let html = Data(
            """
            <html><head>
            <meta property="og:title" content="\(secretTitle)">
            <meta property="og:image" content="\(imageURL.absoluteString)">
            </head></html>
            """.utf8)

        let diskCache = Self.makeDiskCache(root: root)
        let pageFetches = FetchCounter()
        let imageFetches = FetchCounter()

        let firstLoader = LinkPreviewLoader(
            fetch: { request in
                await pageFetches.increment()
                return (html, Self.htmlResponse(request.url!))
            },
            imageFetch: { _ in
                await imageFetches.increment()
                return pngBytes
            },
            diskCache: diskCache
        )

        let metadata = try #require(await firstLoader.metadata(for: pageURL, accountIdHex: "acct-1"))
        #expect(metadata.title == secretTitle)
        #expect(metadata.imageURL == imageURL)
        #expect(metadata.hasImage)

        let image = try #require(
            await firstLoader.image(forPageURL: pageURL, metadata: metadata, accountIdHex: "acct-1")
        )
        #expect(image.representations.first?.pixelsWide == 64)
        // Synchronous L1 hit avoids placeholder flash when re-entering the chat.
        #expect(firstLoader.cachedMetadata(for: pageURL, accountIdHex: "acct-1") == .some(metadata))
        #expect(firstLoader.cachedImage(forPageURL: pageURL, accountIdHex: "acct-1") != nil)
        #expect(await pageFetches.value == 1)
        #expect(await imageFetches.value == 1)

        // Verify neither URLs nor plaintext title appear anywhere in filenames or file bytes on disk.
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let diskURLs = enumerator.allObjects.compactMap { $0 as? URL }
        var regularFileCount = 0
        for fileURL in diskURLs {
            let path = fileURL.path(percentEncoded: false)
            #expect(!path.contains("secret-host"))
            #expect(!path.contains("abc123"))
            #expect(!path.contains("cover-999"))
            if (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                regularFileCount += 1
                let raw = try Data(contentsOf: fileURL)
                for sensitive in ["secret-host", "private/story", "abc123", "cover-999", secretTitle] {
                    #expect(raw.range(of: Data(sensitive.utf8)) == nil)
                }
            }
        }
        #expect(regularFileCount == 2)  // metadata.bin + image.bin

        // Simulate app relaunch with a fresh loader over the same disk cache: zero network calls.
        let relaunchedLoader = LinkPreviewLoader(
            fetch: { _ in
                Issue.record("unexpected network HTML fetch on warm disk cache")
                return nil
            },
            imageFetch: { _ in
                Issue.record("unexpected network image fetch on warm disk cache")
                return nil
            },
            diskCache: diskCache
        )

        let restored = try #require(await relaunchedLoader.metadata(for: pageURL, accountIdHex: "acct-1"))
        #expect(restored.title == secretTitle)
        #expect(restored.hasImage)
        #expect(restored.imageURL == nil)
        // Disk hit hydrates the decoded L1 image before returning metadata.
        #expect(relaunchedLoader.cachedImage(forPageURL: pageURL, accountIdHex: "acct-1") != nil)
    }

    @MainActor
    @Test func diskCacheIsolatesAccountsAndPurgesOneAccountWithoutAffectingAnother() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-accounts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = URL(string: "https://shared.example.com/post")!
        let html = Data(#"<head><title>Shared Post</title></head>"#.utf8)
        let diskCache = Self.makeDiskCache(root: root)
        let fetches = FetchCounter()

        let loader = LinkPreviewLoader(
            fetch: { request in
                await fetches.increment()
                return (html, Self.htmlResponse(request.url!))
            },
            diskCache: diskCache
        )

        #expect(await loader.metadata(for: url, accountIdHex: "account-a")?.title == "Shared Post")
        // account-b must not reuse account-a's cached entry.
        #expect(loader.cachedMetadata(for: url, accountIdHex: "account-b") == nil)
        #expect(await loader.metadata(for: url, accountIdHex: "account-b")?.title == "Shared Post")
        #expect(await fetches.value == 2)

        await loader.purgeAccount("account-a")
        #expect(await diskCache.cachedPagePreview(for: url, accountIdHex: "account-a") == .miss)
        #expect(
            await diskCache.cachedPagePreview(for: url, accountIdHex: "account-b")
                == .preview(title: "Shared Post", imageData: nil))
    }

    @MainActor
    @Test func diskCacheHonorsPositiveAndNegativeTTLsAndEvictsOldestEntries() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-ttl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let clock = OSAllocatedUnfairLock<TimeInterval>(initialState: 1_000)
        let policy = LinkPreviewDiskCache.EvictionPolicy(
            maxEntryCount: 2,
            maxTotalBytes: 10 * 1024 * 1024,
            positiveTTLSeconds: 100,
            negativeTTLSeconds: 20
        )
        let diskCache = Self.makeDiskCache(
            root: root,
            now: { clock.withLock { $0 } },
            evictionPolicy: policy
        )

        let url1 = URL(string: "https://ttl.example.com/1")!
        let url2 = URL(string: "https://ttl.example.com/2")!
        let url3 = URL(string: "https://ttl.example.com/3")!

        await diskCache.storePagePreview(
            for: url1, accountIdHex: "acct", title: "One", imageData: nil, hasPreview: true)
        clock.withLock { $0 = 1_005 }
        await diskCache.storePagePreview(for: url2, accountIdHex: "acct", title: nil, imageData: nil, hasPreview: false)

        // Within negative TTL -> `.noPreview` hit.
        clock.withLock { $0 = 1_015 }
        #expect(await diskCache.cachedPagePreview(for: url2, accountIdHex: "acct") == .noPreview)

        // Past negative TTL (20s), still within positive TTL (100s).
        clock.withLock { $0 = 1_030 }
        #expect(await diskCache.cachedPagePreview(for: url2, accountIdHex: "acct") == .miss)
        #expect(
            await diskCache.cachedPagePreview(for: url1, accountIdHex: "acct") == .preview(title: "One", imageData: nil)
        )

        // Add two more entries past maxEntryCount (2) -> oldest (url1) is evicted.
        clock.withLock { $0 = 1_040 }
        await diskCache.storePagePreview(
            for: url2, accountIdHex: "acct", title: "Two", imageData: nil, hasPreview: true)
        clock.withLock { $0 = 1_050 }
        await diskCache.storePagePreview(
            for: url3, accountIdHex: "acct", title: "Three", imageData: nil, hasPreview: true)

        #expect(await diskCache.cachedPagePreview(for: url1, accountIdHex: "acct") == .miss)
        #expect(
            await diskCache.cachedPagePreview(for: url2, accountIdHex: "acct") == .preview(title: "Two", imageData: nil)
        )
        #expect(
            await diskCache.cachedPagePreview(for: url3, accountIdHex: "acct")
                == .preview(title: "Three", imageData: nil))

        // Advance past positive TTL -> remaining entries expire.
        clock.withLock { $0 = 1_200 }
        #expect(await diskCache.cachedPagePreview(for: url2, accountIdHex: "acct") == .miss)
        #expect(await diskCache.cachedPagePreview(for: url3, accountIdHex: "acct") == .miss)
    }

    @MainActor
    @Test func standaloneImagesCacheInMemoryAndOnEncryptedDisk() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-standalone-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let coverURL = URL(string: "https://articles.example.com/covers/hero.png")!
        let pngBytes = try Self.makeTestPNGData(width: 48, height: 24)
        let diskCache = Self.makeDiskCache(root: root)
        let fetches = FetchCounter()

        let first = LinkPreviewLoader(
            imageFetch: { _ in
                await fetches.increment()
                return pngBytes
            },
            diskCache: diskCache
        )

        let loaded = try #require(await first.standaloneImage(for: coverURL, accountIdHex: "acct-1"))
        #expect(loaded.representations.first?.pixelsWide == 48)
        #expect(first.cachedStandaloneImage(for: coverURL, accountIdHex: "acct-1") != nil)
        #expect(await fetches.value == 1)

        // Fresh loader reads from encrypted disk with zero network fetches.
        let second = LinkPreviewLoader(
            imageFetch: { _ in
                Issue.record("unexpected network fetch for cached standalone cover")
                return nil
            },
            diskCache: diskCache
        )
        let restored = try #require(await second.standaloneImage(for: coverURL, accountIdHex: "acct-1"))
        #expect(restored.representations.first?.pixelsWide == 48)
        #expect(second.cachedStandaloneImage(for: coverURL, accountIdHex: "acct-1") != nil)
    }

    @MainActor
    @Test func disablingLinkPreviewsPreferencePurgesMemoryAndDiskCache() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-disable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let diskCache = Self.makeDiskCache(root: root)
        let loader = LinkPreviewLoader(
            fetch: { request in
                (Data(#"<head><title>Preview</title></head>"#.utf8), Self.htmlResponse(request.url!))
            },
            diskCache: diskCache
        )
        let url = URL(string: "https://disable.example.com/page")!
        let defaults = EphemeralUserDefaults()
        var purgeTask: Task<Void, Never>?
        let preference = LinkPreviewPreference(
            defaults: defaults,
            onDisable: {
                purgeTask = loader.clearCacheAndPurgeDisk()
            })

        preference.setShowsPreviews(true)
        #expect(await loader.metadata(for: url, accountIdHex: "acct")?.title == "Preview")
        #expect(loader.cachedMetadata(for: url, accountIdHex: "acct") != nil)
        #expect(await diskCache.footprint().entryCount == 1)

        preference.setShowsPreviews(false)
        #expect(loader.cachedMetadata(for: url, accountIdHex: "acct") == nil)
        await purgeTask?.value
        #expect(await diskCache.footprint() == .zero)
        #expect(await diskCache.cachedPagePreview(for: url, accountIdHex: "acct") == .miss)
    }

    @MainActor
    @Test func settingsFootprintIncludesPreviewOnlyCacheAndAttachmentRemovalPreservesPreviews() async throws {
        let mediaRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-cache-\(UUID().uuidString)", isDirectory: true)
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("preview-cache-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: mediaRoot)
            try? FileManager.default.removeItem(at: previewRoot)
        }

        let deletedKey = OSAllocatedUnfairLock(initialState: false)
        let previewDiskCache = Self.makeDiskCache(
            root: previewRoot,
            keyDeleter: { deletedKey.withLock { $0 = true } }
        )
        let previewLoader = LinkPreviewLoader(
            fetch: { request in
                (Data(#"<head><title>Cleared</title></head>"#.utf8), Self.htmlResponse(request.url!))
            },
            diskCache: previewDiskCache
        )
        let mediaCache = MessageMediaDiskCache(
            directoryResolver: { mediaRoot },
            keyProvider: { SymmetricKey(data: Data(repeating: 0x33, count: 32)) },
            keyDeleter: {}
        )
        let state = WorkspaceState(mediaDiskCache: mediaCache)
        let url = URL(string: "https://clear.example.com/article")!

        #expect(await previewLoader.metadata(for: url, accountIdHex: "acct")?.title == "Cleared")
        let previewBytes = await previewDiskCache.footprint().byteCount
        #expect(previewBytes > 0)

        // Preview-only case: Data Usage footprint reflects preview bytes so Clear Cache is enabled.
        await state.refreshMediaCacheFootprint(linkPreviewLoader: previewLoader)
        #expect(state.mediaCacheFootprint.byteCount == previewBytes)

        // Attachment-removal invalidation (`includeLinkPreviews: false`) preserves link previews.
        await state.clearMediaCache(includeLinkPreviews: false, linkPreviewLoader: previewLoader)
        #expect(previewLoader.cachedMetadata(for: url, accountIdHex: "acct") != nil)
        #expect(await previewDiskCache.footprint().byteCount == previewBytes)
        #expect(state.mediaCacheFootprint.byteCount == previewBytes)
        #expect(state.mediaCacheReclaimedByteCount == 0)

        // Explicit Settings Clear Cache (`includeLinkPreviews: true`) clears link previews too.
        await state.clearMediaCache(includeLinkPreviews: true, linkPreviewLoader: previewLoader)
        #expect(previewLoader.cachedMetadata(for: url, accountIdHex: "acct") == nil)
        #expect(await previewDiskCache.footprint() == .zero)
        #expect(state.mediaCacheFootprint == .zero)
        #expect(state.mediaCacheReclaimedByteCount == previewBytes)
        #expect(!deletedKey.withLock { $0 })

        // Full erase removes the encryption key too.
        await previewLoader.purgeAll(removeEncryptionKey: true)
        #expect(deletedKey.withLock { $0 })
    }

    @MainActor
    @Test func signingOutLabeledActiveAndBackgroundAccountsPurgesEachAccountsEncryptedPreviews() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-preview-signout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let personalHex = String(repeating: "a", count: 64)
        let workHex = String(repeating: "b", count: 64)
        let personalSummary = AccountSummaryFfi(
            label: "Personal",
            accountIdHex: personalHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let workSummary = AccountSummaryFfi(
            label: "Work",
            accountIdHex: workHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [personalSummary, workSummary])
        let personalAccount = AccountItem(summary: personalSummary)
        let workAccount = AccountItem(summary: workSummary)
        // Regression guard: labels differ from hex IDs (`account.id != account.accountIdHex`).
        #expect(personalAccount.id == "Personal")
        #expect(workAccount.id == "Work")

        let workspace = WorkspaceState(accounts: [personalAccount, workAccount])
        workspace.client = runtime
        workspace.activeAccountId = personalAccount.id

        let diskCache = Self.makeDiskCache(root: root)
        let loader = LinkPreviewLoader(
            fetch: { request in
                (Data(#"<head><title>Signed Out</title></head>"#.utf8), Self.htmlResponse(request.url!))
            },
            diskCache: diskCache
        )
        let url = URL(string: "https://signout.example.com/item")!

        #expect(await loader.metadata(for: url, accountIdHex: personalAccount.accountIdHex)?.title == "Signed Out")
        #expect(await loader.metadata(for: url, accountIdHex: workAccount.accountIdHex)?.title == "Signed Out")

        // Background account sign-out purges only Work's disk entries (by hex, despite label ID).
        try await AccountExit.finishSigningOut(
            accountId: workAccount.id,
            in: workspace,
            client: runtime,
            postSettingsHandoff: false,
            linkPreviewLoader: loader
        )
        #expect(await diskCache.cachedPagePreview(for: url, accountIdHex: workAccount.accountIdHex) == .miss)
        #expect(
            await diskCache.cachedPagePreview(for: url, accountIdHex: personalAccount.accountIdHex)
                == .preview(title: "Signed Out", imageData: nil))

        // Active account sign-out purges Personal's disk entries too.
        try await AccountExit.finishSigningOut(
            accountId: personalAccount.id,
            in: workspace,
            client: runtime,
            postSettingsHandoff: false,
            linkPreviewLoader: loader
        )
        #expect(await diskCache.cachedPagePreview(for: url, accountIdHex: personalAccount.accountIdHex) == .miss)
        #expect(await diskCache.footprint() == .zero)
    }
}

private actor FetchCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

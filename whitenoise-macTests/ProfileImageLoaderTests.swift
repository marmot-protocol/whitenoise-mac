import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// kind:0 profile pictures are fetched only through MDK's `downloadProfileImage`, never by the
/// app's own transport, and draw initials whenever MDK cannot serve them.
struct ProfileImageLoaderTests: WorkspaceTestSupport {
    /// Records every fetch the loader hands MDK and answers from a fixed table.
    private final class Downloads: @unchecked Sendable {
        private let lock = NSLock()
        private var bytesByURL: [String: Data]
        private var calls: [(url: String, maxBytes: UInt64)] = []

        init(_ bytesByURL: [String: Data] = [:]) {
            self.bytesByURL = bytesByURL
        }

        var urls: [String] {
            lock.lock()
            defer { lock.unlock() }
            return calls.map(\.url)
        }

        var maxBytes: [UInt64] {
            lock.lock()
            defer { lock.unlock() }
            return calls.map(\.maxBytes)
        }

        func set(_ data: Data, for url: String) {
            lock.lock()
            bytesByURL[url] = data
            lock.unlock()
        }

        var download: ProfileImageLoader.Download {
            { [self] url, maxBytes in
                lock.lock()
                calls.append((url, maxBytes))
                let data = bytesByURL[url]
                lock.unlock()
                guard let data else { throw MarmotKitError.MediaDownloadFailed(details: "unreachable") }
                return data
            }
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_000_000)

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func advance(by interval: TimeInterval) {
            lock.lock()
            current += interval
            lock.unlock()
        }
    }

    private static let pictureURL = URL(string: "https://images.example.com/alice.png")!

    private static func loader(
        _ downloads: Downloads?,
        clock: Clock = Clock()
    ) -> ProfileImageLoader {
        ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            now: { clock.now },
            download: downloads?.download
        )
    }

    @Test func fetchesThroughMDKWithTheIOSByteCapAndDecodesOnTheHost() async throws {
        let downloads = Downloads([Self.pictureURL.absoluteString: try Self.testPNGData(width: 64, height: 48)])
        let loader = Self.loader(downloads)

        let image = try #require(await loader.image(for: Self.pictureURL, maxPixelSize: 32))

        #expect(downloads.urls == [Self.pictureURL.absoluteString])
        #expect(downloads.maxBytes == [2 * 1_024 * 1_024])
        // Downsampled on the host to the size it is drawn at.
        #expect(max(image.nsImage.size.width, image.nsImage.size.height) <= 32)
        #expect(loader.decodedImage(for: Self.pictureURL, maxPixelSize: 32) != nil)
    }

    @Test func anotherSizeOfTheSamePictureDoesNotFetchAgain() async throws {
        let downloads = Downloads([Self.pictureURL.absoluteString: try Self.testPNGData(width: 64, height: 48)])
        let loader = Self.loader(downloads)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 56) != nil)

        #expect(downloads.urls.count == 1)
    }

    /// No URLSession fallback: without a runtime nothing is fetched and the view keeps its initials.
    @Test func withoutARuntimeNothingIsFetched() async {
        let loader = Self.loader(nil)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)
    }

    @Test func refusedURLsNeverReachMDK() async throws {
        let downloads = Downloads()
        let loader = Self.loader(downloads)

        for raw in ["http://images.example.com/a.png", "https://127.0.0.1/a.png", "https://user@evil.example/a.png"] {
            #expect(await loader.image(for: try #require(URL(string: raw)), maxPixelSize: 32) == nil)
        }

        #expect(downloads.urls.isEmpty)
    }

    /// A picture MDK cannot serve is left alone for a while instead of being asked for every time
    /// its row scrolls back on screen, and is tried again once that while has passed.
    @Test func aFailedPictureIsRetriedOnlyAfterTheRetryInterval() async throws {
        let downloads = Downloads()
        let clock = Clock()
        let loader = Self.loader(downloads, clock: clock)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)
        #expect(downloads.urls.count == 1)

        downloads.set(try Self.testPNGData(width: 16, height: 16), for: Self.pictureURL.absoluteString)
        clock.advance(by: ProfileImageLoader.defaultFailureRetryInterval + 1)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
        #expect(downloads.urls.count == 2)
    }

    @Test func bytesThatAreNotAnImageDrawInitials() async {
        let downloads = Downloads([Self.pictureURL.absoluteString: Data("<html>".utf8)])
        let loader = Self.loader(downloads)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)
    }

    @Test func aPrimedPictureDrawsWithoutAFetch() async throws {
        let downloads = Downloads()
        let loader = Self.loader(downloads)

        loader.prime(url: Self.pictureURL, data: try Self.testPNGData(width: 40, height: 40))

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
        #expect(downloads.urls.isEmpty)
    }

    /// Priming is a shortcut past the network, never past `RemoteImageURLPolicy`; and empty or
    /// oversized bodies are refused, so the primed slots bound bytes and not just a count.
    @Test func refusedURLsAndBodiesAreNotPrimed() async throws {
        let loader = Self.loader(nil)
        let png = try Self.testPNGData(width: 40, height: 40)
        let privateURL = try #require(URL(string: "https://192.168.1.10/avatar.png"))

        loader.prime(url: privateURL, data: png)
        loader.prime(url: Self.pictureURL, data: Data())
        #expect(await loader.image(for: privateURL, maxPixelSize: 32) == nil)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)

        var oversized = png
        oversized.append(Data(count: Int(ProfileImageLoader.maxBytes)))
        loader.prime(url: Self.pictureURL, data: oversized)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) == nil)
    }

    /// Oldest primed picture out first past the limit.
    @Test func evictsThePrimedPictureItHeldLongest() async throws {
        let loader = Self.loader(nil)
        let png = try Self.testPNGData(width: 40, height: 40)
        let urls = try (0...ProfileImageLoader.primedSourceLimit).map { index in
            try #require(URL(string: "https://blossom.example/upload-\(index).png"))
        }

        for url in urls {
            loader.prime(url: url, data: png)
        }

        #expect(await loader.image(for: urls[0], maxPixelSize: 32) == nil)
        for url in urls.dropFirst() {
            #expect(await loader.image(for: url, maxPixelSize: 32) != nil)
        }
    }

    /// The media wipe (`clearLocalCache()`) drops decoded images, but the account's own picture
    /// keeps drawing from the bytes this loader still holds.
    @Test func theMediaWipeLeavesPrimedPicturesDrawable() async throws {
        let decoder = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let loader = ProfileImageLoader(decoder: decoder)
        loader.prime(url: Self.pictureURL, data: try Self.testPNGData(width: 40, height: 40))
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)

        decoder.clearLocalCache()

        #expect(loader.decodedImage(for: Self.pictureURL, maxPixelSize: 32) == nil)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
    }

    @Test func clearingTheCacheDropsFetchedAndPrimedPictures() async throws {
        let downloads = Downloads([Self.pictureURL.absoluteString: try Self.testPNGData(width: 64, height: 48)])
        let loader = Self.loader(downloads)
        let primedURL = URL(string: "https://images.example.com/me.png")!
        loader.prime(url: primedURL, data: try Self.testPNGData(width: 40, height: 40))
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)

        loader.clearCache()

        // The fetched picture's bytes are gone, so another size has to ask MDK again; the primed
        // one is gone outright, and its URL now goes to MDK, which does not have it.
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 56) != nil)
        #expect(downloads.urls == [Self.pictureURL.absoluteString, Self.pictureURL.absoluteString])
        #expect(await loader.image(for: primedURL, maxPixelSize: 56) == nil)
    }

    @Test func installingARuntimeRoutesFetchesToItsDownloadProfileImage() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.profileImageBytesByURL[Self.pictureURL.absoluteString] = try Self.testPNGData(width: 20, height: 20)
        let loader = Self.loader(nil)

        loader.install(runtime: runtime)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
        #expect(runtime.downloadedProfileImageRequests == [Self.pictureURL.absoluteString])

        loader.install(runtime: nil)
        #expect(await loader.image(for: URL(string: "https://images.example.com/bob.png")!, maxPixelSize: 32) == nil)
        #expect(runtime.downloadedProfileImageRequests == [Self.pictureURL.absoluteString])
    }

    /// Priming fresh bytes for a URL that was already decoded must evict the stale decoded bitmap
    /// so views draw the newly primed image instead of returning the old entry from `decoder`.
    @Test func primeReplacesPreviouslyDecodedImageAtSameURL() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let downloads = Downloads([Self.pictureURL.absoluteString: landscape])
        let loader = Self.loader(downloads)

        let first = try #require(await loader.image(for: Self.pictureURL, maxPixelSize: 32))
        #expect(first.nsImage.size.width > first.nsImage.size.height)

        loader.prime(url: Self.pictureURL, data: portrait)
        #expect(loader.decodedImage(for: Self.pictureURL, maxPixelSize: 32) == nil)

        let second = try #require(await loader.image(for: Self.pictureURL, maxPixelSize: 32))
        #expect(second.nsImage.size.height > second.nsImage.size.width)
        #expect(downloads.urls.count == 1)
    }

    /// `clearCache()` must also drop decoded profile pictures from `decoder` without touching
    /// unrelated local attachment decodes.
    @Test func clearCacheDropsDecodedProfilePicturesOnly() async throws {
        let png = try Self.testPNGData(width: 64, height: 48)
        let decoder = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let loader = ProfileImageLoader(decoder: decoder, download: downloads.download)

        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 32) != nil)
        #expect(await decoder.image(for: png, cacheKey: "attachment-1", maxPixelSize: 32) != nil)

        loader.clearCache()

        #expect(loader.decodedImage(for: Self.pictureURL, maxPixelSize: 32) == nil)
        #expect(decoder.decodedImage(forLocalImageID: "attachment-1", maxPixelSize: 32) != nil)
    }

    /// A privacy wipe (`clearCache()`) racing between a completed download and the host decode
    /// must disown the pre-wipe bytes instead of writing them into `decoder` or returning them.
    @Test func clearCacheBetweenFetchAndDecodeLeavesCachesEmpty() async throws {
        let png = try Self.testPNGData(width: 64, height: 48)
        let decoder = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let (enteredStream, entered) = AsyncStream<Void>.makeStream()
        let (releaseStream, release) = AsyncStream<Void>.makeStream()
        let loader = ProfileImageLoader(
            decoder: decoder,
            download: downloads.download,
            beforeDecode: {
                entered.yield()
                for await _ in releaseStream { break }
            }
        )

        let loadTask = Task { await loader.image(for: Self.pictureURL, maxPixelSize: 32) }
        for await _ in enteredStream { break }

        loader.clearCache()
        decoder.clearCache()
        release.yield()
        release.finish()

        #expect(await loadTask.value == nil)
        #expect(loader.decodedImage(for: Self.pictureURL, maxPixelSize: 32) == nil)
        // Confirm sourceCache stayed empty too: a fresh load after releasing must fetch again.
        loader.install(download: nil)
        #expect(await loader.image(for: Self.pictureURL, maxPixelSize: 56) == nil)
    }

    /// Priming new bytes between an earlier fetch and its decode must discard the stale load
    /// rather than letting it overwrite the primed image.
    @Test func primeBetweenFetchAndDecodeDiscardsStaleFetch() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let downloads = Downloads([Self.pictureURL.absoluteString: landscape])
        let (enteredStream, entered) = AsyncStream<Void>.makeStream()
        let (releaseStream, release) = AsyncStream<Void>.makeStream()
        let firstPause = LockFlag()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            download: downloads.download,
            beforeDecode: {
                guard firstPause.claimOnce() else { return }
                entered.yield()
                for await _ in releaseStream { break }
            }
        )

        let staleTask = Task { await loader.image(for: Self.pictureURL, maxPixelSize: 32) }
        for await _ in enteredStream { break }

        loader.prime(url: Self.pictureURL, data: portrait)
        release.yield()
        release.finish()

        #expect(await staleTask.value == nil)
        let primed = try #require(await loader.image(for: Self.pictureURL, maxPixelSize: 32))
        #expect(primed.nsImage.size.height > primed.nsImage.size.width)
    }
}

private nonisolated final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claimOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

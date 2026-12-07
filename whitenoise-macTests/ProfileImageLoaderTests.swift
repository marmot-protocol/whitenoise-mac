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
}

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// kind:0 profile pictures are fetched only through MDK's `downloadProfileImage`, never by the
/// app's own transport, and draw initials whenever MDK cannot serve them.
struct ProfileImageLoaderTests: WorkspaceTestSupport {
    /// Records every fetch the loader hands MDK and answers from a fixed table.
    private final class Downloads: @unchecked Sendable {
        nonisolated struct Call: Equatable, Sendable {
            let accountRef: String
            let profileAccountIdHex: String
            let url: String
            let maxBytes: UInt64
        }

        private let lock = NSLock()
        private var bytesByURL: [String: Data]
        private var blockedProfileIds: Set<String> = []
        private var calls: [Call] = []

        init(_ bytesByURL: [String: Data] = [:]) {
            self.bytesByURL = bytesByURL
        }

        var recordedCalls: [Call] {
            lock.lock()
            defer { lock.unlock() }
            return calls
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

        func setBlocked(_ profileIdHex: String, blocked: Bool) {
            lock.lock()
            if blocked {
                blockedProfileIds.insert(profileIdHex.lowercased())
            } else {
                blockedProfileIds.remove(profileIdHex.lowercased())
            }
            lock.unlock()
        }

        var download: ProfileImageLoader.Download {
            { [self] accountRef, profileAccountIdHex, url, maxBytes in
                let (data, isBlocked): (Data?, Bool) = lock.withLock {
                    calls.append(
                        Call(
                            accountRef: accountRef,
                            profileAccountIdHex: profileAccountIdHex,
                            url: url,
                            maxBytes: maxBytes
                        )
                    )
                    return (bytesByURL[url], blockedProfileIds.contains(profileAccountIdHex.lowercased()))
                }
                if isBlocked {
                    throw MarmotKitError.HeldForBlockedAccount
                }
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
    private static let accountRef = "account-a"
    private static let profileId = String(repeating: "a", count: 64)

    private static func loader(
        _ downloads: Downloads?,
        clock: Clock = Clock(),
        accountRef: String? = ProfileImageLoaderTests.accountRef
    ) -> ProfileImageLoader {
        ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            now: { clock.now },
            accountRef: accountRef,
            download: downloads?.download
        )
    }

    @Test func fetchesThroughMDKWithTheIOSByteCapAndDecodesOnTheHost() async throws {
        let downloads = Downloads([Self.pictureURL.absoluteString: try Self.testPNGData(width: 64, height: 48)])
        let loader = Self.loader(downloads)

        let image = try #require(
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        )

        #expect(
            downloads.recordedCalls == [
                Downloads.Call(
                    accountRef: Self.accountRef,
                    profileAccountIdHex: Self.profileId,
                    url: Self.pictureURL.absoluteString,
                    maxBytes: 2 * 1_024 * 1_024
                )
            ]
        )
        // Downsampled on the host to the size it is drawn at.
        #expect(max(image.nsImage.size.width, image.nsImage.size.height) <= 32)
        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
    }

    @Test func anotherSizeOfTheSamePictureDoesNotFetchAgain() async throws {
        let downloads = Downloads([Self.pictureURL.absoluteString: try Self.testPNGData(width: 64, height: 48)])
        let loader = Self.loader(downloads)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 56) != nil)

        #expect(downloads.urls.count == 1)
    }

    /// No URLSession fallback: without a runtime nothing is fetched and the view keeps its initials.
    @Test func withoutARuntimeNothingIsFetched() async {
        let loader = Self.loader(nil)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
    }

    @Test func refusedURLsNeverReachMDK() async throws {
        let downloads = Downloads()
        let loader = Self.loader(downloads)

        for raw in ["http://images.example.com/a.png", "https://127.0.0.1/a.png", "https://user@evil.example/a.png"] {
            #expect(
                await loader.image(
                    for: try #require(URL(string: raw)), profileAccountIdHex: Self.profileId, maxPixelSize: 32
                ) == nil
            )
        }

        #expect(downloads.urls.isEmpty)
    }

    /// A picture MDK cannot serve is left alone for a while instead of being asked for every time
    /// its row scrolls back on screen, and is tried again once that while has passed.
    @Test func aFailedPictureIsRetriedOnlyAfterTheRetryInterval() async throws {
        let downloads = Downloads()
        let clock = Clock()
        let loader = Self.loader(downloads, clock: clock)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(downloads.urls.count == 1)

        downloads.set(try Self.testPNGData(width: 16, height: 16), for: Self.pictureURL.absoluteString)
        clock.advance(by: ProfileImageLoader.defaultFailureRetryInterval + 1)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(downloads.urls.count == 2)
    }

    @Test func bytesThatAreNotAnImageDrawInitials() async {
        let downloads = Downloads([Self.pictureURL.absoluteString: Data("<html>".utf8)])
        let loader = Self.loader(downloads)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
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
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)

        loader.clearCache()

        // The fetched picture's bytes are gone, so another size has to ask MDK again; the primed
        // one is gone outright, and its URL now goes to MDK, which does not have it.
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 56) != nil)
        #expect(downloads.urls == [Self.pictureURL.absoluteString, Self.pictureURL.absoluteString])
        #expect(await loader.image(for: primedURL, profileAccountIdHex: Self.profileId, maxPixelSize: 56) == nil)
    }

    @Test func installingARuntimeRoutesFetchesToItsDownloadProfileImage() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.profileImageBytesByURL[Self.pictureURL.absoluteString] = try Self.testPNGData(width: 20, height: 20)
        let loader = Self.loader(nil)

        loader.install(runtime: runtime, accountRef: Self.accountRef)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(runtime.downloadedProfileImageRequests == [Self.pictureURL.absoluteString])
        #expect(runtime.downloadedProfileImageCalls.first?.accountRef == Self.accountRef)
        #expect(runtime.downloadedProfileImageCalls.first?.profileAccountIdHex == Self.profileId)

        loader.install(runtime: nil)
        #expect(
            await loader.image(
                for: URL(string: "https://images.example.com/bob.png")!,
                profileAccountIdHex: Self.profileId,
                maxPixelSize: 32
            ) == nil
        )
        #expect(runtime.downloadedProfileImageRequests == [Self.pictureURL.absoluteString])
    }

    /// Priming fresh bytes for a URL that was already decoded must evict the stale decoded bitmap
    /// so views draw the newly primed image instead of returning the old entry from `decoder`.
    @Test func primeReplacesPreviouslyDecodedImageAtSameURL() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let downloads = Downloads([Self.pictureURL.absoluteString: landscape])
        let loader = Self.loader(downloads)

        let first = try #require(
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        )
        #expect(first.nsImage.size.width > first.nsImage.size.height)

        loader.prime(url: Self.pictureURL, data: portrait)
        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)

        let second = try #require(
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        )
        #expect(second.nsImage.size.height > second.nsImage.size.width)
        #expect(downloads.urls.count == 1)
    }

    /// `clearCache()` must also drop decoded profile pictures from `decoder` without touching
    /// unrelated local attachment decodes.
    @Test func clearCacheDropsDecodedProfilePicturesOnly() async throws {
        let png = try Self.testPNGData(width: 64, height: 48)
        let decoder = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let loader = ProfileImageLoader(decoder: decoder, accountRef: Self.accountRef, download: downloads.download)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(await decoder.image(for: png, cacheKey: "attachment-1", maxPixelSize: 32) != nil)

        loader.clearCache()

        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(decoder.decodedImage(forLocalImageID: "attachment-1", maxPixelSize: 32) != nil)
    }

    /// A privacy wipe (`clearCache()`) racing between a completed download and the host decode
    /// must disown the pre-wipe bytes instead of writing them into `decoder` or returning them.
    @Test func clearCacheBetweenFetchAndDecodeLeavesCachesEmpty() async throws {
        let png = try Self.testPNGData(width: 64, height: 48)
        let decoder = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let loader = ProfileImageLoader(
            decoder: decoder,
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: { await gate.pauseOnce() }
        )

        let loadTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()

        loader.clearCache()
        decoder.clearCache()
        gate.releaseAll()

        #expect(await loadTask.value == nil)
        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        // Confirm sourceCache stayed empty too: a fresh load after releasing must fetch again.
        loader.install(download: nil)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 56) == nil)
    }

    /// Priming fresh bytes while a download is still in flight for the same URL must let the
    /// waiting view request recover with the newly primed image without making another network call.
    @Test func primeDuringInFlightDownloadRecoversWithPrimedImageWithoutRefetching() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let fetchCount = LockedCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: { _, _, _, _ in
                fetchCount.increment()
                await gate.pauseOnce()
                return landscape
            }
        )

        let loadTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()

        loader.prime(url: Self.pictureURL, data: portrait)
        gate.releaseAll()

        let loaded = try #require(await loadTask.value)
        #expect(loaded.nsImage.size.height > loaded.nsImage.size.width)
        #expect(fetchCount.value == 1)
    }

    /// Priming new bytes between an earlier fetch and its decode must recover in place and return
    /// the newly primed image instead of leaving `ProfilePictureImage` stuck on initials.
    @Test func primeBetweenFetchAndDecodeRecoversWithPrimedImageWithoutRefetching() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let downloads = Downloads([Self.pictureURL.absoluteString: landscape])
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: { await gate.pauseOnce() }
        )

        let loadTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()

        loader.prime(url: Self.pictureURL, data: portrait)
        gate.releaseAll()

        let recovered = try #require(await loadTask.value)
        #expect(recovered.nsImage.size.height > recovered.nsImage.size.width)
        #expect(downloads.urls.count == 1)
        let cached = try #require(
            loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        )
        #expect(cached.nsImage.size.height > cached.nsImage.size.width)
    }

    /// A mounted `ProfilePictureImage` whose in-flight load is superseded by `prime(url:data:)`
    /// recovers and renders the primed image in place without recreating the view.
    @MainActor
    @Test func profilePictureImageDisplaysPrimedPictureWithoutRecreatingView() async throws {
        let initial = try Self.testPNGData(width: 40, height: 40)
        let primed = try Self.testPNGData(width: 40, height: 40)
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let fetchCount = LockedCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: { _, _, _, _ in
                fetchCount.increment()
                await gate.pauseOnce()
                return initial
            }
        )

        let host = HostedViewWindow(
            ProfilePictureImage(
                url: Self.pictureURL,
                profileAccountIdHex: Self.profileId,
                maxPixelSize: 40,
                loader: loader
            ) { image in
                image.resizable().frame(width: 40, height: 40)
            } placeholder: {
                Text(verbatim: "INIT")
            }
            .frame(width: 120, height: 60),
            size: CGSize(width: 120, height: 60)
        )
        defer { host.close() }

        try await gate.waitUntilPaused()
        loader.prime(url: Self.pictureURL, data: primed)
        gate.releaseAll()

        let rendered = await host.settleDrawing { drawing in
            !DrawnText.contains("INIT", in: drawing)
        }
        #expect(rendered != nil, "ProfilePictureImage should replace its placeholder with the primed image")
        #expect(fetchCount.value == 1)
    }

    /// Repeated priming while a request is recovering converges on the latest primed bytes without
    /// issuing extra network fetches.
    @Test func repeatedPrimingBeforeDecodeRecoversWithLatestPrimedImage() async throws {
        let initial = try Self.testPNGData(width: 64, height: 32)
        let intermediate = try Self.testPNGData(width: 48, height: 48)
        let finalPortrait = try Self.testPNGData(width: 24, height: 64)
        let downloads = Downloads([Self.pictureURL.absoluteString: initial])
        let firstGate = BoundedTestGate()
        let secondGate = BoundedTestGate()
        defer {
            firstGate.releaseAll()
            secondGate.releaseAll()
        }
        let decodeAttempts = LockedCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: {
                switch decodeAttempts.increment() {
                case 1: await firstGate.pauseOnce()
                case 2: await secondGate.pauseOnce()
                default: break
                }
            }
        )

        let loadTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await firstGate.waitUntilPaused()
        loader.prime(url: Self.pictureURL, data: intermediate)
        firstGate.releaseAll()

        try await secondGate.waitUntilPaused()
        loader.prime(url: Self.pictureURL, data: finalPortrait)
        secondGate.releaseAll()

        let loaded = try #require(await loadTask.value)
        #expect(loaded.nsImage.size.height > loaded.nsImage.size.width)
        #expect(downloads.urls.count == 1)
    }

    /// Repeated priming beyond `maxPrimeRetries` terminates cleanly instead of looping forever.
    @Test func repeatedPrimingBeyondRetryLimitReturnsNilWithoutLooping() async throws {
        let png = try Self.testPNGData(width: 48, height: 48)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let loaderBox = LockedBox<ProfileImageLoader>()
        let attempts = LockedCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: {
                attempts.increment()
                loaderBox.value?.prime(url: Self.pictureURL, data: png)
            }
        )
        loaderBox.value = loader

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(attempts.value == ProfileImageLoader.maxPrimeRetries + 1)
        #expect(downloads.urls.count == 1)
    }

    /// A privacy wipe (`clearCache()`) invalidates the epoch permanently: even if the URL was
    /// primed before and after the wipe, an in-flight pre-wipe load must never retry into the new epoch.
    @Test func primeFollowedByClearCacheDoesNotRetryIntoNewEpoch() async throws {
        let initial = try Self.testPNGData(width: 64, height: 32)
        let preWipePrimed = try Self.testPNGData(width: 32, height: 64)
        let postWipePrimed = try Self.testPNGData(width: 48, height: 48)
        let downloads = Downloads([Self.pictureURL.absoluteString: initial])
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: { await gate.pauseOnce() }
        )

        let preWipeTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()

        loader.prime(url: Self.pictureURL, data: preWipePrimed)
        loader.clearCache()
        loader.prime(url: Self.pictureURL, data: postWipePrimed)
        gate.releaseAll()

        #expect(await preWipeTask.value == nil)
        let postWipe = try #require(
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        )
        #expect(postWipe.nsImage.size.width == postWipe.nsImage.size.height)
        #expect(downloads.urls.count == 1)
    }

    /// Concurrent views awaiting the same download all recover with the newly primed image without
    /// issuing duplicate fetches.
    @Test func concurrentWaitersBothRecoverWhenSupersededByPrime() async throws {
        let landscape = try Self.testPNGData(width: 64, height: 32)
        let portrait = try Self.testPNGData(width: 32, height: 64)
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let fetchCount = LockedCounter()
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: { _, _, _, _ in
                fetchCount.increment()
                await gate.pauseOnce()
                return landscape
            }
        )

        let firstTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()
        let secondTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        await Task.yield()

        loader.prime(url: Self.pictureURL, data: portrait)
        gate.releaseAll()

        let first = try #require(await firstTask.value)
        let second = try #require(await secondTask.value)
        #expect(first.nsImage.size.height > first.nsImage.size.width)
        #expect(second.nsImage.size.height > second.nsImage.size.width)
        #expect(fetchCount.value == 1)
    }

    /// Cancelling a caller before decode must return `nil` without marking the URL failed.
    @Test func cancellingWaiterBeforeDecodeDoesNotRecordFailureCooldown() async throws {
        let png = try Self.testPNGData(width: 64, height: 48)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let gate = BoundedTestGate()
        defer { gate.releaseAll() }
        let loader = ProfileImageLoader(
            decoder: RemoteImageLoader(transport: RemoteMediaFakeHarness().transport),
            accountRef: Self.accountRef,
            download: downloads.download,
            beforeDecode: { await gate.pauseOnce() }
        )

        let cancelledTask = Task {
            await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32)
        }
        try await gate.waitUntilPaused()
        cancelledTask.cancel()
        gate.releaseAll()

        #expect(await cancelledTask.value == nil)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
    }

    /// Issue #1321: when MDK refuses a profile image with `HeldForBlockedAccount`, the loader
    /// returns `nil` without recording the 5-minute failure cooldown, so unblocking recovers immediately.
    @Test func heldForBlockedAccountDoesNotRecordFailureCooldown() async throws {
        let png = try Self.testPNGData(width: 32, height: 32)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        downloads.setBlocked(Self.profileId, blocked: true)
        let clock = Clock()
        let loader = Self.loader(downloads, clock: clock)

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(downloads.urls.count == 1)

        // Unblock immediately without advancing the clock: must fetch right away.
        downloads.setBlocked(Self.profileId, blocked: false)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(downloads.urls.count == 2)
    }

    /// Switching accounts isolates cached profile images so an account that blocks a peer never
    /// receives a bitmap cached under another account that did not block them.
    @Test func switchingAccountRefIsolatesCachedProfileImages() async throws {
        let png = try Self.testPNGData(width: 32, height: 32)
        let downloads = Downloads([Self.pictureURL.absoluteString: png])
        let loader = Self.loader(downloads, accountRef: "account-a")

        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)

        downloads.setBlocked(Self.profileId, blocked: true)
        loader.install(download: downloads.download, accountRef: "account-b")

        #expect(loader.decodedImage(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
        #expect(downloads.recordedCalls.last?.accountRef == "account-b")

        // Primed pictures are also cleared when switching accounts.
        loader.prime(url: Self.pictureURL, data: png)
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) != nil)
        loader.install(download: downloads.download, accountRef: "account-c")
        #expect(await loader.image(for: Self.pictureURL, profileAccountIdHex: Self.profileId, maxPixelSize: 32) == nil)
    }
}

private nonisolated final class BoundedTestGate: @unchecked Sendable {
    private struct TimeoutError: Error {}

    private let lock = NSLock()
    private var paused = false
    private var released = false
    private var enteredContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var releaseContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    func pauseOnce() async {
        let shouldPause: Bool = lock.withLock {
            if paused || released { return false }
            paused = true
            let waiters = Array(enteredContinuations.values)
            enteredContinuations.removeAll()
            waiters.forEach { $0.resume() }
            return true
        }
        guard shouldPause else { return }

        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeImmediately: Bool = lock.withLock {
                    if released || Task.isCancelled { return true }
                    releaseContinuations[id] = continuation
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        } onCancel: {
            let continuation = lock.withLock { releaseContinuations.removeValue(forKey: id) }
            continuation?.resume()
        }
    }

    func waitUntilPaused(timeout: Duration = .seconds(5)) async throws {
        let alreadyPaused = lock.withLock { paused }
        if alreadyPaused { return }

        let id = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let resumeNow = self.lock.withLock {
                            if self.paused || self.released || Task.isCancelled { return true }
                            self.enteredContinuations[id] = continuation
                            return false
                        }
                        if resumeNow {
                            continuation.resume()
                        }
                    }
                } onCancel: {
                    let continuation = self.lock.withLock { self.enteredContinuations.removeValue(forKey: id) }
                    continuation?.resume()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TimeoutError()
            }
            try await group.next()
            group.cancelAll()
        }
    }

    func releaseAll() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let all = Array(releaseContinuations.values) + Array(enteredContinuations.values)
            releaseContinuations.removeAll()
            enteredContinuations.removeAll()
            return all
        }
        waiters.forEach { $0.resume() }
    }
}

private nonisolated final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private nonisolated final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?

    var value: T? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

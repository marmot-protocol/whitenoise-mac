import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// The line attachments wait in for their download.
@MainActor
struct MediaAttachmentDownloadsTests {
    private let gone = key("gone")
    private let shown = key("shown")

    /// Scrolling through a chat used to queue every photo passed on the way, ahead of the ones on screen.
    @Test func aFileNobodyWaitsForAnyMoreLeavesTheLine() async throws {
        let line = DownloadLine(slots: 1)
        let running = line.request(Self.key("running"), held: true)
        #expect(await waitFor { line.fetched == ["running"] })
        let scrolledAway = line.request(gone)
        let onScreen = line.request(shown)
        #expect(await waitFor { line.isWaiting(gone) && line.isWaiting(shown) })

        scrolledAway.cancel()
        #expect(await waitFor { !line.isWaiting(gone) })
        line.finish("running")

        await #expect(throws: CancellationError.self) { try await scrolledAway.value }
        #expect(try await onScreen.value == "shown")
        _ = try await running.value
        #expect(line.fetched == ["running", "shown"])
    }

    /// Save, or another tile with the same photo, still wants it when the first tile scrolls away.
    @Test func aFileSomebodyElseStillWantsKeepsItsPlaceAndIsFetchedOnce() async throws {
        let line = DownloadLine(slots: 1)
        let running = line.request(Self.key("running"), held: true)
        #expect(await waitFor { line.fetched == ["running"] })
        let tile = line.request(shown)
        #expect(await waitFor { line.isWaiting(shown) })
        let save = line.request(shown)
        await line.settle()

        tile.cancel()
        await line.settle()
        #expect(line.isWaiting(shown))
        line.finish("running")

        #expect(try await save.value == "shown")
        _ = try await running.value
        #expect(line.fetched == ["running", "shown"])
    }

    /// MDK can't stop a transfer, so its slot stays taken and its file is kept for the next time.
    @Test func aDownloadThatHasStartedRunsToTheEnd() async throws {
        let line = DownloadLine(slots: 1)
        let started = line.request(gone, held: true)
        #expect(await waitFor { line.fetched == ["gone"] })
        let next = line.request(shown)
        #expect(await waitFor { line.isWaiting(shown) })

        started.cancel()
        await line.settle()
        #expect(line.fetched == ["gone"])
        let returned = line.request(gone)
        await line.settle()
        line.finish("gone")

        #expect(try await returned.value == "gone")
        #expect(try await next.value == "shown")
        #expect(line.fetched == ["gone", "shown"])
        #expect(await waitFor { line.stored == ["gone", "shown"] })
    }

    /// A file already downloaded but still being stored is not in the cache yet.
    @Test func aFileBeingStoredIsNotDownloadedAgain() async throws {
        let line = DownloadLine(slots: 1)
        line.holdsStores = true
        #expect(try await line.request(shown).value == "shown")
        #expect(await waitFor { line.stored == ["shown"] })

        #expect(try await line.request(shown).value == "shown")
        #expect(line.fetched == ["shown"])
        line.releaseStores()
        #expect(await waitFor { !line.isWaiting(shown) })
    }

    @Test func aCancelledDownloadIsNotStored() async throws {
        let line = DownloadLine(slots: 1)
        let expired = line.request(gone, held: true)
        #expect(await waitFor { line.fetched == ["gone"] })
        let other = line.request(shown)
        #expect(await waitFor { line.isWaiting(shown) })

        #expect(line.downloads.cancel { $0 == gone } == [gone])
        line.finish("gone")
        _ = try? await expired.value

        #expect(try await other.value == "shown")
        #expect(await waitFor { line.stored == ["shown"] })
    }

    /// The tile and Save share a download. Whoever heard first that it failed and tried again at once
    /// got the same failure, because the failed download was still in the line.
    @Test func aFailedDownloadCanBeRetriedAtOnce() async throws {
        let line = DownloadLine(slots: 1)
        line.failing = ["shown"]
        @MainActor func fileOnSecondTry() async throws -> String {
            do {
                return try await line.file(shown, held: true)
            } catch FakeMarmotRuntimeError.unused {
                line.failing = []
                return try await line.file(shown, held: true)
            }
        }
        let tile = Task { try await fileOnSecondTry() }
        #expect(await waitFor { line.fetched == ["shown"] })
        let save = Task { try await fileOnSecondTry() }
        #expect(await waitFor { line.requestCount == 2 })
        line.finish("shown")
        #expect(await waitFor { line.requestCount == 4 && line.fetched == ["shown", "shown"] })
        line.finish("shown")

        #expect(try await tile.value == "shown")
        #expect(try await save.value == "shown")
        #expect(line.fetched == ["shown", "shown"])
    }

    fileprivate static func key(_ name: String) -> MessageMediaDiskCacheKey {
        MessageMediaDiskCacheKey(
            accountId: "account", groupIdHex: "group",
            reference: mediaAttachmentReference(
                mediaType: "image/png", fileName: name, ciphertextSha256: name, plaintextSha256: name))
    }
}

/// `MediaAttachmentDownloads` over downloads that finish when the test says so. A file is named by
/// its key's digest.
@MainActor
private final class DownloadLine {
    let downloads: MediaAttachmentDownloads
    private(set) var requestCount = 0
    private(set) var fetched: [String] = []
    private(set) var stored: [String] = []
    var failing: Set<String> = []
    var holdsStores = false
    private var fetches: [String: CheckedContinuation<Void, Never>] = [:]
    private var stores: [CheckedContinuation<Void, Never>] = []

    init(slots: Int) {
        downloads = MediaAttachmentDownloads(limiter: MediaAttachmentDownloadLimiter(maxConcurrent: slots))
    }

    /// Asks for a file and returns its name once it is there. `held` leaves its download running
    /// until `finish`.
    func file(_ key: MessageMediaDiskCacheKey, held: Bool = false) async throws -> String {
        requestCount += 1
        let name = key.plaintextSha256
        return try await downloads.file(
            for: key,
            fetch: { try await self.fetch(name, held: held) },
            store: { _ in await self.store(name) }
        ).fileName
    }

    func request(_ key: MessageMediaDiskCacheKey, held: Bool = false) -> Task<String, Error> {
        Task { try await file(key, held: held) }
    }

    func finish(_ name: String) {
        fetches.removeValue(forKey: name)?.resume()
    }

    func releaseStores() {
        holdsStores = false
        stores.forEach { $0.resume() }
        stores = []
    }

    /// Whether the file is on its way: waiting, downloading or being stored.
    func isWaiting(_ key: MessageMediaDiskCacheKey) -> Bool {
        downloads.contains(key)
    }

    /// Lets requests and cancellations that are already under way take effect.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    private func fetch(_ name: String, held: Bool) async throws -> MessageMediaDownload {
        fetched.append(name)
        if held { await withCheckedContinuation { fetches[name] = $0 } }
        if failing.contains(name) { throw FakeMarmotRuntimeError.unused }
        return MessageMediaDownload(data: Data(name.utf8), fileName: name, mediaType: "image/png", sizeBytes: 1)
    }

    private func store(_ name: String) async {
        stored.append(name)
        if holdsStores { await withCheckedContinuation { stores.append($0) } }
    }
}

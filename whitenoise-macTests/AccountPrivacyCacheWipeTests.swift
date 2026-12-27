//
//  AccountPrivacyCacheWipeTests.swift
//  whitenoise-macTests
//
//  Verifies that signing out, remotely unlinking, or removing an account evicts departing-account
//  private media caches (global decoded/profile image caches, GIF playback cache, and
//  account-scoped encrypted link-preview caches) while preserving unrelated active accounts and
//  allowing active-account image loads to survive or recover cleanly.
//

import AppKit
import CryptoKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized)
@MainActor
struct AccountPrivacyCacheWipeTests: WorkspaceTestSupport {
    private static func testPNGData(
        width: Int = 16,
        height: Int = 16,
        color: NSColor = DrawnPixels.fixtureColor
    ) throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private static func makeDiskCache(root: URL) -> LinkPreviewDiskCache {
        LinkPreviewDiskCache(
            directoryResolver: { root },
            keyProvider: { SymmetricKey(data: Data(repeating: 0x42, count: 32)) },
            keyDeleter: {},
            timestampProvider: { 1_750_000_000 }
        )
    }

    private nonisolated static func htmlResponse(_ url: URL) -> URLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        )!
    }

    private struct GlobalCacheProbe {
        let remoteCacheKey: String
        let profileAvatarURL: URL
        let gifURL: URL
    }

    private static func seedGlobalCaches(tag: String) async throws -> GlobalCacheProbe {
        RemoteImageCaches.clearAll()
        GiphyPlaybackCache.shared.removeAll()

        let pngData = try testPNGData()
        let remoteCacheKey = "privacy-wipe-\(tag)-remote"
        let decoded = try #require(
            await RemoteImageLoader.shared.image(
                for: pngData,
                cacheKey: remoteCacheKey,
                maxPixelSize: 32
            )
        )
        let cachedRemote = try #require(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: remoteCacheKey,
                maxPixelSize: 32
            )
        )
        #expect(cachedRemote.nsImage === decoded.nsImage)

        let profileAvatarURL = try #require(URL(string: "https://example.com/\(tag)-avatar.png"))
        ProfileImageLoader.shared.prime(url: profileAvatarURL, data: pngData)
        _ = try #require(await ProfileImageLoader.shared.image(for: profileAvatarURL, maxPixelSize: 32))
        #expect(ProfileImageLoader.shared.decodedImage(for: profileAvatarURL, maxPixelSize: 32) != nil)

        let gifURL = try #require(URL(string: "https://media1.giphy.com/media/\(tag)/giphy.gif"))
        GiphyPlaybackCache.shared.markUnsupported(gifURL)
        #expect(GiphyPlaybackCache.shared.isUnsupported(gifURL))

        return GlobalCacheProbe(
            remoteCacheKey: remoteCacheKey,
            profileAvatarURL: profileAvatarURL,
            gifURL: gifURL
        )
    }

    private static func clearGlobalCaches() {
        RemoteImageCaches.clearAll()
        GiphyPlaybackCache.shared.removeAll()
    }

    private static func assertGlobalCachesCleared(_ probe: GlobalCacheProbe) async {
        #expect(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: probe.remoteCacheKey,
                maxPixelSize: 32
            ) == nil
        )
        #expect(ProfileImageLoader.shared.decodedImage(for: probe.profileAvatarURL, maxPixelSize: 32) == nil)
        #expect(!GiphyPlaybackCache.shared.isUnsupported(probe.gifURL))
    }

    private static func twoAccounts() -> (AccountSummaryFfi, AccountSummaryFfi) {
        let primary = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        return (primary, secondary)
    }

    private static func waitUntil(
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    // MARK: - Sign-Out, Remote Unlink & Removal Eviction + Unrelated Account Preservation

    @Test func signingOutBackgroundAccountClearsGlobalCachesAndPurgesOnlyDepartingLinkPreviews() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let activeGroup = messageGroup()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            runtime.installGroups([activeGroup])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()
            let activeChat = try #require(state.activeChats.first { $0.id == activeGroup.groupIdHex })
            state.selectChat(activeChat)

            let probe = try await Self.seedGlobalCaches(tag: "signout-background")
            defer { Self.clearGlobalCaches() }

            let primaryURL = try #require(URL(string: "http://127.0.0.1/signout-primary-preserved"))
            let secondaryURL = try #require(URL(string: "http://127.0.0.1/signout-secondary-purged"))
            _ = await LinkPreviewLoader.shared.metadata(for: primaryURL, accountIdHex: primary.accountIdHex)
            _ = await LinkPreviewLoader.shared.metadata(for: secondaryURL, accountIdHex: secondary.accountIdHex)
            defer { LinkPreviewLoader.shared.clearCache() }
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil
            )

            let backup = try #require(state.accounts.first { $0.id == secondary.label })
            await state.signOutAccount(backup)

            #expect(runtime.signedOutAccountRefs == [secondary.label])
            #expect(state.activeAccountId == primary.label)
            #expect(state.selectedChat?.id == activeGroup.groupIdHex)
            #expect(state.accounts.first { $0.id == secondary.label }?.signedOut == true)
            await Self.assertGlobalCachesCleared(probe)
            // Account-scoped link previews: departing account purged, active account preserved.
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) == nil
            )
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
        }
    }

    @Test func remotelyUnlinkingBackgroundAccountClearsGlobalCachesAndPurgesOnlyDepartingDiskAndMemoryPreviews()
        async throws
    {
        try await withIsolatedSharedMediaCaches {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("account-wipe-unlink-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let (primary, secondary) = Self.twoAccounts()
            let activeGroup = messageGroup()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            runtime.installGroups([activeGroup])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()
            let activeChat = try #require(state.activeChats.first { $0.id == activeGroup.groupIdHex })
            state.selectChat(activeChat)

            let probe = try await Self.seedGlobalCaches(tag: "unlink-background")
            defer { Self.clearGlobalCaches() }

            let diskCache = Self.makeDiskCache(root: root)
            let primaryPage = try #require(URL(string: "https://example.com/primary-article"))
            let secondaryPage = try #require(URL(string: "https://example.com/secondary-secret"))
            let previewLoader = LinkPreviewLoader(
                fetch: { request in
                    let title = request.url == primaryPage ? "Primary Title" : "Secondary Secret"
                    return (Data("<head><title>\(title)</title></head>".utf8), Self.htmlResponse(request.url!))
                },
                imageFetch: { _ in nil },
                diskCache: diskCache
            )
            #expect(
                await previewLoader.metadata(for: primaryPage, accountIdHex: primary.accountIdHex)?.title
                    == "Primary Title"
            )
            #expect(
                await previewLoader.metadata(for: secondaryPage, accountIdHex: secondary.accountIdHex)?.title
                    == "Secondary Secret"
            )

            runtime.unlinkFromAnotherDevice(accountRef: secondary.label)
            await AccountExit.leaveSignedOutAccount(
                accountIdHex: secondary.accountIdHex,
                in: state,
                linkPreviewLoader: previewLoader
            )

            #expect(state.activeAccountId == primary.label)
            #expect(state.selectedChat?.id == activeGroup.groupIdHex)
            #expect(state.accounts.first { $0.id == secondary.label }?.unlinked == true)
            await Self.assertGlobalCachesCleared(probe)
            #expect(previewLoader.cachedMetadata(for: secondaryPage, accountIdHex: secondary.accountIdHex) == nil)
            #expect(
                await diskCache.cachedPagePreview(for: secondaryPage, accountIdHex: secondary.accountIdHex) == .miss)
            #expect(
                try #require(previewLoader.cachedMetadata(for: primaryPage, accountIdHex: primary.accountIdHex))?.title
                    == "Primary Title"
            )
            #expect(
                await diskCache.cachedPagePreview(for: primaryPage, accountIdHex: primary.accountIdHex)
                    == .preview(title: "Primary Title", imageData: nil)
            )
        }
    }

    @Test func signingOutActiveAccountClearsGIFAndGlobalImageCachesAndAccountLinkPreviews() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()

            let probe = try await Self.seedGlobalCaches(tag: "signout-active")
            defer { Self.clearGlobalCaches() }

            let primaryURL = try #require(URL(string: "http://127.0.0.1/signout-active-primary"))
            let secondaryURL = try #require(URL(string: "http://127.0.0.1/signout-active-secondary"))
            _ = await LinkPreviewLoader.shared.metadata(for: primaryURL, accountIdHex: primary.accountIdHex)
            _ = await LinkPreviewLoader.shared.metadata(for: secondaryURL, accountIdHex: secondary.accountIdHex)
            defer { LinkPreviewLoader.shared.clearCache() }

            let active = try #require(state.accounts.first { $0.id == primary.label })
            await state.signOutAccount(active)

            #expect(runtime.signedOutAccountRefs == [primary.label])
            #expect(state.activeAccountId == secondary.label)
            await Self.assertGlobalCachesCleared(probe)
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) == nil)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil
            )
        }
    }

    @Test func switchingActiveAccountDuringSignOutPreservesNewActiveSessionWhileEvictingCaches() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let signOutGate = AsyncFfiGate()
            signOutGate.isEnabled = true
            defer { signOutGate.release() }
            runtime.onSignOutAccountMidFlight = { _ in
                await signOutGate.passIfArmed()
            }

            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()
            let primaryAccount = try #require(state.accounts.first { $0.id == primary.label })
            let secondaryAccount = try #require(state.accounts.first { $0.id == secondary.label })

            let probe = try await Self.seedGlobalCaches(tag: "switch-during-signout")
            defer { Self.clearGlobalCaches() }

            let primaryURL = try #require(URL(string: "http://127.0.0.1/switch-race-primary"))
            let secondaryURL = try #require(URL(string: "http://127.0.0.1/switch-race-secondary"))
            _ = await LinkPreviewLoader.shared.metadata(for: primaryURL, accountIdHex: primary.accountIdHex)
            _ = await LinkPreviewLoader.shared.metadata(for: secondaryURL, accountIdHex: secondary.accountIdHex)
            defer { LinkPreviewLoader.shared.clearCache() }

            let signOutTask = Task { await state.signOutAccount(primaryAccount) }
            await signOutGate.waitUntilReached()

            // User switches to the secondary account while primary's sign-out is mid-flight.
            state.switchActiveAccount(secondaryAccount, finalSelection: nil)
            #expect(state.activeAccountId == secondary.label)

            signOutGate.release()
            await signOutTask.value

            #expect(state.activeAccountId == secondary.label)
            #expect(state.accounts.first { $0.id == primary.label }?.signedOut == true)
            await Self.assertGlobalCachesCleared(probe)
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) == nil)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil
            )
        }
    }

    @Test func removingBackgroundAccountPurgesOnlyDepartingLinkPreviewsWhileClearingGlobalCaches() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()

            let probe = try await Self.seedGlobalCaches(tag: "remove-background")
            defer { Self.clearGlobalCaches() }

            let primaryURL = try #require(URL(string: "http://127.0.0.1/remove-primary-preserved"))
            let secondaryURL = try #require(URL(string: "http://127.0.0.1/remove-secondary-purged"))
            _ = await LinkPreviewLoader.shared.metadata(for: primaryURL, accountIdHex: primary.accountIdHex)
            _ = await LinkPreviewLoader.shared.metadata(for: secondaryURL, accountIdHex: secondary.accountIdHex)
            defer { LinkPreviewLoader.shared.clearCache() }

            let backup = try #require(state.accounts.first { $0.id == secondary.label })
            await state.removeAccount(backup)

            #expect(state.activeAccountId == primary.label)
            await Self.assertGlobalCachesCleared(probe)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) == nil
            )
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
        }
    }

    @Test func concurrentProcessWideCacheWipesDoNotInterfereWithIsolatedCacheWipeVerification() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()

            let probe = try await Self.seedGlobalCaches(tag: "concurrent-isolation")
            defer { Self.clearGlobalCaches() }

            let primaryURL = try #require(URL(string: "http://127.0.0.1/concurrent-primary-preserved"))
            let secondaryURL = try #require(URL(string: "http://127.0.0.1/concurrent-secondary-purged"))
            _ = await LinkPreviewLoader.shared.metadata(for: primaryURL, accountIdHex: primary.accountIdHex)
            _ = await LinkPreviewLoader.shared.metadata(for: secondaryURL, accountIdHex: secondary.accountIdHex)
            defer { LinkPreviewLoader.shared.clearCache() }

            // Simulate another suite running in parallel clearing the process-wide default caches
            // (as `clearMediaCache` and `AccountExit.finishSigningOut` in `LinkPreviewTests` do).
            await Task.detached {
                RemoteImageLoader.shared.clearLocalCache()
                RemoteImageCaches.clearAll()
                await MainActor.run {
                    GiphyPlaybackCache.shared.removeAll()
                    LinkPreviewLoader.shared.clearCache()
                }
            }.value

            // Seeded entries in this test's task-local caches must still be warm right before sign-out.
            #expect(
                await RemoteImageLoader.shared.image(
                    for: Data([0x00]),
                    cacheKey: probe.remoteCacheKey,
                    maxPixelSize: 32
                ) != nil
            )
            #expect(ProfileImageLoader.shared.decodedImage(for: probe.profileAvatarURL, maxPixelSize: 32) != nil)
            #expect(GiphyPlaybackCache.shared.isUnsupported(probe.gifURL))
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil
            )

            let backup = try #require(state.accounts.first { $0.id == secondary.label })
            await state.signOutAccount(backup)

            await Self.assertGlobalCachesCleared(probe)
            #expect(
                LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) == nil
            )
            #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
        }
    }

    // MARK: - Active Account Image Load Survival & Recovery (Codex P2 r4994910008)

    @Test func remoteUnlinkDuringActiveLinkPreviewImageLoadDoesNotFailActiveCard() async throws {
        try await withIsolatedSharedMediaCaches {
            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()

            let pngBytes = try Self.testPNGData(width: 64, height: 32, color: DrawnPixels.fixtureColor)
            let imageResponse = FakeHTTP.response(headers: [("Content-Type", "image/png")], body: pngBytes)
            let harness = RemoteMediaFakeHarness()
            harness.network.respond { _, _ in .held }

            let remoteLoader = RemoteImageLoader(transport: harness.transport)
            let pageURL = try #require(URL(string: "https://news.example.com/active-story"))
            let imageURL = try #require(URL(string: "https://cdn.example.com/active-story-cover.png"))
            let html = Data(
                """
                <html><head>
                <meta property="og:title" content="Active Story">
                <meta property="og:image" content="\(imageURL.absoluteString)">
                </head></html>
                """.utf8)
            let previewLoader = LinkPreviewLoader(
                fetch: { request in (html, Self.htmlResponse(request.url!)) },
                imageFetch: { url in await remoteLoader.fetchImageData(for: url) }
            )

            let visibility = TranscriptCellVisibility()
            visibility.isVisible = true
            let card = LinkPreviewCard(
                url: pageURL,
                accountIdHex: primary.accountIdHex,
                loader: previewLoader
            )
            .environment(\.transcriptCellVisibility, visibility)
            .frame(width: 320, height: 260, alignment: .top)
            .padding(8)
            let host = HostedViewWindow(card, size: CGSize(width: 360, height: 280))
            defer { host.close() }

            // Wait until the active card's image fetch is in flight on the transport.
            let started = await Self.waitUntil {
                harness.network.connections.first?.hasPendingReceive == true
            }
            try #require(started)

            // Background account is remotely unlinked, triggering both account-scoped preview purge
            // for the departing account and a global remote image cache wipe.
            runtime.unlinkFromAnotherDevice(accountRef: secondary.label)
            await AccountExit.leaveSignedOutAccount(
                accountIdHex: secondary.accountIdHex,
                in: state,
                linkPreviewLoader: previewLoader
            )
            remoteLoader.clearCache()

            // Complete the active account's held image response: the card must draw the preview image
            // rather than getting stuck with `imageFailed = true`.
            try #require(harness.network.connections.first).deliver(imageResponse)
            let drewImage = await host.settleDrawing { rep in
                DrawnPixels.fixturePixels(in: rep) > 0
            }
            #expect(drewImage != nil)
            #expect(previewLoader.cachedImage(forPageURL: pageURL, accountIdHex: primary.accountIdHex) != nil)
        }
    }

    @Test func backgroundSignOutDuringActiveProfileImageLoadRecoversWithoutStayingStuckOnPlaceholder() async throws {
        let pngBytes = try Self.testPNGData(width: 48, height: 48, color: DrawnPixels.fixtureColor)
        let avatarURL = try #require(URL(string: "https://example.com/active-peer-avatar.png"))
        let firstDownloadGate = AsyncFfiGate()
        firstDownloadGate.isEnabled = true
        defer { firstDownloadGate.release() }

        let attemptCounter = LockedIntCounter()
        let decoder = RemoteImageLoader()
        let loader = ProfileImageLoader(
            decoder: decoder,
            download: { _, _, _, _ in
                let attempt = attemptCounter.increment()
                if attempt == 1 {
                    await firstDownloadGate.passIfArmed()
                }
                return pngBytes
            }
        )

        let view = ProfilePictureImage(
            url: avatarURL,
            profileAccountIdHex: String(repeating: "c", count: 64),
            accountRef: "Desktop Account",
            maxPixelSize: 48,
            loader: loader
        ) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.clear
        }
        .frame(width: 48, height: 48)

        let host = HostedViewWindow(view, size: CGSize(width: 80, height: 80))
        defer { host.close() }

        // Pause the active account's avatar download mid-flight.
        await firstDownloadGate.waitUntilReached()
        #expect(attemptCounter.value == 1)

        // Simulate background sign-out wiping the shared profile/remote image caches while the
        // active view remains mounted on screen.
        loader.clearCache()
        decoder.clearCache()
        firstDownloadGate.release()

        // Surviving active view must restart in the post-wipe epoch and render the avatar.
        let drewAvatar = await host.settleDrawing { rep in
            DrawnPixels.fixturePixels(in: rep) > 0
        }
        #expect(drewAvatar != nil)
        #expect(attemptCounter.value >= 2)
    }

    @Test func downsampledAsyncImageRecoversAfterBackgroundWipeWithoutReloadingAlreadyDisplayedImages() async throws {
        let pngBytes = try Self.testPNGData(width: 48, height: 48, color: DrawnPixels.fixtureColor)
        let imageResponse = FakeHTTP.response(headers: [("Content-Type", "image/png")], body: pngBytes)
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, index in
            index == 0 ? .held : .serving(imageResponse)
        }
        let remoteLoader = RemoteImageLoader(transport: harness.transport)
        let imageURL = try #require(URL(string: "https://cdn.example.com/group-search-result.png"))

        let view = DownsampledAsyncImage(
            url: imageURL,
            maxPixelSize: 48,
            loader: remoteLoader
        ) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.clear
        }
        .frame(width: 48, height: 48)

        let host = HostedViewWindow(view, size: CGSize(width: 80, height: 80))
        defer { host.close() }

        let firstStarted = await Self.waitUntil {
            harness.network.connections.first?.hasPendingReceive == true
        }
        try #require(firstStarted)

        // Wipe cancels the first in-flight load; surviving view must restart on connection #2.
        remoteLoader.clearCache()
        let drewImage = await host.settleDrawing { rep in
            DrawnPixels.fixturePixels(in: rep) > 0
        }
        #expect(drewImage != nil)
        let connectionsAfterRecovery = harness.network.connections.count
        #expect(connectionsAfterRecovery == 2)

        // A later wipe while the image is already displayed must not trigger a redundant refetch.
        remoteLoader.clearCache()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.network.connections.count == connectionsAfterRecovery)
    }

    @Test func departedAccountInFlightLinkPreviewCannotRepopulateCachesAfterPurge() async throws {
        try await withIsolatedSharedMediaCaches {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("account-wipe-stale-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let (primary, secondary) = Self.twoAccounts()
            let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
            let state = WorkspaceState(clientFactory: { runtime })
            await state.bootstrap()

            let pngBytes = try Self.testPNGData(width: 32, height: 16)
            let fetchGate = AsyncFfiGate()
            fetchGate.isEnabled = true
            defer { fetchGate.release() }

            let pageURL = try #require(URL(string: "https://private.example.com/departing-page"))
            let imageURL = try #require(URL(string: "https://cdn.example.com/departing-image.png"))
            let html = Data(
                """
                <html><head>
                <meta property="og:title" content="Departing Secret">
                <meta property="og:image" content="\(imageURL.absoluteString)">
                </head></html>
                """.utf8)
            let diskCache = Self.makeDiskCache(root: root)
            let previewLoader = LinkPreviewLoader(
                fetch: { request in (html, Self.htmlResponse(request.url!)) },
                imageFetch: { _ in
                    await fetchGate.passIfArmed()
                    return pngBytes
                },
                diskCache: diskCache
            )

            let meta = try #require(await previewLoader.metadata(for: pageURL, accountIdHex: secondary.accountIdHex))
            let inFlightImage = Task {
                await previewLoader.image(forPageURL: pageURL, metadata: meta, accountIdHex: secondary.accountIdHex)
            }
            await fetchGate.waitUntilReached()

            // Departing account is unlinked while its preview image download is still suspended.
            runtime.unlinkFromAnotherDevice(accountRef: secondary.label)
            await AccountExit.leaveSignedOutAccount(
                accountIdHex: secondary.accountIdHex,
                in: state,
                linkPreviewLoader: previewLoader
            )

            // Even once the suspended transport closure returns bytes, neither L1 nor L2 may retain them.
            fetchGate.release()
            let result = await inFlightImage.value
            #expect(result == nil)
            #expect(previewLoader.cachedMetadata(for: pageURL, accountIdHex: secondary.accountIdHex) == nil)
            #expect(previewLoader.cachedImage(forPageURL: pageURL, accountIdHex: secondary.accountIdHex) == nil)
            #expect(await diskCache.cachedPagePreview(for: pageURL, accountIdHex: secondary.accountIdHex) == .miss)
        }
    }
}

private nonisolated final class LockedIntCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

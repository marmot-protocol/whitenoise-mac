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
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil)

        let backup = try #require(state.accounts.first { $0.id == secondary.label })
        await state.signOutAccount(backup)

        #expect(runtime.signedOutAccountRefs == [secondary.label])
        #expect(state.activeAccountId == primary.label)
        #expect(state.selectedChat?.id == activeGroup.groupIdHex)
        #expect(state.accounts.first { $0.id == secondary.label }?.signedOut == true)
        await Self.assertGlobalCachesCleared(probe)
        // Account-scoped link previews: departing account purged, active account preserved.
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) == nil)
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
    }

    @Test func remotelyUnlinkingBackgroundAccountClearsGlobalCachesAndPurgesOnlyDepartingDiskAndMemoryPreviews()
        async throws
    {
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
            await previewLoader.metadata(for: primaryPage, accountIdHex: primary.accountIdHex)?.title == "Primary Title"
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
        #expect(await diskCache.cachedPagePreview(for: secondaryPage, accountIdHex: secondary.accountIdHex) == .miss)
        #expect(
            try #require(previewLoader.cachedMetadata(for: primaryPage, accountIdHex: primary.accountIdHex))?.title
                == "Primary Title"
        )
        #expect(
            await diskCache.cachedPagePreview(for: primaryPage, accountIdHex: primary.accountIdHex)
                == .preview(title: "Primary Title", imageData: nil)
        )
    }

    @Test func signingOutActiveAccountClearsGIFAndGlobalImageCachesAndAccountLinkPreviews() async throws {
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
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil)
    }

    @Test func switchingActiveAccountDuringSignOutPreservesNewActiveSessionWhileEvictingCaches() async throws {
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
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) != nil)
    }

    @Test func removingBackgroundAccountPurgesOnlyDepartingLinkPreviewsWhileClearingGlobalCaches() async throws {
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
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: secondaryURL, accountIdHex: secondary.accountIdHex) == nil)
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: primaryURL, accountIdHex: primary.accountIdHex) != nil)
    }


    @Test func departedAccountInFlightLinkPreviewCannotRepopulateCachesAfterPurge() async throws {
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

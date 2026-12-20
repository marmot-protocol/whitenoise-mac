//
//  AccountPrivacyCacheWipeTests.swift
//  whitenoise-macTests
//
//  Verifies that signing out, remotely unlinking, or removing an account evicts process-global
//  decoded image, profile image, GIF playback, and link-preview caches without disturbing an
//  unrelated active account's session.
//

import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite(.serialized)
@MainActor
struct AccountPrivacyCacheWipeTests: WorkspaceTestSupport {
    private static func testPNGData(width: Int = 16, height: Int = 16) throws -> Data {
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
        rep.setColor(NSColor(srgbRed: 0, green: 0.4, blue: 1, alpha: 1), atX: 0, y: 0)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private struct SharedCacheProbe {
        let remoteCacheKey: String
        let profileAvatarURL: URL
        let gifURL: URL
        let linkPreviewURL: URL
    }

    private static func seedSharedCaches(tag: String) async throws -> SharedCacheProbe {
        RemoteImageCaches.clearAll()
        GiphyPlaybackCache.shared.removeAll()
        LinkPreviewLoader.shared.clearCache()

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

        // Loopback HTTP URLs are refused synchronously by `LinkPreviewMetadata.fetchableURL` with
        // no network I/O and cached as `.some(nil)` until `clearCache()` removes the entry.
        let linkPreviewURL = try #require(URL(string: "http://127.0.0.1/\(tag)-preview"))
        _ = await LinkPreviewLoader.shared.metadata(for: linkPreviewURL)
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: linkPreviewURL) != nil)

        return SharedCacheProbe(
            remoteCacheKey: remoteCacheKey,
            profileAvatarURL: profileAvatarURL,
            gifURL: gifURL,
            linkPreviewURL: linkPreviewURL
        )
    }

    private static func clearAllSharedCaches() {
        RemoteImageCaches.clearAll()
        GiphyPlaybackCache.shared.removeAll()
        LinkPreviewLoader.shared.clearCache()
    }

    private static func assertAllSharedCachesCleared(_ probe: SharedCacheProbe) async {
        #expect(
            await RemoteImageLoader.shared.image(
                for: Data([0x00]),
                cacheKey: probe.remoteCacheKey,
                maxPixelSize: 32
            ) == nil
        )
        #expect(ProfileImageLoader.shared.decodedImage(for: probe.profileAvatarURL, maxPixelSize: 32) == nil)
        #expect(!GiphyPlaybackCache.shared.isUnsupported(probe.gifURL))
        #expect(LinkPreviewLoader.shared.cachedMetadata(for: probe.linkPreviewURL) == nil)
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

    @Test func signingOutBackgroundAccountClearsSharedMediaAndPreviewCachesWithoutDisturbingActiveAccount()
        async throws
    {
        let (primary, secondary) = Self.twoAccounts()
        let activeGroup = messageGroup()
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installGroups([activeGroup])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeChat = try #require(state.activeChats.first { $0.id == activeGroup.groupIdHex })
        state.selectChat(activeChat)
        try #require(state.activeAccountId == primary.label)
        try #require(state.selectedChat?.id == activeGroup.groupIdHex)

        let probe = try await Self.seedSharedCaches(tag: "signout-background")
        defer { Self.clearAllSharedCaches() }

        let backup = try #require(state.accounts.first { $0.id == secondary.label })
        await state.signOutAccount(backup)

        #expect(runtime.signedOutAccountRefs == [secondary.label])
        #expect(state.activeAccountId == primary.label)
        #expect(state.selectedChat?.id == activeGroup.groupIdHex)
        #expect(state.accounts.first { $0.id == secondary.label }?.signedOut == true)
        await Self.assertAllSharedCachesCleared(probe)
    }

    @Test func remotelyUnlinkingBackgroundAccountClearsSharedMediaAndPreviewCachesWithoutDisturbingActiveAccount()
        async throws
    {
        let (primary, secondary) = Self.twoAccounts()
        let activeGroup = messageGroup()
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installGroups([activeGroup])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeChat = try #require(state.activeChats.first { $0.id == activeGroup.groupIdHex })
        state.selectChat(activeChat)

        let probe = try await Self.seedSharedCaches(tag: "unlink-background")
        defer { Self.clearAllSharedCaches() }

        runtime.unlinkFromAnotherDevice(accountRef: secondary.label)
        await AccountExit.leaveSignedOutAccount(accountIdHex: secondary.accountIdHex, in: state)

        #expect(state.activeAccountId == primary.label)
        #expect(state.selectedChat?.id == activeGroup.groupIdHex)
        #expect(state.accounts.first { $0.id == secondary.label }?.unlinked == true)
        await Self.assertAllSharedCachesCleared(probe)
    }

    @Test func signingOutActiveAccountClearsGIFAndLinkPreviewCaches() async throws {
        let (primary, secondary) = Self.twoAccounts()
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let probe = try await Self.seedSharedCaches(tag: "signout-active")
        defer { Self.clearAllSharedCaches() }

        let active = try #require(state.accounts.first { $0.id == primary.label })
        await state.signOutAccount(active)

        #expect(runtime.signedOutAccountRefs == [primary.label])
        #expect(state.activeAccountId == secondary.label)
        await Self.assertAllSharedCachesCleared(probe)
    }

    @Test func removingActiveAndBackgroundAccountsClearsLinkPreviewCache() async throws {
        let (primary, secondary) = Self.twoAccounts()
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let backgroundProbe = try await Self.seedSharedCaches(tag: "remove-background")
        defer { Self.clearAllSharedCaches() }

        let backup = try #require(state.accounts.first { $0.id == secondary.label })
        await state.removeAccount(backup)

        #expect(state.activeAccountId == primary.label)
        await Self.assertAllSharedCachesCleared(backgroundProbe)

        let activeProbe = try await Self.seedSharedCaches(tag: "remove-active")
        let desktop = try #require(state.accounts.first { $0.id == primary.label })
        await state.removeAccount(desktop)

        #expect(state.activeAccountId == nil)
        await Self.assertAllSharedCachesCleared(activeProbe)
    }
}

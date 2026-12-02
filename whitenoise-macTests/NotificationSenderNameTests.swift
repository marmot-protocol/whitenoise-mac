//
//  NotificationSenderNameTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

private let senderHex = String(repeating: "a1b2c3d4", count: 8)
private let senderNpub = "npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq7xyz"

struct NotificationSenderNameTests {
    @Test func nicknameWinsOverEverythingElse() {
        let name = NotificationSenderName.resolve(
            nickname: "Mum",
            publishedName: "Alice",
            cachedProfile: .init(profileDisplayName: "Alice P."),
            senderAccountIdHex: senderHex,
            npub: { senderNpub }
        )
        #expect(name == "Mum")
    }

    @Test func aNamedSenderNeverEncodesAnNpub() {
        var encodeCount = 0
        let name = NotificationSenderName.resolve(
            nickname: "Mum",
            publishedName: nil,
            cachedProfile: nil,
            senderAccountIdHex: senderHex,
            npub: {
                encodeCount += 1
                return senderNpub
            }
        )
        #expect(name == "Mum")
        #expect(encodeCount == 0)
    }

    @Test func publishedNameWinsOverTheCachedProfile() {
        let name = NotificationSenderName.resolve(
            nickname: nil,
            publishedName: "Alice",
            cachedProfile: .init(profileDisplayName: "Alice P."),
            senderAccountIdHex: senderHex,
            npub: { senderNpub }
        )
        #expect(name == "Alice")
    }

    @Test func fallsBackToTheCachedProfileInPreferenceOrder() {
        #expect(
            NotificationSenderName.resolve(
                nickname: nil,
                publishedName: "  ",
                cachedProfile: .init(profileDisplayName: nil, profileName: "alice", directoryDisplayName: "Dir Alice"),
                senderAccountIdHex: senderHex,
                npub: { senderNpub }
            ) == "alice")
        #expect(
            NotificationSenderName.resolve(
                nickname: nil,
                publishedName: nil,
                cachedProfile: .init(directoryDisplayName: "Dir Alice"),
                senderAccountIdHex: senderHex,
                npub: { senderNpub }
            ) == "Dir Alice")
    }

    @Test func aPublishedNameThatIsTheHexIdIsNotAName() {
        let name = NotificationSenderName.resolve(
            nickname: nil,
            publishedName: senderHex.uppercased(),
            cachedProfile: nil,
            senderAccountIdHex: senderHex,
            npub: { senderNpub }
        )
        #expect(name == DisplayText.short(senderNpub))
        #expect(!name.localizedCaseInsensitiveContains(senderHex))
    }

    @Test func aPublishedNameThatIsTheFullNpubIsShortened() {
        let name = NotificationSenderName.resolve(
            nickname: nil,
            publishedName: senderNpub.uppercased(),
            cachedProfile: nil,
            senderAccountIdHex: senderHex,
            npub: { senderNpub }
        )
        #expect(name == DisplayText.short(senderNpub))
    }

    @Test func unnamedSenderGetsAShortNpubNeverTheHex() {
        let name = NotificationSenderName.resolve(
            nickname: nil,
            publishedName: nil,
            cachedProfile: nil,
            senderAccountIdHex: senderHex,
            npub: { senderNpub }
        )
        #expect(name == DisplayText.short(senderNpub))
        #expect(name.hasPrefix("npub1"))
        #expect(name.count < senderNpub.count)
    }

    @Test func withoutAnNpubTheSenderIsSomeone() {
        for npub in [nil, "", senderHex] {
            let name = NotificationSenderName.resolve(
                nickname: nil,
                publishedName: nil,
                cachedProfile: nil,
                senderAccountIdHex: senderHex,
                npub: { npub }
            )
            #expect(name == L10n.string("Someone"))
        }
    }

    @MainActor
    @Test func bannerForAnUnnamedSenderNeverShowsTheHexId() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let previousPreviewMode = UserDefaults.standard.object(forKey: WorkspaceState.notificationPreviewModeKey)
        defer { restoreDefault(previousPreviewMode, forKey: WorkspaceState.notificationPreviewModeKey) }
        // `init` already read the stored mode; set it on the instance (its `didSet` writes the
        // default back, which the `defer` restores).
        state.notificationPreviewMode = .full

        let dm = state.localNotificationRequest(
            for: notificationUpdate(
                account: account, notificationKey: "dm", senderName: "",
                senderAccountIdHex: senderHex, previewText: "Hi")
        )
        let group = state.localNotificationRequest(
            for: notificationUpdate(
                account: account,
                notificationKey: "group",
                groupIdHex: "team-group",
                senderName: "",
                senderAccountIdHex: senderHex,
                previewText: "Hi",
                isDm: false,
                groupName: "Engineering"
            )
        )

        let expected = DisplayText.short(try #require(runtime.npub(accountIdHex: senderHex)))
        #expect(dm.title == expected)
        #expect(group.body.contains(expected))
        #expect(dm.title.hasPrefix("npub1"))
        #expect(!dm.title.contains(senderHex))
        #expect(!group.body.contains(senderHex))
    }

    @MainActor
    @Test func bannerFallsBackToTheActiveAccountsCachedProfile() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        state.peerProfileFFICache[senderHex] = WorkspaceState.CachedPeerProfile(
            resolved: WorkspaceState.ResolvedPeerFFI(profileDisplayName: "Alice Cached"),
            resolvedAt: Date()
        )

        let previousPreviewMode = UserDefaults.standard.object(forKey: WorkspaceState.notificationPreviewModeKey)
        defer { restoreDefault(previousPreviewMode, forKey: WorkspaceState.notificationPreviewModeKey) }
        // `init` already read the stored mode; set it on the instance (its `didSet` writes the
        // default back, which the `defer` restores).
        state.notificationPreviewMode = .full

        let dm = state.localNotificationRequest(
            for: notificationUpdate(
                account: account, notificationKey: "dm", senderName: "",
                senderAccountIdHex: senderHex, previewText: "Hi")
        )
        #expect(dm.title == "Alice Cached")
    }

    @MainActor
    @Test func signingInToAnotherAccountDropsThePreviousAccountsCachedProfiles() async throws {
        let previousActiveAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        defer { restoreDefault(previousActiveAccount, forKey: WorkspaceState.activeAccountKey) }

        let account = desktopAccount()
        let other = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: String(repeating: "0123456789abcdef", count: 4),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account, other])
        UserDefaults.standard.set(account.label, forKey: WorkspaceState.activeAccountKey)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let cachedProfile = WorkspaceState.CachedPeerProfile(
            resolved: WorkspaceState.ResolvedPeerFFI(profileDisplayName: "Alice Cached"),
            resolvedAt: Date()
        )
        state.peerProfileFFICache[senderHex] = cachedProfile

        // Re-entering the same account is not a switch: its cache is still its own.
        try await state.refreshAccounts(preferred: account)
        #expect(state.peerProfileFFICache[senderHex] != nil)

        try await state.refreshAccounts(preferred: other)
        #expect(state.activeAccount?.accountIdHex == other.accountIdHex)
        #expect(state.peerProfileFFICache.isEmpty)
    }
}

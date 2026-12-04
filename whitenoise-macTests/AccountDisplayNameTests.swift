//
//  AccountDisplayNameTests.swift
//  whitenoise-macTests
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

private let accountHex = String(repeating: "7e", count: 32)
private let accountNpub = "npub1" + String(repeating: "q", count: 58)

struct AccountDisplayNameTests {
    @Test func aPublishedNameWins() {
        let name = AccountDisplayName.resolve(
            candidates: ["Alice", "alice", accountHex],
            accountIdHex: accountHex,
            npub: accountNpub
        )
        #expect(name == "Alice")
    }

    @Test func aRealLocalLabelBeatsTheShortenedKey() {
        let name = AccountDisplayName.resolve(
            candidates: [nil, " ", nil, "Desktop Account"],
            accountIdHex: accountHex,
            npub: accountNpub
        )
        #expect(name == "Desktop Account")
    }

    @Test func anUnnamedAccountShowsItsShortenedNpubNotItsHex() {
        let name = AccountDisplayName.resolve(
            candidates: [nil, nil, accountHex.uppercased(), accountHex],
            accountIdHex: accountHex,
            npub: accountNpub
        )
        #expect(name == DisplayText.short(accountNpub, head: 12, tail: 8))
        #expect(name.hasPrefix("npub1"))
    }

    @Test func aFullNpubLabelIsNotAName() {
        #expect(AccountDisplayName.isAccountKey(accountNpub, accountIdHex: accountHex, npub: nil))
        #expect(AccountDisplayName.isAccountKey(accountNpub, accountIdHex: accountHex, npub: accountNpub))
        #expect(!AccountDisplayName.isAccountKey("npub1secondlogin", accountIdHex: accountHex, npub: nil))
        #expect(!AccountDisplayName.isAccountKey("Alice", accountIdHex: accountHex, npub: accountNpub))
    }

    @Test func withoutAnNpubTheHexIsShortenedNeverShownWhole() {
        let name = AccountDisplayName.resolve(
            candidates: [nil, accountHex],
            accountIdHex: accountHex,
            npub: nil
        )
        #expect(name == DisplayText.short(accountHex, head: 12, tail: 8))
        #expect(name != accountHex)
    }

    /// The placeholder labels the account in the switcher; it is never offered as a name to publish.
    @Test func theProfileFormStartsEmptyForAnUnnamedAccount() {
        let unnamed = AccountItem(
            id: accountHex,
            accountRef: accountHex,
            displayName: AccountDisplayName.shortKey(accountIdHex: accountHex, npub: accountNpub),
            accountIdHex: accountHex,
            npub: accountNpub
        )
        let named = AccountItem(
            id: accountHex, accountRef: accountHex, displayName: "Alice", accountIdHex: accountHex,
            npub: accountNpub)
        #expect(unnamed.nameForProfileForm.isEmpty)
        #expect(named.nameForProfileForm == "Alice")
    }

    /// The switcher, the profile chooser and the account's own messages all read
    /// `AccountItem.displayName`: an account MDK labels with its hex id and that has published no
    /// name must show its shortened npub there, never the hex.
    @MainActor
    @Test func anUnnamedAccountIsListedUnderItsShortenedNpub() async throws {
        let account = AccountSummaryFfi(
            label: accountHex,
            accountIdHex: accountHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(accountHex)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        let listed = try #require(state.accounts.first { $0.accountIdHex == accountHex })
        let npub = try #require(listed.npub)
        #expect(listed.displayName == DisplayText.short(npub, head: 12, tail: 8))
        #expect(!listed.displayName.contains(accountHex))
    }
}

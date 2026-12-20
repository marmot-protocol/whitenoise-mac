//
//  OfficialAccountsTests.swift
//  whitenoise-macTests
//
//  The Official badge: White Noise, Marmot and White Noise Support recognised by key, never by name.
//

import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct OfficialAccountsTests {
    private static let whiteNoiseNpub = "npub1whtn0s68y3cs98zysa4nxrfzss5g5snhndv35tk5m2sudsr7ltms48r3ec"
    private static let whiteNoiseHex = "75d737c3472471029c44876b330d2284288a42779b591a2ed4daa1c6c07efaf7"
    private static let marmotNpub = "npub1marm0t9qkmv8lq7pe7vdx60ed8fl2d876a2ytk3ade208dlyfweqg5r6m9"
    private static let marmotHex = "df47b7aca0b6d87f83c1cf98d369f969d3f534fed75445da3d6e54f3b7e44bb2"
    private static let supportNpub = "npub1zymqqmvktw8lkr5dp6zzw5xk3fkdqcynj4l3f080k3amy28ses6setzznv"
    private static let supportHex = "1136006d965b8ffb0e8d0e842750d68a6cd06093957f14bcefb47bb228f0cc35"
    private static let ordinaryHex = String(repeating: "ab", count: 32)

    private static let accounts = OfficialAccounts(
        whiteNoisePubkey: whiteNoiseNpub, marmotPubkey: marmotNpub, supportPubkey: supportNpub)

    private static func directChat(peer: String?, title: String = "White Noise Support") -> ChatItem {
        ChatItem(
            id: "dm-\(peer ?? "none")",
            title: title,
            subtitle: "",
            preview: "",
            updatedAt: .now,
            avatarSeed: peer ?? "dm-none",
            directPeerAccountIdHex: peer,
            pictureURL: "https://example.com/support.png",
            unreadCount: 0,
            isDirect: true
        )
    }

    private static func recipient(
        accountIdHex: String, npub: String, displayName: String?, publishedDisplayName: String? = nil
    ) -> NewChatRecipient {
        NewChatRecipient(
            sourceQuery: npub.isEmpty ? accountIdHex : npub,
            memberRef: npub.isEmpty ? accountIdHex : npub,
            accountIdHex: accountIdHex,
            npub: npub,
            displayName: displayName,
            publishedDisplayName: publishedDisplayName,
            pictureURL: nil
        )
    }

    // MARK: - Keys

    @Test func npubDecodesToTheCanonicalHexKey() {
        #expect(OfficialAccounts.canonicalHex(Self.whiteNoiseNpub) == Self.whiteNoiseHex)
        #expect(OfficialAccounts.canonicalHex(Self.marmotNpub) == Self.marmotHex)
        #expect(OfficialAccounts.canonicalHex(Self.supportNpub) == Self.supportHex)
        #expect(OfficialAccounts.canonicalHex("nostr:\(Self.supportNpub)") == Self.supportHex)
        #expect(OfficialAccounts.canonicalHex("  \(Self.supportHex.uppercased())\n") == Self.supportHex)
    }

    @Test func malformedKeysDecodeToNothing() {
        // One character changed: the checksum fails.
        var tampered = Self.supportNpub
        tampered.removeLast()
        tampered.append("x")
        #expect(OfficialAccounts.canonicalHex(tampered) == nil)
        #expect(OfficialAccounts.canonicalHex(String(Self.supportHex.dropLast())) == nil)
        #expect(OfficialAccounts.canonicalHex("npub1support") == nil)
        #expect(
            OfficialAccounts.canonicalHex("nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5") == nil
        )
        #expect(OfficialAccounts.canonicalHex("") == nil)
        #expect(OfficialAccounts.canonicalHex(nil) == nil)
    }

    @Test func everyOfficialAccountMatchesInHexAndNpubForm() {
        #expect(Self.accounts.role(for: Self.whiteNoiseHex) == .whiteNoise)
        #expect(Self.accounts.role(for: Self.whiteNoiseNpub) == .whiteNoise)
        #expect(Self.accounts.role(for: Self.marmotHex) == .marmot)
        #expect(Self.accounts.role(for: Self.marmotNpub) == .marmot)
        #expect(Self.accounts.role(for: Self.supportHex) == .support)
        #expect(Self.accounts.role(for: Self.supportNpub) == .support)
        #expect(!Self.accounts.isOfficial(Self.ordinaryHex))
    }

    @Test func aRoleWithoutAKeyBadgesNobodyForIt() {
        let accounts = OfficialAccounts(whiteNoisePubkey: Self.whiteNoiseNpub, marmotPubkey: nil, supportPubkey: "")
        #expect(accounts.isOfficial(Self.whiteNoiseHex))
        #expect(!accounts.isOfficial(Self.marmotHex))
        #expect(!accounts.isOfficial(Self.supportHex))
        #expect(!OfficialAccounts.none.isOfficial(Self.whiteNoiseHex))
        #expect(!OfficialAccounts.none.isOfficial(Self.marmotHex))
    }

    @Test func theBuildConfiguresEveryOfficialKey() {
        let config = OfficialAccountsBuildConfig.current()
        #expect(OfficialAccounts.canonicalHex(config.whiteNoisePubkey) == Self.whiteNoiseHex)
        #expect(OfficialAccounts.canonicalHex(config.marmotPubkey) == Self.marmotHex)
        #expect(OfficialAccounts.canonicalHex(config.supportPubkey) == Self.supportHex)
        #expect(OfficialAccounts.current.role(for: Self.whiteNoiseHex) == .whiteNoise)
        #expect(OfficialAccounts.current.role(for: Self.marmotHex) == .marmot)
        #expect(OfficialAccounts.current.role(for: Self.supportHex) == .support)
    }

    @Test func anEmptyOrUnresolvedBuildSettingConfiguresNoKey() {
        #expect(
            OfficialAccountsBuildConfig.current(infoDictionary: [:])
                == OfficialAccountsBuildConfig(whiteNoisePubkey: nil, marmotPubkey: nil, supportPubkey: nil))
        let unresolved = OfficialAccountsBuildConfig.current(infoDictionary: [
            OfficialAccountsBuildConfig.whiteNoiseInfoDictionaryKey: "$(WN_WHITENOISE_PUBKEY)",
            OfficialAccountsBuildConfig.marmotInfoDictionaryKey: "  ",
        ])
        #expect(unresolved.whiteNoisePubkey == nil)
        #expect(unresolved.marmotPubkey == nil)
        #expect(OfficialAccounts(unresolved) == OfficialAccounts.none)
    }

    // MARK: - Direct chats

    @Test func anOfficialDirectChatIsBadgedWhateverItsTitle() {
        #expect(Self.accounts.isOfficialDirectChat(Self.directChat(peer: Self.supportHex)))
        // A nickname or a profile still loading changes the title, not the key.
        #expect(Self.accounts.isOfficialDirectChat(Self.directChat(peer: Self.supportHex, title: "Help desk")))
        #expect(
            Self.accounts.isOfficialDirectChat(
                Self.directChat(peer: Self.whiteNoiseHex, title: DisplayText.short(Self.whiteNoiseHex))))
    }

    @Test func aLookAlikeContactOrGroupIsNotBadged() {
        // Same name and picture, a different key.
        #expect(!Self.accounts.isOfficialDirectChat(Self.directChat(peer: Self.ordinaryHex)))
        // No resolved peer yet.
        #expect(!Self.accounts.isOfficialDirectChat(Self.directChat(peer: nil)))
        // A group named after support, even one seeded with support's key.
        let group = ChatItem(
            id: "group-1",
            title: "White Noise Support",
            subtitle: "",
            preview: "",
            updatedAt: .now,
            avatarSeed: Self.supportHex,
            directPeerAccountIdHex: Self.supportHex,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: false
        )
        #expect(!Self.accounts.isOfficialDirectChat(group))
    }

    // MARK: - Contact details

    @Test func anOfficialContactIsBadgedByEitherKeyForm() {
        #expect(Self.accounts.isOfficial(Self.recipient(accountIdHex: Self.supportHex, npub: "", displayName: nil)))
        #expect(
            Self.accounts.isOfficial(
                Self.recipient(accountIdHex: "", npub: Self.whiteNoiseNpub, displayName: "WN")))
        #expect(
            Self.accounts.isOfficial(
                Self.recipient(accountIdHex: "", npub: Self.marmotNpub, displayName: "Marmot")))
    }

    @Test func aLookAlikeContactWithANicknameIsNotBadged() {
        let lookAlike = Self.recipient(
            accountIdHex: Self.ordinaryHex,
            npub: "",
            displayName: "White Noise Support",
            publishedDisplayName: "White Noise"
        )
        #expect(!Self.accounts.isOfficial(lookAlike))
    }

    // MARK: - Header

    @Test func theHeaderButtonNamesTheBadgeToVoiceOver() {
        let chat = Self.directChat(peer: Self.supportHex)
        let english = Locale(identifier: "en")
        #expect(
            ConversationToolbarHeaderLabel.accessibilityTitle(chat: chat, isOfficial: false, locale: english)
                == "White Noise Support")
        #expect(
            ConversationToolbarHeaderLabel.accessibilityTitle(chat: chat, isOfficial: true, locale: english)
                == "White Noise Support, \(L10n.string("Official verified account", locale: english))")
    }
}

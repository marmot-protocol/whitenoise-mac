import Foundation
import MarmotKit

/// Which White Noise account an official key belongs to.
nonisolated enum OfficialAccount: Equatable, Sendable {
    /// The main White Noise account.
    case whiteNoise
    /// The Marmot protocol account (Android's `MARMOT_PROTOCOL_NPUB`).
    case marmot
    /// White Noise Support, the account Settings → Support chats with.
    case support
}

/// The accounts that carry the Official badge, matched by canonical public key alone, as Android's
/// `OfficialAccounts` does (whitenoise-android #5138).
///
/// A name, nickname, picture or NIP-05 never makes an account official: anyone can publish
/// "White Noise Support" with the right avatar, and a local nickname is only the reader's own label.
/// Keys are compared as lowercase 64-character hex, so a hex key and its `npub` match alike.
nonisolated struct OfficialAccounts: Equatable, Sendable {
    /// This build's official accounts, from the build settings (`OfficialAccountsBuildConfig`).
    static let current = OfficialAccounts(OfficialAccountsBuildConfig.current())

    /// No account is official; for previews of ordinary rows.
    static let none = OfficialAccounts(rolesByHex: [:])

    private let rolesByHex: [String: OfficialAccount]

    /// Each key as hex or `npub`; nil or unreadable adds no account for that role.
    init(whiteNoisePubkey: String?, marmotPubkey: String?, supportPubkey: String?) {
        var roles: [String: OfficialAccount] = [:]
        if let hex = Self.canonicalHex(whiteNoisePubkey) { roles[hex] = .whiteNoise }
        if let hex = Self.canonicalHex(marmotPubkey) { roles[hex] = .marmot }
        if let hex = Self.canonicalHex(supportPubkey) { roles[hex] = .support }
        self.init(rolesByHex: roles)
    }

    init(_ config: OfficialAccountsBuildConfig) {
        self.init(
            whiteNoisePubkey: config.whiteNoisePubkey,
            marmotPubkey: config.marmotPubkey,
            supportPubkey: config.supportPubkey
        )
    }

    private init(rolesByHex: [String: OfficialAccount]) {
        self.rolesByHex = rolesByHex
    }

    /// The official account `key` (hex or `npub`) belongs to; nil for everyone else.
    func role(for key: String?) -> OfficialAccount? {
        Self.canonicalHex(key).flatMap { rolesByHex[$0] }
    }

    func isOfficial(_ key: String?) -> Bool { role(for: key) != nil }

    /// A direct chat whose peer is official. Only the resolved peer key counts: a group, even a
    /// two-member one titled "White Noise Support", is never badged, and nor is a peerless row.
    func isOfficialDirectChat(_ chat: ChatItem) -> Bool {
        chat.isDirect && isOfficial(chat.directPeerAccountIdHex)
    }

    /// A person found by key, hex or `npub`, while their profile is still loading as much as after.
    func isOfficial(_ recipient: NewChatRecipient) -> Bool {
        isOfficial(recipient.accountIdHex) || isOfficial(recipient.npub)
    }

    /// A public key as lowercase 64-character hex, from hex, an `npub`, an `nprofile`, or a
    /// `nostr:` URI; nil for anything else, including a secret key or invalid checksum.
    static func canonicalHex(_ key: String?) -> String? {
        guard let raw = key?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard case .identity(let publicKeyHex) = (try? decodeReference(reference: raw, context: .identity))?.target
        else {
            return nil
        }
        return publicKeyHex.lowercased()
    }
}

import Foundation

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

    /// A public key as lowercase 64-character hex, from hex, an `npub` or a `nostr:npub` URI; nil
    /// for anything else, including an `npub` whose checksum fails.
    static func canonicalHex(_ key: String?) -> String? {
        guard var raw = key?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("nostr:") { raw.removeFirst("nostr:".count) }
        if raw.count == 64, raw.allSatisfy(\.isHexDigit) { return raw }
        guard let bytes = Bech32.decode(raw, expectingPrefix: "npub"), bytes.count == 32 else { return nil }
        return bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

/// Just enough BIP-173 Bech32 to read an `npub`: checksum verified, 5-bit groups regrouped into bytes.
private nonisolated enum Bech32 {
    private static let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    private static let generator: [UInt32] = [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3]

    static func decode(_ string: String, expectingPrefix prefix: String) -> [UInt8]? {
        guard let separator = string.lastIndex(of: "1"),
            String(string[..<separator]) == prefix
        else { return nil }
        var values: [UInt8] = []
        for character in string[string.index(after: separator)...] {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            values.append(UInt8(value))
        }
        guard values.count >= 6, checksum(prefix: prefix, values: values) == 1 else { return nil }
        return regroup(Array(values.dropLast(6)))
    }

    private static func checksum(prefix: String, values: [UInt8]) -> UInt32 {
        let prefixBytes = prefix.unicodeScalars.map { UInt8($0.value) }
        let expanded = prefixBytes.map { $0 >> 5 } + [0] + prefixBytes.map { $0 & 31 } + values
        var check: UInt32 = 1
        for value in expanded {
            let top = check >> 25
            check = (check & 0x1ff_ffff) << 5 ^ UInt32(value)
            for (bit, generator) in generator.enumerated() where (top >> bit) & 1 == 1 {
                check ^= generator
            }
        }
        return check
    }

    /// 5-bit groups to bytes; the leftover bits must be fewer than five and all zero.
    private static func regroup(_ values: [UInt8]) -> [UInt8]? {
        var accumulator: UInt32 = 0
        var bits = 0
        var bytes: [UInt8] = []
        for value in values {
            accumulator = accumulator << 5 | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((accumulator >> UInt32(bits)) & 0xff))
            }
        }
        guard bits < 5, accumulator & ((1 << UInt32(bits)) - 1) == 0 else { return nil }
        return bytes
    }
}

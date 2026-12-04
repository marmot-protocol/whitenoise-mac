import Foundation

/// The name the app gives one of this Mac's own accounts (the profile switcher, the profile
/// chooser, the account's own messages, the Settings profile form).
///
/// An account nobody has named carries its key as MDK's local label, and `displayName(accountIdHex:)`
/// falls back to that label, so a plain "first non-blank" pick shows a raw 64-character hex id.
/// A raw key is never a name here: when nothing names the account, it shows as a shortened npub.
///
/// Deliberately not MDK's `defaultProfilePseudonym`: on your *own* account a friendly made-up name
/// reads as though it were what everyone else sees, when nothing has been published (and other
/// Nostr clients show the key). A key-shaped placeholder says plainly that the account has no name.
nonisolated enum AccountDisplayName {
    /// - Parameters:
    ///   - candidates: Names in preference order (published display name, name, directory name,
    ///     local label). Blank ones and ones that are really the account's key are skipped.
    ///   - accountIdHex: The account's hex id, used to recognise a "name" that is the id.
    ///   - npub: The account's npub, when known; the shortened fallback is built from it.
    /// - Returns: The first real name, or the shortened npub (the shortened hex id without one).
    static func resolve(
        candidates: [String?],
        accountIdHex: String,
        npub: String?
    ) -> String {
        if let name = candidates.lazy
            .compactMap({ $0?.nilIfBlank })
            .first(where: { !isAccountKey($0, accountIdHex: accountIdHex, npub: npub) })
        {
            return name
        }
        return shortKey(accountIdHex: accountIdHex, npub: npub)
    }

    /// The placeholder for an unnamed account, in the shape the app already uses for an unnamed
    /// group member.
    static func shortKey(accountIdHex: String, npub: String?) -> String {
        DisplayText.short(npub?.nilIfBlank ?? accountIdHex, head: 12, tail: 8)
    }

    /// Whether `name` is an account key rather than a name: the account's own hex id or npub, or
    /// any bare 64-character hex id or full npub (a label MDK copied from a login identity).
    static func isAccountKey(_ name: String, accountIdHex: String, npub: String?) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.caseInsensitiveCompare(accountIdHex) == .orderedSame { return true }
        if let npub = npub?.nilIfBlank, name.caseInsensitiveCompare(npub) == .orderedSame { return true }
        if name.count == 64, name.allSatisfy(\.isHexDigit) { return true }
        let lowered = name.lowercased()
        return lowered.count == 63 && lowered.hasPrefix("npub1")
            && lowered.dropFirst(5).allSatisfy { bech32Characters.contains($0) }
    }

    private static let bech32Characters = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
}

extension AccountItem {
    /// What the Settings → Profile Name field starts from: the account's name, or nothing for an
    /// unnamed account. The shortened-npub placeholder is a label for the switcher, never a name to
    /// publish, so the field stays empty and asks for one instead.
    nonisolated var nameForProfileForm: String {
        displayName == AccountDisplayName.shortKey(accountIdHex: accountIdHex, npub: npub) ? "" : displayName
    }
}

import Foundation

/// The name a notification banner gives its sender.
///
/// A banner leaves the app: it sits in Notification Center and on the lock screen. It never
/// shows the sender's raw 64-character hex id, which reads as noise and is not even the form
/// people recognise a key by. When nothing names the sender it falls back to a shortened npub,
/// and to "Someone" when the key cannot be encoded.
nonisolated enum NotificationSenderName {
    /// - Parameters:
    ///   - nickname: The receiving account's private nickname for the sender, if any.
    ///   - publishedName: The name the core put on the notification.
    ///   - cachedProfile: The sender's profile names the app already resolved, if any.
    ///   - senderAccountIdHex: The sender's hex id — only used to recognise a "name" that is
    ///     really the id, never shown.
    ///   - npub: Encodes the sender's bech32 npub, when the runtime can. Called only when nothing
    ///     else names the sender, so a named banner never crosses the FFI for it.
    static func resolve(
        nickname: String?,
        publishedName: String?,
        cachedProfile: CachedNames?,
        senderAccountIdHex: String,
        npub: () -> String?
    ) -> String {
        // Encoded at most once, and only when a candidate looks like an npub or nothing names
        // the sender.
        var encodedNpub: String??
        func senderNpub() -> String? {
            if let encodedNpub { return encodedNpub }
            let encoded = PeerDisplayText.sanitize(npub()).flatMap { $0.lowercased().hasPrefix("npub1") ? $0 : nil }
            encodedNpub = .some(encoded)
            return encoded
        }

        let candidates =
            [nickname, publishedName]
            + [cachedProfile?.profileDisplayName, cachedProfile?.profileName, cachedProfile?.directoryDisplayName]
        if let name = candidates.lazy
            .compactMap(PeerDisplayText.sanitize)
            .first(where: { !isSenderKey($0, accountIdHex: senderAccountIdHex, npub: senderNpub) })
        {
            return name
        }
        if let npub = senderNpub() {
            return DisplayText.short(npub)
        }
        return L10n.string("Someone")
    }

    /// The sender's profile names from `WorkspaceState.peerProfileFFICache` (the active account's
    /// resolved peers), in preference order.
    struct CachedNames: Equatable, Sendable {
        var profileDisplayName: String?
        var profileName: String?
        var directoryDisplayName: String?
    }

    /// Whether `name` is the sender's key rather than a name: the hex id the core falls back to,
    /// or their full npub, which is no easier to read on a banner.
    private static func isSenderKey(
        _ name: String,
        accountIdHex: String,
        npub: () -> String?
    ) -> Bool {
        let id = accountIdHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty, name.caseInsensitiveCompare(id) == .orderedSame { return true }
        guard name.lowercased().hasPrefix("npub1"), let npub = npub() else { return false }
        return name.caseInsensitiveCompare(npub) == .orderedSame
    }
}

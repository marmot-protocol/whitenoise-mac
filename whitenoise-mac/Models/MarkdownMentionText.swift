import Foundation

/// The text a mention reads as, in a bubble as in a quote, a chat's preview and a notification.
nonisolated enum MarkdownMentionText {
    /// `@Label` when a label is known, else the truncated bech32 that keeps an unresolvable
    /// reference legible and tappable.
    static func label(forBech32 bech32: String, name: String?) -> String {
        guard let name = PeerDisplayText.sanitize(name) else { return "@\(shortBech32(bech32))" }
        return "@\(PeerDisplayText.strippingBidiControls(name))"
    }

    static func shortBech32(_ bech32: String) -> String {
        guard bech32.count > 16 else { return bech32 }
        return "\(bech32.prefix(10))...\(bech32.suffix(4))"
    }
}

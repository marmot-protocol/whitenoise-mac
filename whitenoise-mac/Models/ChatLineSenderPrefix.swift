import Foundation

/// How a message says who wrote it, in a chat row, a search result or the transcript.
nonisolated enum ChatLineSenderPrefix: Equatable, Sendable {
    /// Nothing: the row's title already names the sender.
    case none
    /// The localized "You: ".
    case you
    /// The sender's name.
    case name

    /// A direct chat's title names its peer, so only the peer's own lines go without a name.
    /// `isDirect` alone does not settle it: an unnamed chat that dropped to two members is direct
    /// too, and can still show a line written by someone who left. An unresolved peer
    /// (`directPeerAccountIdHex == nil`) matches nobody, so the name stays.
    static func resolve(
        isDirect: Bool,
        directPeerAccountIdHex: String?,
        senderAccountIdHex: String?,
        isOutgoing: Bool
    ) -> ChatLineSenderPrefix {
        guard isDirect else { return .name }
        if isOutgoing { return .you }
        guard let peer = directPeerAccountIdHex.flatMap(ContactNicknames.normalizedHex),
            let sender = senderAccountIdHex.flatMap(ContactNicknames.normalizedHex)
        else { return .name }
        return sender == peer ? .none : .name
    }
}

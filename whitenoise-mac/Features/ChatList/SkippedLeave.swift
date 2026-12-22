import Foundation

/// A selected chat a bulk leave will not touch, and why.
nonisolated struct SkippedLeave: Equatable {
    /// The blockers worth telling the user about. A leave already pending is skipped silently.
    enum Reason: Equatable {
        case lastAdmin
        case unavailable
    }

    let groupIdHex: String
    let subject: ChatConfirmationSubject
    let reason: Reason
}

/// The part of the bulk-leave confirmation that says which chats are skipped: one line per reason,
/// naming the chats, then what happens to them.
nonisolated enum SkippedLeaveSummary {
    /// Names listed per reason; the rest are counted, so a large selection still fits an alert.
    static let maxNames = 3

    static func lines(for skipped: [SkippedLeave], locale: Locale) -> [String] {
        guard !skipped.isEmpty else { return [] }
        let reasons: [(SkippedLeave.Reason, key: String)] = [
            (.lastAdmin, "You're the only admin of %lld chats, so they will be skipped:"),
            (.unavailable, "%lld chats can't be left right now and will be skipped:"),
        ]
        var lines = reasons.compactMap { reason, key -> String? in
            let subjects = skipped.filter { $0.reason == reason }.map(\.subject)
            guard !subjects.isEmpty else { return nil }
            return L10n.plural(key, Int64(subjects.count), locale: locale) + " "
                + chatList(subjects, locale: locale)
        }
        lines.append(L10n.string("Skipped chats stay selected.", locale: locale))
        return lines
    }

    /// The chats' names, then a count of those with no name of their own or past `maxNames`.
    private static func chatList(_ subjects: [ChatConfirmationSubject], locale: Locale) -> String {
        let names = subjects.compactMap { subject -> String? in
            switch subject {
            case .namedGroup(let name), .directChat(peerName: let name): PeerDisplayText.templateFragment(name)
            case .unnamedGroup, .unnamedChat: nil
            }
        }
        var items = Array(names.prefix(maxNames))
        let others = subjects.count - items.count
        if others > 0 {
            items.append(L10n.plural("%lld other chats", Int64(others), locale: locale))
        }
        return items.formatted(.list(type: .and).locale(locale))
    }
}

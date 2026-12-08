import Foundation

/// Names the mentions in a notification's preview text. The core hands the banner the message's
/// plaintext, where a mention is still its wire form (`@npub1…`, or `nostr:npub1…` from clients
/// that write the URI), so without this the banner and the lock screen print a 63-character key
/// where the bubble and the chat-list row print "@Alice".
///
/// A mention of someone the roster names reads as "@Name"; anyone else reads as the shortened
/// bech32 the bubble draws for an unnamed mention (`MarkdownMentionText.label`), never the whole
/// key.
nonisolated enum NotificationMentionText {
    private static let prefixes = ["@", "nostr:"]
    private static let npubPrefix = "npub1"
    private static let bech32Characters = Set("023456789acdefghjklmnpqrstuvwxyz")

    static func resolve(_ text: String, mentionNames: MarkdownMentionNames) -> String {
        guard text.contains(npubPrefix) else { return text }
        var resolved = ""
        var index = text.startIndex
        while index < text.endIndex {
            if let (npub, end) = mention(in: text, at: index) {
                resolved += MarkdownMentionText.label(forBech32: npub, name: mentionNames[npub])
                index = end
            } else {
                resolved.append(text[index])
                index = text.index(after: index)
            }
        }
        return resolved
    }

    /// The npub a mention token starting at `index` names, and where the token ends. A token must
    /// start a word, so the key in an address such as `me@npub1…` is left as written.
    private static func mention(in text: String, at index: String.Index) -> (npub: String, end: String.Index)? {
        if index > text.startIndex {
            let previous = text[text.index(before: index)]
            guard !previous.isLetter, !previous.isNumber else { return nil }
        }
        let rest = text[index...]
        guard let prefix = prefixes.first(where: { rest.hasPrefix($0) }) else { return nil }
        let keyStart = text.index(index, offsetBy: prefix.count)
        guard text[keyStart...].hasPrefix(npubPrefix) else { return nil }
        var end = text.index(keyStart, offsetBy: npubPrefix.count)
        while end < text.endIndex, bech32Characters.contains(text[end]) {
            end = text.index(after: end)
        }
        // A bare "@npub1" with no key data is just text.
        guard end > text.index(keyStart, offsetBy: npubPrefix.count) else { return nil }
        return (String(text[keyStart..<end]), end)
    }
}

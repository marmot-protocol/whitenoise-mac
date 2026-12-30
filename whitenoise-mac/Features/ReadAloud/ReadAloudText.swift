import Foundation
import NaturalLanguage

/// What Read Aloud speaks for a message: the words its bubble shows, as `MessageTranslationText`
/// gives them to the translator (Markdown rendered, mentions named, code and math left out), with
/// each URL shortened to the host that names it and the `nostr:` references a voice would only
/// spell out left out, and never more than `maximumCharacters` of it.
nonisolated enum ReadAloudText {
    /// The most a passage holds. A message is bounded by the protocol, not by what is pleasant to
    /// listen to; past this the passage ends at the last sentence that fits.
    static let maximumCharacters = 12_000

    /// The text to speak, or nil when the message has no words to read: a GIF, a single emoji, or a
    /// body that is only links, mentions and symbols.
    static func speakable(_ message: MessageItem) -> ReadAloudSpeakableText? {
        guard let source = MessageTranslationText.translatable(message), let text = speakable(source) else {
            return nil
        }
        return ReadAloudSpeakableText(
            text: text, languageSample: bounded(withoutLinkTokens(source, keepingHosts: false)))
    }

    /// `text` with each link read as its host and bounded, or nil when nothing with a letter is
    /// left once the links are gone: a message that is only a link has nothing to read.
    static func speakable(_ text: String) -> String? {
        guard withoutLinkTokens(text, keepingHosts: false).contains(where: \.isLetter) else { return nil }
        return bounded(withoutLinkTokens(text))
    }

    /// Each line with its URLs read as their host and its `nostr:` references dropped, keeping the
    /// line breaks that separate paragraphs. "See www.example.com/a?b=c now" reads "See example.com
    /// now": the host says what was linked, where dropping the whole link leaves "See now".
    ///
    /// The scheme, user info (`https://example.com@other.com` opens other.com), a leading `www.`,
    /// the port, path and query are dropped. Punctuation that ends the link is kept, so "Visit
    /// https://example.com. Then go" stays two sentences. A link with no host to name (`file:///…`,
    /// `localhost`) is dropped whole, and so is every link when `keepingHosts` is false.
    ///
    /// An internationalized host goes with its link (`https://例え.jp/a`), but past the host a link
    /// ends at its first non-ASCII character, so the words of a language written without spaces
    /// stay when a link runs into them (`このリンクhttps://…を見て`). A non-ASCII top-level domain
    /// counts as host only when the link breaks off after it.
    static func withoutLinkTokens(_ text: String, keepingHosts: Bool = true) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                // A literal, built where it is used: nothing is stored across isolation domains.
                line.replacing(
                    #/
                    (?i)
                    (?:
                        (?: [a-z][a-z0-9+.\-]*:\/\/ | www\. )
                        # User info runs to the last `@` before the path, and is never given back to
                        # be read as the host.
                        (?> (?: [!-~&&[^\/?\#\\]]* @ )? )
                        # The host, whose labels may be any letters, except that a non-ASCII one
                        # right before `www.` is prose between two links…
                        (?<host>
                            (?: (?: [a-z0-9_\-] | [\p{L}\p{N}&&[^a-z0-9]] (?! www\. ) )+ \. )+
                            # …ending in an ASCII top-level domain, or a non-ASCII one the link
                            # breaks off after, so prose run into the host stays.
                            (?: [a-z0-9\-]+ | (?: [a-z0-9\-] | [\p{L}\p{N}&&[^a-z0-9]] (?! www\. ) )+
                                (?= [\/?\#:] | \s | $ ) )
                        )?
                        | nostr:
                    )
                    [!-~]*
                    /#
                ) { match in
                    guard keepingHosts, let host = match.output.host else { return " " }
                    let named = host.lowercased().hasPrefix("www.") ? host.dropFirst(4) : host
                    // The match takes everything written against the link, so it also holds the
                    // punctuation that closes the sentence or bracket around it.
                    let link = match.output.0
                    let linkEnd = link.lastIndex { !".,;:!?)".contains($0) }.map(link.index(after:))
                    return " \(named)\(link[(linkEnd ?? link.endIndex)...]) "
                }
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first `limit` characters, cut back to the end of the last whole sentence (or word) in
    /// them, so a passage never stops mid-word.
    static func bounded(_ text: String, limit: Int = maximumCharacters) -> String {
        guard text.count > limit else { return text }
        let prefix = String(text.prefix(limit))
        let sentenceEnds = sentenceRanges(in: prefix).map(\.upperBound)
        // The last sentence the tokenizer closes inside the prefix; its final range runs to the
        // cut, so it is complete only when it is not the last one.
        if sentenceEnds.count > 1 {
            let end = sentenceEnds[sentenceEnds.count - 2]
            return String(prefix[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let space = prefix.lastIndex(where: \.isWhitespace) {
            return String(prefix[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix
    }

    /// The passage's sentences in order: each paragraph (line) split by the sentence tokenizer, so
    /// a heading or a list item without a full stop still ends where its line does.
    static func sentences(in text: String) -> [String] {
        var sentences: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let paragraph = String(line)
            for range in sentenceRanges(in: paragraph) {
                let sentence = paragraph[range].trimmingCharacters(in: .whitespacesAndNewlines)
                if sentence.contains(where: { $0.isLetter || $0.isNumber }) {
                    sentences.append(sentence)
                }
            }
        }
        return sentences
    }

    /// The fewest words a passage needs before its language is guessed at all.
    static let minimumWordsForLanguage = 3
    /// The least confidence the recognizer must have in its best guess.
    static let minimumLanguageConfidence = 0.5

    /// The language most of `text` is written in, as a BCP 47 code, or nil when it cannot tell.
    ///
    /// Nil reads in the reader's own voice with no notice, so a short or ambiguous text returns nil
    /// rather than a guess: alone, "ok" comes back Polish and "Hi" Catalan. Preferred languages are
    /// not passed as hints: with the reader's only language as the only hint, the recognizer
    /// answers that language for a whole Spanish or French sentence.
    static func dominantLanguage(of text: String) -> String? {
        let words = NLTokenizer(unit: .word)
        words.string = text
        guard words.tokens(for: text.startIndex..<text.endIndex).count >= minimumWordsForLanguage else {
            return nil
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
            language != .undetermined, confidence >= minimumLanguageConfidence
        else { return nil }
        return language.rawValue
    }

    private static func sentenceRanges(in text: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
    }
}

/// A message's words for Read Aloud, and the same words without its links to tell their language by.
nonisolated struct ReadAloudSpeakableText: Equatable, Sendable {
    let text: String
    /// `text` with no hosts in it. It has to be taken before hosts replace the links: a bare host
    /// can no longer be told from a word.
    let languageSample: String
}

/// One message's words as Read Aloud plays them: split into sentences, with the revision they
/// came from, so an edit or a deletion can tell the transport its passage is gone.
nonisolated struct ReadAloudPassage: Equatable, Sendable {
    /// The chat the message is in, which the passage stays attached to whatever chat is open.
    var groupIdHex: String
    let messageId: String
    /// `MessageTranslationSource.digest(of:)` of the row's `body` when the passage was built.
    let sourceDigest: String
    let sentences: [String]
    /// The language the voice is chosen for, as a BCP 47 code; nil when it could not be told.
    let language: String?

    /// Nil when `text` has no sentence to read. Without a `language`, it is guessed from
    /// `languageSample`, or from `text` when there is no sample. A sample too short to tell stays
    /// nil: the hosts in `text` would only have the recognizer guess from a domain name.
    init?(
        groupIdHex: String = "", messageId: String, text: String, sourceDigest: String, language: String? = nil,
        languageSample: String? = nil
    ) {
        let sentences = ReadAloudText.sentences(in: text)
        guard !sentences.isEmpty else { return nil }
        self.groupIdHex = groupIdHex
        self.messageId = messageId
        self.sourceDigest = sourceDigest
        self.sentences = sentences
        self.language = language ?? ReadAloudText.dominantLanguage(of: languageSample ?? text)
    }
}

/// What Read Aloud is asked to play: from the message menu, the words the bubble shows right now
/// (its translation when one is showing); from Auto-Read, the message's own words. Either way with
/// the revision they belong to.
nonisolated struct ReadAloudRequest: Equatable, Sendable {
    var groupIdHex = ""
    let messageId: String
    let text: String
    let sourceDigest: String
    /// The language of `text` when it is known without guessing (a translation's target).
    var language: String?
    /// What to guess the language from when `language` is nil: `text` without its links' hosts.
    var languageSample: String?
    /// When a disappearing message expires. A menu opened just before then and clicked just after
    /// must not start reading a message that is no longer shown; a passage already playing when
    /// the message expires plays on.
    var expiresAt: Date?
    /// Who wrote it, so a message waiting to be read goes when its sender is blocked.
    var senderAccountIdHex: String?
}

nonisolated extension ReadAloudRequest {
    /// The message's own words, or its shown `translation`. Nil when there is nothing to read: not
    /// a chat message, a deleted one, or one with no words.
    init?(message: MessageItem, translation: (text: String, language: String?)? = nil) {
        guard message.presentation == .chat, message.canCopyText, !message.isDeleted else { return nil }
        let sourceDigest = MessageTranslationSource.digest(of: message.body)
        if let translation {
            // The bubble shows the translation: read that or nothing, never the original behind it.
            guard let text = ReadAloudText.speakable(translation.text) else { return nil }
            self.init(
                messageId: message.id, text: text, sourceDigest: sourceDigest, language: translation.language)
        } else {
            guard let speakable = ReadAloudText.speakable(message) else { return nil }
            self.init(
                messageId: message.id, text: speakable.text, sourceDigest: sourceDigest,
                languageSample: speakable.languageSample)
        }
        groupIdHex = message.groupIdHex
        senderAccountIdHex = message.senderAccountIdHex
        if message.hasFiniteRetentionExpiry, let expiresAt = message.retentionExpiresAt {
            self.expiresAt = Date(timeIntervalSince1970: TimeInterval(expiresAt))
        }
    }
}

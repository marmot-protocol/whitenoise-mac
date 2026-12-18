import Foundation
import NaturalLanguage

/// What Read Aloud speaks for a message: the words its bubble shows, as `MessageTranslationText`
/// gives them to the translator (Markdown rendered, mentions named, code and math left out), less
/// the URLs and `nostr:` references a voice would only spell out, and never more than
/// `maximumCharacters` of it.
nonisolated enum ReadAloudText {
    /// The most a passage holds. A message is bounded by the protocol, not by what is pleasant to
    /// listen to; past this the passage ends at the last sentence that fits.
    static let maximumCharacters = 12_000

    /// The text to speak, or nil when the message has no words to read: a GIF, a single emoji, or a
    /// body that is only links, mentions and symbols.
    static func speakable(_ message: MessageItem) -> String? {
        guard let text = MessageTranslationText.translatable(message) else { return nil }
        return speakable(text)
    }

    /// `text` without its link tokens and bounded, or nil when nothing with a letter is left.
    static func speakable(_ text: String) -> String? {
        let spoken = withoutLinkTokens(text)
        guard spoken.contains(where: \.isLetter) else { return nil }
        return bounded(spoken)
    }

    /// Each line with its URLs and `nostr:` references dropped, keeping the line breaks that
    /// separate paragraphs. A link ends at its first non-ASCII character, so the words of a
    /// language written without spaces stay when a link runs into them (`このリンクhttps://…を見て`).
    static func withoutLinkTokens(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                // A literal, built where it is used: nothing is stored across isolation domains.
                line.replacing(#/(?i)(?:[a-z][a-z0-9+.\-]*:\/\/|nostr:|www\.)[!-~]*/#, with: " ")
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

/// One message's words as Read Aloud plays them: split into sentences, with the revision they
/// came from, so an edit or a deletion can tell the transport its passage is gone.
nonisolated struct ReadAloudPassage: Equatable, Sendable {
    let messageId: String
    /// `MessageTranslationSource.digest(of:)` of the row's `wireBody` when the passage was built.
    let sourceDigest: String
    let sentences: [String]
    /// The language the voice is chosen for, as a BCP 47 code; nil when it could not be told.
    let language: String?

    /// Nil when `text` has no sentence to read.
    init?(messageId: String, text: String, sourceDigest: String, language: String? = nil) {
        let sentences = ReadAloudText.sentences(in: text)
        guard !sentences.isEmpty else { return nil }
        self.messageId = messageId
        self.sourceDigest = sourceDigest
        self.sentences = sentences
        self.language = language ?? ReadAloudText.dominantLanguage(of: text)
    }
}

/// What the message menu asks Read Aloud to play: the words the bubble shows right now (its
/// translation when one is showing) and the revision they belong to.
nonisolated struct ReadAloudRequest: Equatable, Sendable {
    let messageId: String
    let text: String
    let sourceDigest: String
    /// The language of `text` when it is known without guessing (a translation's target).
    var language: String?
    /// When a disappearing message expires. A menu opened just before then and clicked just after
    /// must not start reading a message that is no longer shown; a passage already playing when
    /// the message expires plays on.
    var expiresAt: Date?
}

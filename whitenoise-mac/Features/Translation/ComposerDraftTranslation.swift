import Foundation

/// The exact composer draft a translation was asked for: which account and chat it goes to, the
/// message an edit replaces, its text, and the mentions picked in it. A translation belongs to one
/// of these; any difference retires it.
nonisolated struct ComposerTranslationDraft: Equatable, Sendable {
    let accountId: String
    let chatId: String
    /// The message being edited, or nil for a new message.
    let editedMessageID: String?
    let text: String
    let mentions: [ComposerMentionSelection]

    /// Whether the two drafts go to the same place, whatever their text.
    func hasSameDestination(as other: ComposerTranslationDraft) -> Bool {
        accountId == other.accountId && chatId == other.chatId && editedMessageID == other.editedMessageID
    }

    /// AppKit ranges index UTF-16, so the text is compared unit by unit, as the composer does.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hasSameDestination(as: rhs) && ComposerEditorText(lhs.text) == ComposerEditorText(rhs.text)
            && lhs.mentions == rhs.mentions
    }
}

/// A finished translation of a draft: the text, the mentions found in it at their new ranges, and
/// the language the framework said it came from.
nonisolated struct ComposerTranslationResult: Equatable, Sendable {
    let text: String
    let mentions: [ComposerMentionSelection]
    let sourceLanguage: Locale.Language?
}

/// What the composer puts in its field when the person chooses the translation: the reviewed text,
/// the mentions still in it, and the draft it replaces (checked again before it is written).
nonisolated struct ComposerTranslationApplication: Equatable, Sendable {
    let draft: ComposerTranslationDraft
    let text: String
    let mentions: [ComposerMentionSelection]
}

/// A draft split into the prose that is translated and the entities that must reach the chat
/// exactly as written: picked mentions, links, `nostr:` references, custom emoji shortcodes, fenced
/// code blocks and inline code. The translation of the prose is put back around the untouched
/// entities. Markdown emphasis (`**bold**`, `_italic_`) is prose: a translator may move or drop its
/// markers, which the person can fix in the editable preview.
nonisolated struct ComposerTranslationPlan: Equatable, Sendable {
    nonisolated enum Piece: Equatable, Sendable {
        case text(String)
        /// Index into `entities`.
        case entity(Int)
    }

    nonisolated struct Entity: Equatable, Sendable {
        let text: String
        /// The mentions this entity holds (the entity itself, or ones inside a code span), with
        /// ranges relative to its start, so they are marked again in the translation.
        let mentions: [ComposerMentionSelection]
    }

    let pieces: [Piece]
    let entities: [Entity]

    init(text: String, mentions: [ComposerMentionSelection]) {
        let ranges = Self.entityRanges(in: text, mentions: mentions)
        let nsText = text as NSString
        var pieces: [Piece] = []
        var entities: [Entity] = []
        var cursor = 0
        for (range, mentions) in ranges {
            if range.location > cursor {
                pieces.append(.text(nsText.substring(with: NSRange(location: cursor, length: range.location - cursor))))
            }
            pieces.append(.entity(entities.count))
            entities.append(Entity(text: nsText.substring(with: range), mentions: mentions))
            cursor = NSMaxRange(range)
        }
        if cursor < nsText.length {
            pieces.append(.text(nsText.substring(from: cursor)))
        }
        self.pieces = pieces
        self.entities = entities
    }

    /// Whether any part of the draft has words to translate.
    var hasTranslatableText: Bool {
        pieces.contains { piece in
            if case .text(let text) = piece { Self.isTranslatable(text) } else { false }
        }
    }

    /// The prose alone, for telling which language the draft is in: a link or a name says nothing.
    var detectionText: String {
        pieces.compactMap { piece in
            if case .text(let text) = piece { text } else { nil }
        }.joined(separator: " ")
    }

    /// The draft with each entity replaced by a numbered placeholder, so the translation keeps its
    /// sentence whole. Nil when the draft already holds placeholder-like text, which could not be
    /// told apart from a placeholder afterwards.
    var maskedText: String? {
        var masked = ""
        for piece in pieces {
            switch piece {
            case .text(let text):
                if text.contains("{") || text.contains("}") { return nil }
                masked += text
            case .entity(let index):
                masked += Self.placeholder(index)
            }
        }
        return masked
    }

    /// Puts the entities back into a translation of `maskedText`. Nil unless every placeholder came
    /// back exactly once and nothing else that looks like one appeared: a link or mention the
    /// translator dropped, doubled or altered is never guessed back into place.
    func restore(_ translation: String, sourceLanguage: Locale.Language?) -> ComposerTranslationResult? {
        guard let pattern = try? NSRegularExpression(pattern: #"\{\s*(\d+)\s*\}"#) else { return nil }
        let nsTranslation = translation as NSString
        let matches = pattern.matches(in: translation, range: NSRange(location: 0, length: nsTranslation.length))
        guard matches.count == entities.count else { return nil }
        var seen = Set<Int>()
        var builder = Builder()
        var cursor = 0
        for match in matches {
            let digits = nsTranslation.substring(with: match.range(at: 1))
            // The exact spelling only: "{ 1 }" or "{01}" means the translator rewrote it.
            guard nsTranslation.substring(with: match.range) == "{\(digits)}", let index = Int(digits),
                entities.indices.contains(index), seen.insert(index).inserted
            else { return nil }
            builder.append(
                nsTranslation.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            builder.append(entities[index])
            cursor = NSMaxRange(match.range)
        }
        builder.append(nsTranslation.substring(from: cursor))
        return ComposerTranslationResult(text: builder.text, mentions: builder.mentions, sourceLanguage: sourceLanguage)
    }

    /// The draft rebuilt from a translation of each text piece, in order, around the untouched
    /// entities. `translations` holds one string per `.text` piece.
    func assemble(_ translations: [String], sourceLanguage: Locale.Language?) -> ComposerTranslationResult {
        var builder = Builder()
        var next = 0
        for piece in pieces {
            switch piece {
            case .text(let original):
                builder.append(next < translations.count ? translations[next] : original)
                next += 1
            case .entity(let index):
                builder.append(entities[index])
            }
        }
        return ComposerTranslationResult(text: builder.text, mentions: builder.mentions, sourceLanguage: sourceLanguage)
    }

    /// The text pieces, in order.
    var textPieces: [String] {
        pieces.compactMap { piece in
            if case .text(let text) = piece { text } else { nil }
        }
    }

    /// The mentions that are still in `text` after the person edited the translation, in the
    /// text's order. Each keeps its range if its name is still there, or else takes the first place
    /// its name appears that no other mention holds, wherever the person moved it. A name they
    /// removed is no longer a mention; the text stays exactly as they left it.
    static func relocate(_ mentions: [ComposerMentionSelection], in text: String) -> [ComposerMentionSelection] {
        let nsText = text as NSString
        var relocated: [ComposerMentionSelection] = []
        func isFree(_ range: NSRange) -> Bool {
            !relocated.contains { NSIntersectionRange($0.range, range).length > 0 }
        }
        for mention in mentions {
            guard (mention.displayText as NSString).length > 0 else { continue }
            let preferred = mention.range
            var range: NSRange?
            if NSMaxRange(preferred) <= nsText.length, nsText.substring(with: preferred) == mention.displayText,
                isFree(preferred)
            {
                range = preferred
            } else {
                var searchStart = 0
                while searchStart < nsText.length {
                    let found = nsText.range(
                        of: mention.displayText, options: [.literal],
                        range: NSRange(location: searchStart, length: nsText.length - searchStart))
                    guard found.location != NSNotFound else { break }
                    if isFree(found) {
                        range = found
                        break
                    }
                    searchStart = found.location + 1
                }
            }
            guard let range else { continue }
            relocated.append(
                ComposerMentionSelection(range: range, displayText: mention.displayText, npub: mention.npub))
        }
        return relocated.sorted { $0.range.location < $1.range.location }
    }

    /// Whether a piece of prose holds anything to translate: a letter. Spaces and punctuation
    /// between two entities stay as they are.
    static func isTranslatable(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    static func placeholder(_ index: Int) -> String { "{\(index)}" }

    // MARK: Entities

    /// Fenced code blocks, then inline code, taken before links so a URL inside one does not split it.
    /// Inline code opens with a run of backticks and closes at the next run of the same length, so
    /// ``` ``a `b` c`` ``` is one span with its single backticks inside.
    private static let codePatterns: [NSRegularExpression] = [
        #"```[\s\S]*?```"#,
        #"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static let entityPatterns: [NSRegularExpression] = [
        // `nostr:` references (NIP-21), which the link detector does not know.
        #"nostr:[a-z0-9]+"#,
        // Custom emoji shortcodes (NIP-30), sent with their images. A name of digits alone
        // (":100:") counts only when no digit touches its colons, so a time ("10:30:00") or a
        // ratio ("1:2:3") stays prose; any other name counts wherever it is.
        #"(?<![0-9]):[0-9]+:(?![0-9])|:[A-Za-z0-9_+\-]*[A-Za-z_+\-][A-Za-z0-9_+\-]*:"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Every entity's range, in order and never overlapping, with the mentions it holds (relative
    /// to its start). Picked mentions win, then code, then links, then the patterns above. A
    /// mention whose range no longer holds its name is left as prose; a code span with a mention in
    /// it is one entity holding that mention, so the translation cannot split or reorder the code.
    private static func entityRanges(
        in text: String, mentions: [ComposerMentionSelection]
    ) -> [(NSRange, [ComposerMentionSelection])] {
        let nsText = text as NSString
        let whole = NSRange(location: 0, length: nsText.length)
        var accepted: [(NSRange, [ComposerMentionSelection])] = []
        func accept(_ range: NSRange, _ mentions: [ComposerMentionSelection] = []) {
            guard range.length > 0, NSMaxRange(range) <= nsText.length,
                !accepted.contains(where: { NSIntersectionRange($0.0, range).length > 0 })
            else { return }
            accepted.append((range, mentions))
        }
        for mention in mentions where NSMaxRange(mention.range) <= nsText.length {
            if nsText.substring(with: mention.range) == mention.displayText {
                accept(mention.range, [mention.moved(by: -mention.range.location)])
            }
        }
        for match in codePatterns.flatMap({ $0.matches(in: text, range: whole) }) {
            // The span takes in every mention it touches, as one entity.
            let inside = accepted.filter { NSIntersectionRange($0.0, match.range).length > 0 }
            let span = inside.reduce(match.range) { NSUnionRange($0, $1.0) }
            // A mention reaching past the span into another one leaves that span to the mention.
            guard
                !accepted.contains(where: { entry in
                    NSIntersectionRange(entry.0, span).length > 0
                        && !inside.contains(where: { NSEqualRanges($0.0, entry.0) })
                })
            else { continue }
            accepted.removeAll { entry in inside.contains { NSEqualRanges($0.0, entry.0) } }
            let held = inside.flatMap { entry in entry.1.map { $0.moved(by: entry.0.location - span.location) } }
            accept(span, held.sorted { $0.range.location < $1.range.location })
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, range: whole) {
                accept(match.range)
            }
        }
        for pattern in entityPatterns {
            for match in pattern.matches(in: text, range: whole) {
                accept(match.range)
            }
        }
        return accepted.sorted { $0.0.location < $1.0.location }
    }

    /// Builds the translated text, noting where each mention lands in it (UTF-16, as AppKit counts).
    private nonisolated struct Builder {
        var text = ""
        var mentions: [ComposerMentionSelection] = []
        private var length = 0

        mutating func append(_ string: String) {
            text += string
            length += (string as NSString).length
        }

        mutating func append(_ entity: Entity) {
            mentions += entity.mentions.map { $0.moved(by: length) }
            append(entity.text)
        }
    }
}

/// How one draft is translated: whole, with numbered placeholders standing in for its entities, so
/// the sentence keeps its sense; and piece by piece around them when the translator did not hand
/// the placeholders back intact, so a link or mention is never lost or altered.
@MainActor
enum ComposerDraftTranslator {
    enum Outcome: Equatable {
        case translated(ComposerTranslationResult)
        case failed(MessageTranslationFailure)
    }

    /// Nil when the task was cancelled part way, so the request can run again.
    static func translate(
        _ plan: ComposerTranslationPlan,
        into target: Locale.Language,
        sourceLanguage: Locale.Language?,
        using translator: some MessageTranslating
    ) async -> Outcome? {
        guard plan.hasTranslatableText else { return .failed(.unidentifiedLanguage) }
        if let masked = plan.maskedText {
            switch await MessageTranslationViewModel.translate(masked, into: target, using: translator) {
            case nil:
                return nil
            case .translated(let text, let detected):
                if let result = plan.restore(text, sourceLanguage: detected ?? sourceLanguage) {
                    return .translated(result)
                }
            // The placeholders did not survive: translate around them instead, below.
            case .failed(let failure):
                // The fallback is only for lost placeholders; a failure here would repeat piecewise.
                return .failed(failure)
            case .queued, .translating, .showingOriginal:
                return .failed(.failed)
            }
        }
        var translations: [String] = []
        var detected = sourceLanguage
        // A preview of the draft with nothing translated would only repeat it.
        var translatedAny = false
        for piece in plan.textPieces {
            guard ComposerTranslationPlan.isTranslatable(piece) else {
                translations.append(piece)
                continue
            }
            let (leading, core, trailing) = split(piece)
            do {
                let output = try await translator.translate(core)
                if Task.isCancelled { return nil }
                // A piece already in the target (a mixed draft) stays as written, and says nothing
                // about where the rest came from.
                if let source = output.sourceLanguage, MessageLanguageDetection.isSameLanguage(source, target) {
                    translations.append(piece)
                    continue
                }
                detected = detected ?? output.sourceLanguage
                translations.append(leading + output.text + trailing)
                translatedAny = true
            } catch {
                if Task.isCancelled { return nil }
                switch MessageTranslatorError(error) {
                case .unsupportedLanguagePairing: return .failed(.unsupportedPair(source: detected))
                case .unableToIdentifyLanguage, .nothingToTranslate: translations.append(piece)
                case .other: return .failed(.failed)
                }
            }
        }
        guard translatedAny else { return .failed(.unidentifiedLanguage) }
        return .translated(plan.assemble(translations, sourceLanguage: detected))
    }

    /// A piece's surrounding whitespace, kept as written around its translation.
    private static func split(_ piece: String) -> (String, String, String) {
        let scalars = piece.unicodeScalars
        let isSpace: (Unicode.Scalar) -> Bool = { CharacterSet.whitespacesAndNewlines.contains($0) }
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
            let last = scalars.lastIndex(where: { !isSpace($0) })
        else { return (piece, "", "") }
        let leading = String(scalars[scalars.startIndex..<first])
        let core = String(scalars[first...last])
        let trailing = String(scalars[scalars.index(after: last)...])
        return (leading, core, trailing)
    }
}

extension ComposerMentionSelection {
    /// The same mention, `offset` UTF-16 units further along.
    nonisolated fileprivate func moved(by offset: Int) -> ComposerMentionSelection {
        ComposerMentionSelection(
            range: NSRange(location: range.location + offset, length: range.length),
            displayText: displayText, npub: npub)
    }
}

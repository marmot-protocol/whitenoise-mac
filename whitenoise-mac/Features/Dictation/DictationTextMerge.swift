import Foundation

/// Joins dictated text onto the existing draft. Dictation never replaces what was typed: the
/// words land after it, separated the way the script expects.
nonisolated enum DictationTextMerge {
    static func merged(draft: String, transcript: String) -> String {
        let dictated = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dictated.isEmpty else { return draft }
        guard let last = draft.last else { return dictated }
        if last.isWhitespace || !needsSeparator(after: last, before: dictated) {
            return draft + dictated
        }
        return draft + " " + dictated
    }

    /// The words to put in place of `range` in `draft` — the caret dictation started from — with the
    /// spaces the script expects on either side, so "the entrance" with the caret after "the "
    /// takes "north" as "north " and reads "the north entrance". Nil when nothing was heard or the
    /// range is not inside the draft.
    static func insertion(of transcript: String, into draft: String, replacing range: NSRange) -> String? {
        let dictated = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = draft as NSString
        guard !dictated.isEmpty, range.location != NSNotFound, NSMaxRange(range) <= text.length else { return nil }
        let prefix = text.substring(to: range.location)
        let before = prefix.last
        let after = text.substring(from: NSMaxRange(range)).first
        var result = dictated
        if let before, !before.isWhitespace, !isOpeningPunctuation(before, after: prefix.dropLast()),
            needsSeparator(after: before, before: dictated)
        {
            result = " " + result
        }
        if let after, !after.isWhitespace, !after.isPunctuation || isOpeningPunctuation(after, after: prefix[...]),
            let last = dictated.last,
            needsSeparator(after: last, before: String(after))
        {
            result += " "
        }
        return result
    }

    private static func isOpeningPunctuation(_ character: Character, after prefix: Substring) -> Bool {
        // The same high mark opens “English” quotes and closes „German“ or „Czech“ quotes.
        // A low opening mark in this paragraph keeps its high closing mark next to the words.
        if character == "“" || character == "‘" {
            let lowOpening: Character = character == "“" ? "„" : "‚"
            let highClosing: Character = character == "“" ? "”" : "’"
            let previousMark = prefix.indices.last { index in
                let mark = prefix[index]
                if mark == "’", prefix[..<index].last?.isLetter == true,
                    prefix[prefix.index(after: index)...].first?.isLetter == true
                {
                    // The mark inside geht’s is an apostrophe, not the end of ‚Wie geht’s‘.
                    return false
                }
                return mark == lowOpening || mark == character || mark == highClosing || mark.isNewline
            }
            return previousMark.map { prefix[$0] } != lowOpening
        }
        return switch character.unicodeScalars.first?.properties.generalCategory {
        case .openPunctuation, .initialPunctuation: true
        default: false
        }
    }

    /// Scripts written without spaces (Chinese, Japanese) join directly.
    private static func needsSeparator(after last: Character, before dictated: String) -> Bool {
        guard let first = dictated.first else { return false }
        return !(isUnspacedScript(last) && isUnspacedScript(first))
    }

    private static func isUnspacedScript(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF:
                true
            default:
                false
            }
        }
    }
}

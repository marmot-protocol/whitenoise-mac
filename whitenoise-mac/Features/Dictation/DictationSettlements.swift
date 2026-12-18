import Foundation

/// The dictations whose conversation went away while their last words were still settling, for
/// one account. The microphone is already back by then, so another chat can start a new take
/// while these finish; each one lands in the draft it was spoken into, never the editor on
/// screen.
///
/// The wait is bounded by the recognizer: a session's `finish` gives up after
/// `SpeechAnalyzerPipeline.finishTimeout` (4 seconds) and returns what it heard as incomplete.
/// Retiring the account (`AccountScope.cancelAll`) retires every one still pending: none of them
/// writes anything afterwards, and no later one is accepted.
@MainActor
final class DictationSettlements {
    private var retirements: [ObjectIdentifier: () -> Void] = [:]
    private var isRetired = false

    /// How many dictations are still settling.
    var pendingCount: Int { retirements.count }

    /// Takes over a settling dictation, identified by `token`. False once the account is retired,
    /// in which case the caller discards the dictation instead.
    func adopt(_ token: AnyObject, retire: @escaping () -> Void) -> Bool {
        guard !isRetired else { return false }
        retirements[ObjectIdentifier(token)] = retire
        return true
    }

    /// The dictation for `token` has its result. True when it may still deliver it: it was adopted
    /// and has not been retired.
    func settle(_ token: AnyObject) -> Bool {
        retirements.removeValue(forKey: ObjectIdentifier(token)) != nil
    }

    /// The account is going away: every pending dictation is discarded, and later ones too.
    func retireAll() {
        isRetired = true
        let pending = Array(retirements.values)
        retirements.removeAll()
        for retire in pending { retire() }
    }
}

/// Lands a dictation's final words in a draft that is no longer in the editor: the person stopped
/// dictating in one chat and moved to another before recognition finished.
nonisolated enum DictationDraftSettlement {
    nonisolated struct Outcome: Equatable {
        var text: String
        var mentions: [ComposerMentionSelection]
    }

    /// The draft with `transcript` in place of what dictation last wrote into it, or nil when the
    /// draft has changed since (`storedDraft` is not `expectedDraft`). A changed draft is left as
    /// it is: the words written so far stay there for the person to review, and nothing is sent.
    ///
    /// - Parameters:
    ///   - base: The draft when dictation started.
    ///   - range: The caret or selection, in `base`, the words replace.
    ///   - writtenLength: How much of the draft, from `range.location`, holds dictated words now.
    ///   - expectedDraft: The draft as dictation's last write left it.
    ///   - storedDraft: The draft as it is now.
    ///   - mentions: The draft's mentions now; those after the dictated words move with them.
    ///   - originalMentions: The mentions when dictation started, put back when nothing was heard.
    static func settle(
        _ transcript: String,
        base: String,
        range: NSRange,
        writtenLength: Int,
        expectedDraft: String,
        storedDraft: String,
        mentions: [ComposerMentionSelection],
        originalMentions: [ComposerMentionSelection]
    ) -> Outcome? {
        guard storedDraft.utf16.elementsEqual(expectedDraft.utf16) else { return nil }
        let stored = storedDraft as NSString
        let written = NSRange(location: range.location, length: writtenLength)
        guard range.location != NSNotFound, NSMaxRange(written) <= stored.length,
            NSMaxRange(range) <= (base as NSString).length
        else { return nil }
        let dictated = DictationTextMerge.insertion(of: transcript, into: base, replacing: range)
        let words = dictated ?? (base as NSString).substring(with: range)
        let text = stored.replacingCharacters(in: written, with: words)
        guard dictated != nil else { return Outcome(text: text, mentions: originalMentions) }
        let delta = (words as NSString).length - written.length
        let moved = mentions.compactMap { mention -> ComposerMentionSelection? in
            if mention.location >= NSMaxRange(written) {
                return ComposerMentionSelection(
                    range: NSRange(location: mention.location + delta, length: mention.length),
                    displayText: mention.displayText, npub: mention.npub)
            }
            return NSMaxRange(mention.range) <= written.location ? mention : nil
        }
        return Outcome(text: text, mentions: moved)
    }
}

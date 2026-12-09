import Foundation
import Testing

@testable import whitenoise_mac

struct DictationValueTests {
    @Test func aFinalResultSettlesTheGuess() {
        var transcript = DictationTranscript()
        transcript.apply("hel", isFinal: false)
        #expect(transcript.text == "hel")
        transcript.apply("hello ", isFinal: true)
        #expect(transcript.text == "hello ")
        transcript.apply("wor", isFinal: false)
        #expect(transcript.finalized == "hello ")
        #expect(transcript.volatile == "wor")
        #expect(!transcript.isEmpty)
        #expect(DictationTranscript(finalized: " ", volatile: "\n").isEmpty)
    }

    @Test func dictatedWordsJoinTheDraft() {
        #expect(DictationTextMerge.merged(draft: "", transcript: " hello ") == "hello")
        #expect(DictationTextMerge.merged(draft: "Hi", transcript: "there") == "Hi there")
        #expect(DictationTextMerge.merged(draft: "Hi ", transcript: "there") == "Hi there")
        #expect(DictationTextMerge.merged(draft: "Hi", transcript: "   ") == "Hi")
        #expect(DictationTextMerge.merged(draft: "你好", transcript: "世界") == "你好世界")
        #expect(DictationTextMerge.merged(draft: "你好", transcript: "world") == "你好 world")
    }

    @Test func dictatedWordsGoInAtTheCaretWithTheSpacesAround() {
        // "the |entrance": the words go between, spaced on both sides.
        #expect(
            DictationTextMerge.insertion(of: "north", into: "the entrance", replacing: NSRange(location: 4, length: 0))
                == "north ")
        // "the| entrance": a space before, none needed after.
        #expect(
            DictationTextMerge.insertion(of: "north", into: "the entrance", replacing: NSRange(location: 3, length: 0))
                == " north")
        // Before punctuation no trailing space; a selection is replaced.
        #expect(
            DictationTextMerge.insertion(of: "gate", into: "Open the door.", replacing: NSRange(location: 9, length: 4))
                == "gate")
        // Unspaced scripts join directly; nothing heard or a stale range inserts nothing.
        #expect(DictationTextMerge.insertion(of: "世界", into: "你好吗", replacing: NSRange(location: 2, length: 0)) == "世界")
        #expect(DictationTextMerge.insertion(of: "  ", into: "Hi", replacing: NSRange(location: 2, length: 0)) == nil)
        #expect(
            DictationTextMerge.insertion(of: "there", into: "Hi", replacing: NSRange(location: 5, length: 0)) == nil)
    }

    @Test func replacingTheRestOfAnElidedWordKeepsItsApostrophe() {
        for draft in ["l’ancienne", "l'ancienne"] {
            let range = NSRange(location: 2, length: 8)
            #expect(DictationTextMerge.insertion(of: "école", into: draft, replacing: range) == "école")
        }
    }

    @Test func dictatedWordsRespectOpeningAndClosingPunctuationAtTheCaret() {
        for (draft, caret, dictated, expected) in [
            ("Meet ()", 6, "Alice", "Meet (Alice)"),
            ("Meet (near the gate)", 5, "outside", "Meet outside (near the gate)"),
            ("Meet “”", 6, "Alice", "Meet “Alice”"),
            ("Meet “later”", 5, "again", "Meet again “later”"),
            ("„Hallo“", 7, "Welt", "„Hallo“ Welt"),
            ("„Hallo “", 7, "Welt", "„Hallo Welt“"),
            ("‚Ahoj‘", 6, "světe", "‚Ahoj‘ světe"),
            ("‚Wie geht’s‘", 12, "Welt", "‚Wie geht’s‘ Welt"),
            ("‚James’ Buch‘", 13, "lesen", "‚James’ Buch‘ lesen"),
            ("‚James’ Buch ‘", 13, "lesen", "‚James’ Buch lesen‘"),
        ] {
            let range = NSRange(location: caret, length: 0)
            let inserted = DictationTextMerge.insertion(of: dictated, into: draft, replacing: range)
            #expect(inserted.map { (draft as NSString).replacingCharacters(in: range, with: $0) } == expected)
        }
    }

    @Test func preferredLanguagesComeBeforeKeyboardsAndRepeatsAreDropped() {
        let candidates = DictationLocalePolicy.candidateIdentifiers(
            preferredLanguages: ["es-CL", "en-US"],
            keyboardLanguages: ["en_US", "emoji", "de", "es-cl", ""]
        )
        #expect(candidates == ["es-CL", "en-US", "de"])
    }

    @Test func onlyAModelStillMissingAfterADownloadFailed() {
        #expect(DictationModelStatus.afterInstallAttempt(.notInstalled) == .failed)
        #expect(DictationModelStatus.afterInstallAttempt(.downloading) == .downloading)
        #expect(DictationModelStatus.afterInstallAttempt(.ready) == .ready)
        #expect(DictationModelStatus.failed.offersDownload)
        #expect(DictationModelStatus.notInstalled.offersDownload)
        #expect(!DictationModelStatus.ready.offersDownload)
    }

    @MainActor
    @Test func thePreferenceIsOnUntilTurnedOff() throws {
        let suite = "dictation-preference-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preference = DictationPreference(defaults: defaults)
        #expect(preference.isEnabled)
        preference.setEnabled(false)
        #expect(!DictationPreference(defaults: defaults).isEnabled)
        preference.reset()
        #expect(preference.isEnabled)
        #expect(DictationPreference(defaults: defaults).isEnabled)
    }

    @Test func everyNoticeHasCopy() {
        let notices: [DictationNotice] = [.failed("Nope."), .microphoneDenied, .modelDownloading, .stoppedEarly]
        for notice in notices {
            #expect(!notice.message.isEmpty)
        }
        #expect(DictationNotice.microphoneSettingsURL?.scheme == "x-apple.systempreferences")
        #expect(
            DictationNotice(startError: DictationFailure.startFailed)
                == .failed(
                    DictationFailure.startFailed.errorDescription ?? ""))
        #expect(DictationNotice(startError: URLError(.unknown)) != nil)
    }

    @Test func everyFailureHasCopy() {
        let failures: [DictationFailure] = [.permissionDenied, .unsupportedLanguage, .modelDownloading, .startFailed]
        for failure in failures {
            #expect(failure.errorDescription?.isEmpty == false)
        }
    }
}

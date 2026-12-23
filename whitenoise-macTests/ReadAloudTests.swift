//
//  ReadAloudTests.swift
//  whitenoise-macTests
//
//  Read Aloud (#1332): the speakable text, sentence passages, voice choice, the per-conversation
//  transport and its stale-source checks, the playback focus it shares with voice messages, and
//  the message menu gate. Every utterance goes through `FakeReadAloudSpeaker`; the system
//  synthesizer never runs in the test host.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
private final class FakeReadAloudSpeaker: ReadAloudSpeaking {
    var onUtteranceFinished: ((Int) -> Void)?
    private(set) var spoken: [(text: String, voice: String?, token: Int)] = []
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var stopCount = 0

    var lastText: String? { spoken.last?.text }

    func speak(_ text: String, voiceIdentifier: String?, token: Int) {
        spoken.append((text, voiceIdentifier, token))
    }

    func pause() { pauseCount += 1 }
    func resume() { resumeCount += 1 }
    func stop() { stopCount += 1 }

    /// The last utterance finishes on its own, as the synthesizer's delegate reports it.
    func finishLast() {
        guard let token = spoken.last?.token else { return }
        onUtteranceFinished?(token)
    }

    func finish(token: Int) {
        onUtteranceFinished?(token)
    }
}

@MainActor
private final class ReadAloudSources {
    var sources: [String: MessageTranslationSource] = [:]

    func set(_ messageId: String, plaintext: String, isDeleted: Bool = false) {
        sources[messageId] = MessageTranslationSource(plaintext: plaintext, isDeleted: isDeleted)
    }
}

@MainActor
private final class MicrophoneState {
    var isBusy = false
}

@MainActor
struct ReadAloudTests {
    private static let passageText = "First sentence here. Second one follows. Third ends it."
    private static let englishVoice = ReadAloudVoice(identifier: "en.voice", language: "en-US")

    private func makeModel(
        voices: [ReadAloudVoice] = [Self.englishVoice],
        focus: MessagePlaybackFocus? = nil,
        now: Date = Date(timeIntervalSince1970: 1_800_000_000),
        microphone: MicrophoneState? = nil
    ) -> (ReadAloudViewModel, FakeReadAloudSpeaker, ReadAloudSources) {
        let speaker = FakeReadAloudSpeaker()
        let sources = ReadAloudSources()
        let model = ReadAloudViewModel(
            source: { sources.sources[$0] },
            playbackFocus: focus,
            voices: { voices },
            preferredLanguages: { ["en-US"] },
            makeSpeaker: { speaker },
            now: { now },
            isMicrophoneBusy: { microphone?.isBusy ?? false }
        )
        return (model, speaker, sources)
    }

    private func request(
        id: String = "m1", text: String = Self.passageText, language: String? = "en"
    ) -> ReadAloudRequest {
        ReadAloudRequest(
            messageId: id, text: text, sourceDigest: MessageTranslationSource.digest(of: text), language: language)
    }

    private func message(
        id: String = "m1",
        body: String = Self.passageText,
        isOutgoing: Bool = false,
        isDeleted: Bool = false,
        retentionSeconds: UInt64? = nil,
        retentionExpiresAt: UInt64? = nil
    ) -> MessageItem {
        MessageItem(
            id: id,
            groupIdHex: "group",
            retentionSeconds: retentionSeconds,
            retentionExpiresAt: retentionExpiresAt,
            senderAccountIdHex: isOutgoing ? "self" : "alice",
            senderName: isOutgoing ? "Me" : "Alice",
            body: body,
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isDeleted: isDeleted,
            isOutgoing: isOutgoing
        )
    }

    // MARK: Text

    @Test func sentencesSplitWithinAndAcrossParagraphs() {
        let sentences = ReadAloudText.sentences(in: "A heading\nOne. Two? Three!\n\n— \nLast line")
        #expect(sentences == ["A heading", "One.", "Two?", "Three!", "Last line"])
    }

    @Test func linksAreReadAsTheirHost() {
        let text = ReadAloudText.speakable("See https://example.com/a?b=c and nostr:npub1abc now\nwww.example.org")
        #expect(text == "See example.com and now\nexample.org")
        #expect(ReadAloudText.speakable("See www.example.com now") == "See example.com now")
        #expect(ReadAloudText.speakable("Open https://WWW.Example.com:8080/x please") == "Open Example.com please")
        #expect(ReadAloudText.speakable("See https://my_site.example.com/x now") == "See my_site.example.com now")
        #expect(ReadAloudText.speakable("Try https://192.168.0.1/admin") == "Try 192.168.0.1")
    }

    @Test func aLinkWithNoHostToNameIsDropped() {
        #expect(ReadAloudText.speakable("Open file:///Users/me/a.txt now") == "Open now")
        #expect(ReadAloudText.speakable("Open http://localhost:3000 now") == "Open now")
    }

    @Test func aMessageThatIsOnlyLinksHasNothingToRead() {
        #expect(ReadAloudText.speakable("https://example.com") == nil)
        #expect(ReadAloudText.speakable("www.example.com https://example.org/a nostr:npub1abc") == nil)
    }

    @Test func wordsRunningIntoALinkAreStillRead() {
        #expect(ReadAloudText.speakable("このリンクhttps://example.com/aを見て") == "このリンク example.com を見て")
        #expect(ReadAloudText.speakable("見てwww.example.org") == "見て example.org")
        #expect(ReadAloudText.speakable("Mira:https://example.com") == "Mira: example.com")
    }

    @Test func internationalizedHostsAreReadWhole() {
        #expect(ReadAloudText.speakable("See https://例え.jp/a?b=c now") == "See 例え.jp now")
        #expect(ReadAloudText.speakable("Lies https://bücher.de/x heute") == "Lies bücher.de heute")
        #expect(ReadAloudText.speakable("Смотри www.пример.рф там") == "Смотри пример.рф там")
        #expect(ReadAloudText.speakable("https://例え.テスト を見て") == "例え.テスト を見て")
        // The host goes with its link, and the prose it runs into stays.
        #expect(ReadAloudText.speakable("このリンクhttps://例え.jpを見て") == "このリンク 例え.jp を見て")
    }

    @Test func punctuationAfterALinkIsKept() {
        let text = ReadAloudText.speakable("Visit https://example.com. Then go home.")
        #expect(text.map(ReadAloudText.sentences(in:)) == ["Visit example.com.", "Then go home."])
        #expect(ReadAloudText.speakable("Seen it (on www.example.com/a?b=c)?") == "Seen it (on example.com)?")
        #expect(ReadAloudText.speakable("https://example.com.") == nil)
    }

    @Test func aLinkIsNamedByTheHostItOpensNotItsUserInfo() {
        #expect(ReadAloudText.speakable("See https://paypal.com@evil.com/x now") == "See evil.com now")
        #expect(ReadAloudText.speakable("See https://john.doe:secret@example.com/x now") == "See example.com now")
        #expect(ReadAloudText.speakable("See https://a@paypal.com@evil.com now") == "See evil.com now")
        // An `@` past the host is not user info.
        #expect(ReadAloudText.speakable("See https://example.com/@user/x now") == "See example.com now")
        #expect(ReadAloudText.speakable("See https://evil.com#@paypal.com now") == "See evil.com now")
        #expect(ReadAloudText.speakable("See https://evil.com?@paypal.com now") == "See evil.com now")
        #expect(ReadAloudText.speakable(#"See https://evil.com\@paypal.com now"#) == "See evil.com now")
        // With no host to name, the user info is not read in its place.
        #expect(ReadAloudText.speakable("See https://paypal.com@localhost/x now") == "See now")
    }

    @Test func wordsBetweenTwoLinksWithoutSpacesAreRead() {
        #expect(ReadAloudText.speakable("https://example.comとwww.example.org") == "example.com と example.org")
        #expect(
            ReadAloudText.speakable("見てhttps://example.comとwww.example.orgです")
                == "見て example.com と example.org です")
        #expect(ReadAloudText.speakable("See https://awww.example.com now") == "See awww.example.com now")
    }

    @Test func aLongMessageIsBoundedAtASentence() {
        let sentence = "This sentence is exactly as long as it needs to be. "
        let text = String(repeating: sentence, count: 400)
        let bounded = ReadAloudText.bounded(text, limit: 500)
        #expect(bounded.count <= 500)
        #expect(bounded.hasSuffix("needs to be."))
    }

    @Test func aPassageNeedsASentence() {
        #expect(ReadAloudPassage(messageId: "m1", text: "   \n …", sourceDigest: "d") == nil)
        let passage = ReadAloudPassage(messageId: "m1", text: Self.passageText, sourceDigest: "d", language: "en")
        #expect(passage?.sentences.count == 3)
    }

    @Test func aShortOrAmbiguousMessageKeepsTheReadersVoice() {
        // Alone, the recognizer calls "ok" Polish and "Hi" Catalan.
        #expect(ReadAloudText.dominantLanguage(of: "ok") == nil)
        #expect(ReadAloudText.dominantLanguage(of: "Hi") == nil)
        #expect(ReadAloudText.dominantLanguage(of: "Gracias por todo, nos vemos mañana") == "es")
        #expect(ReadAloudText.dominantLanguage(of: "今日は良い天気ですね") == "ja")

        let (model, speaker, _) = makeModel()
        model.start(request(text: "ok", language: nil))
        #expect(model.notice == nil)
        #expect(speaker.spoken.first?.voice == "en.voice")
    }

    @Test func aLinksHostDoesNotDecideTheLanguage() throws {
        let speakable = try #require(ReadAloudText.speakable(message(body: "Mira www.lanacion.com.ar")))
        let passage = ReadAloudPassage(
            messageId: "m1", text: speakable.text, sourceDigest: "d", languageSample: speakable.languageSample)
        #expect(passage?.language == nil)
        #expect(passage?.sentences == ["Mira lanacion.com.ar"])

        // The words around a link still tell the language.
        let spanish = try #require(
            ReadAloudText.speakable(message(body: "Gracias por todo, nos vemos mañana https://www.nytimes.com/a")))
        #expect(ReadAloudText.dominantLanguage(of: spanish.languageSample) == "es")
    }

    @Test func aShortMessageWithALinkIsReadInTheReadersVoice() {
        // The recognizer calls the first Romanian and the others Portuguese when it sees the host.
        for body in [
            "Mira www.lanacion.com.ar", "Guarda https://www.theguardian.com/uk", "See https://www.elpais.com",
        ] {
            let (model, speaker, _) = makeModel(voices: [
                Self.englishVoice, ReadAloudVoice(identifier: "ro.voice", language: "ro-RO"),
                ReadAloudVoice(identifier: "pt.voice", language: "pt-PT"),
            ])
            MessageRowAction.readAloudAction(for: message(body: body), readAloud: model)?.run()
            #expect(speaker.spoken.first?.voice == "en.voice")
        }
    }

    // MARK: Voices

    @Test func aVoiceInTheMessagesLanguageIsPreferredInTheReadersRegion() {
        let voices = [
            ReadAloudVoice(identifier: "es-ES", language: "es-ES", quality: 2),
            ReadAloudVoice(identifier: "es-MX", language: "es-MX", quality: 1),
            Self.englishVoice,
        ]
        #expect(
            ReadAloudVoiceResolver.choose(for: "es", preferredLanguages: ["es-MX", "en-US"], voices: voices)
                == .matched(identifier: "es-MX"))
        #expect(
            ReadAloudVoiceResolver.choose(for: "es", preferredLanguages: ["en-US"], voices: voices)
                == .matched(identifier: "es-ES"))
    }

    @Test func aMissingLanguageFallsBackToTheReadersVoice() {
        let voices = [ReadAloudVoice(identifier: "fr", language: "fr-FR"), Self.englishVoice]
        #expect(
            ReadAloudVoiceResolver.choose(for: "ja", preferredLanguages: ["en-US"], voices: voices)
                == .fallback(identifier: "en.voice"))
        #expect(
            ReadAloudVoiceResolver.choose(for: nil, preferredLanguages: ["en-US"], voices: voices)
                == .matched(identifier: "en.voice"))
        #expect(ReadAloudVoiceResolver.choose(for: "en", preferredLanguages: ["en"], voices: []) == .unavailable)
    }

    @Test func noInstalledVoiceShowsTheRecoveryNoticeAndReadsNothing() {
        let (model, speaker, _) = makeModel(voices: [])
        model.start(request())
        #expect(model.notice == .noVoice)
        #expect(model.notice?.opensVoiceSettings == true)
        #expect(!model.isActive)
        #expect(speaker.spoken.isEmpty)
    }

    @Test func aFallbackVoiceReadsAndSaysSo() {
        let (model, speaker, _) = makeModel()
        model.start(request(language: "ja"))
        #expect(model.notice == .fallbackVoice)
        #expect(model.isPlaying)
        #expect(speaker.spoken.first?.voice == "en.voice")
        // The notice is about the passage, so it goes when the passage ends.
        speaker.finishLast()
        speaker.finishLast()
        speaker.finishLast()
        #expect(!model.isActive)
        #expect(model.notice == nil)

        model.start(request(language: "ja"))
        model.stop()
        #expect(model.notice == nil)
    }

    // MARK: Transport

    @Test func readsEverySentenceThenStopsWithoutStartingOver() {
        let (model, speaker, _) = makeModel()
        model.start(request())
        #expect(speaker.lastText == "First sentence here.")
        speaker.finishLast()
        #expect(speaker.lastText == "Second one follows.")
        speaker.finishLast()
        #expect(speaker.lastText == "Third ends it.")
        speaker.finishLast()
        #expect(!model.isActive)
        #expect(speaker.spoken.count == 3)
        // A late finish for an utterance already done does nothing.
        speaker.finish(token: 1)
        #expect(speaker.spoken.count == 3)
    }

    @Test func pauseAndResumeKeepThePlace() {
        let (model, speaker, _) = makeModel()
        model.start(request())
        model.togglePause()
        #expect(model.phase == .paused)
        #expect(speaker.pauseCount == 1)
        model.togglePause()
        #expect(model.isPlaying)
        #expect(speaker.resumeCount == 1)
        #expect(speaker.spoken.count == 1)
    }

    @Test func seekingMovesBySentenceAndIgnoresTheStoppedUtterance() {
        let (model, speaker, _) = makeModel()
        model.start(request())
        let firstToken = speaker.spoken[0].token
        model.nextSentence()
        #expect(model.sentenceIndex == 1)
        #expect(speaker.lastText == "Second one follows.")
        // The stopped first sentence reporting late must not skip a sentence.
        speaker.finish(token: firstToken)
        #expect(model.sentenceIndex == 1)
        model.previousSentence()
        #expect(model.sentenceIndex == 0)
        #expect(speaker.lastText == "First sentence here.")
        #expect(!model.canGoToPreviousSentence)
    }

    @Test func seekingWhilePausedWaitsForResume() {
        let (model, speaker, _) = makeModel()
        model.start(request())
        model.pause()
        model.nextSentence()
        model.nextSentence()
        #expect(model.sentenceIndex == 2)
        #expect(speaker.spoken.count == 1)
        #expect(!model.canGoToNextSentence)
        model.resume()
        #expect(speaker.lastText == "Third ends it.")
        #expect(speaker.resumeCount == 0)
    }

    @Test func stopEndsThePassage() {
        let (model, speaker, _) = makeModel()
        model.start(request())
        model.stop()
        #expect(!model.isActive)
        #expect(speaker.stopCount == 1)
        model.resume()
        #expect(speaker.spoken.count == 1)
    }

    // MARK: Source

    @Test func anEditOrDeletionStopsThePassage() {
        let (model, speaker, sources) = makeModel()
        sources.set("m1", plaintext: Self.passageText)
        model.start(request())
        model.reconcile()
        #expect(model.isActive)

        sources.set("m1", plaintext: "Edited text.")
        model.reconcile()
        #expect(!model.isActive)
        #expect(model.notice == .sourceUnavailable)
        #expect(speaker.stopCount == 1)

        sources.set("m2", plaintext: Self.passageText)
        model.start(request(id: "m2"))
        model.pause()
        sources.set("m2", plaintext: Self.passageText, isDeleted: true)
        model.reconcile()
        #expect(!model.isActive)
    }

    @Test func aMessageScrolledOutOfTheWindowKeepsPlaying() {
        let (model, _, sources) = makeModel()
        sources.set("m1", plaintext: Self.passageText)
        model.start(request())
        sources.sources["m1"] = nil
        model.reconcile()
        #expect(model.isPlaying)
    }

    @Test func aRequestForAStaleRevisionReadsNothing() {
        let (model, speaker, sources) = makeModel()
        sources.set("m1", plaintext: "Newer revision.")
        model.start(request())
        #expect(!model.isActive)
        #expect(model.notice == .sourceUnavailable)
        #expect(speaker.spoken.isEmpty)
    }

    @Test func anExpiredDisappearingMessageIsNotStarted() {
        let (model, speaker, _) = makeModel(now: Date(timeIntervalSince1970: 1_800_000_100))
        // The window still holds the row: only its expiry says it is gone.
        let expired = message(retentionSeconds: 60, retentionExpiresAt: 1_800_000_060)
        let action = MessageRowAction.readAloudAction(for: expired, readAloud: model)
        #expect(action != nil)
        action?.run()
        #expect(!model.isActive)
        #expect(model.notice == .sourceUnavailable)
        #expect(speaker.spoken.isEmpty)
    }

    @Test func aDisappearingMessageNotYetExpiredReadsNormally() {
        let (model, speaker, _) = makeModel(now: Date(timeIntervalSince1970: 1_800_000_000))
        let message = message(retentionSeconds: 3_600, retentionExpiresAt: 1_800_003_600)
        MessageRowAction.readAloudAction(for: message, readAloud: model)?.run()
        #expect(model.isPlaying)
        #expect(model.notice == nil)
        #expect(speaker.spoken.first?.text == "First sentence here.")
    }

    @Test func leavingTheConversationEndsReading() {
        let (model, speaker, _) = makeModel()
        model.start(request(language: "ja"))
        model.end()
        #expect(!model.isActive)
        #expect(model.notice == nil)
        #expect(speaker.stopCount == 1)
    }

    @Test func switchingAccountsStopsAPausedPassage() {
        let speaker = FakeReadAloudSpeaker()
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: FakeMarmotRuntime(accounts: []),
            makeReadAloudSpeaker: { speaker },
            readAloudVoices: { [Self.englishVoice] }
        )
        model.readAloud.start(request())
        model.readAloud.pause()
        model.stop()
        #expect(!model.readAloud.isActive)
        #expect(speaker.stopCount == 1)
    }

    // MARK: Playback focus

    @Test func aVoiceMessagePausesReadingAndReadingStopsTheVoiceMessage() {
        let focus = MessagePlaybackFocus()
        let (model, speaker, _) = makeModel(focus: focus)
        var voiceNoteStops = 0
        model.start(request())

        let voiceNote = focus.claim { voiceNoteStops += 1 }
        #expect(model.phase == .paused)
        #expect(model.isActive)
        #expect(speaker.pauseCount == 1)

        model.resume()
        #expect(voiceNoteStops == 1)
        #expect(!focus.holds(voiceNote))
        #expect(model.isPlaying)
    }

    @Test func releasingAfterAnotherClaimLeavesTheNewHolder() {
        let focus = MessagePlaybackFocus()
        let first = focus.claim {}
        let second = focus.claim {}
        focus.release(first)
        #expect(focus.holds(second))
        focus.release(second)
        #expect(!focus.holds(second))
    }

    // MARK: Microphone

    @Test func aBusyMicrophoneKeepsAPausedPassagePausedUntilCaptureEnds() {
        let microphone = MicrophoneState()
        let (model, speaker, _) = makeModel(microphone: microphone)
        model.start(request())
        // Recording or dictation pauses the passage as it starts.
        model.pause()
        microphone.isBusy = true

        model.resume()
        model.togglePause()
        #expect(model.phase == .paused)
        #expect(!model.canResume)
        #expect(speaker.resumeCount == 0)

        // Stopped, failed or cancelled: the predicate is live, so the block lifts by itself.
        microphone.isBusy = false
        #expect(model.canResume)
        model.togglePause()
        #expect(model.isPlaying)
        #expect(speaker.resumeCount == 1)
    }

    @Test func aBusyMicrophoneStartsNothingAndLeavesThePassageAlone() {
        let microphone = MicrophoneState()
        let (model, speaker, _) = makeModel(microphone: microphone)
        model.start(request())
        model.pause()
        microphone.isBusy = true

        model.start(request(id: "m2", text: "Another message entirely. With two sentences."))
        #expect(model.isReading(messageId: "m1"))
        #expect(model.phase == .paused)
        #expect(speaker.spoken.count == 1)
        #expect(speaker.stopCount == 0)
        #expect(model.notice == nil)
    }

    @Test func aBusyMicrophoneOffersOnlyStopReading() {
        let microphone = MicrophoneState()
        let (model, _, _) = makeModel(microphone: microphone)
        model.start(request())
        model.pause()
        microphone.isBusy = true

        #expect(MessageRowAction.readAloudAction(for: message(id: "m2"), readAloud: model) == nil)
        let stop = MessageRowAction.readAloudAction(for: message(id: "m1"), readAloud: model)
        #expect(stop?.title == L10n.string("Stop Reading"))
        stop?.run()
        #expect(!model.isActive)
    }

    @Test func dictationOrARecordingInTheConversationHoldsReadingBack() {
        let recorder = MicrophoneState()
        recorder.isBusy = true
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: FakeMarmotRuntime(accounts: []),
            dictationEngine: DictationEngine { _, _, _ in throw DictationFailure.startFailed },
            makeReadAloudSpeaker: { FakeReadAloudSpeaker() },
            readAloudVoices: { [Self.englishVoice] },
            isRecordingVoiceMessage: { recorder.isBusy }
        )
        #expect(model.readAloud.isMicrophoneBusy)
        model.readAloud.start(request())
        #expect(!model.readAloud.isActive)

        recorder.isBusy = false
        model.dictation.begin(localeIdentifiers: ["en-US"]) { _ in }
        #expect(model.dictation.isActive)
        #expect(model.readAloud.isMicrophoneBusy)
        model.dictation.cancel()

        #expect(!model.readAloud.isMicrophoneBusy)
        model.readAloud.start(request())
        #expect(model.readAloud.isPlaying)
    }

    // MARK: Menu

    @Test func theMenuOffersReadAloudThenStopReading() {
        let (model, _, _) = makeModel()
        let message = message()
        let action = MessageRowAction.readAloudAction(for: message, readAloud: model)
        #expect(action?.title == L10n.string("Read Aloud"))
        #expect(action?.systemImage == "speaker.wave.2")
        action?.run()
        #expect(model.isReading(messageId: message.id))

        let stop = MessageRowAction.readAloudAction(for: message, readAloud: model)
        #expect(stop?.title == L10n.string("Stop Reading"))
        #expect(stop?.systemImage == "speaker.slash")
        stop?.run()
        #expect(!model.isActive)
    }

    @Test func theMenuLeavesOutMessagesWithNothingToRead() {
        let (model, _, _) = makeModel()
        #expect(MessageRowAction.readAloudAction(for: message(isDeleted: true), readAloud: model) == nil)
        #expect(MessageRowAction.readAloudAction(for: message(body: "https://example.com"), readAloud: model) == nil)
        #expect(MessageRowAction.readAloudAction(for: message(isOutgoing: true), readAloud: model) != nil)
    }

    @Test func aShownTranslationIsWhatIsRead() async {
        let (model, speaker, _) = makeModel(voices: [
            Self.englishVoice, ReadAloudVoice(identifier: "es.voice", language: "es-ES"),
        ])
        let translation = MessageTranslationViewModel(
            target: Locale.Language(identifier: "en"),
            source: { _ in MessageTranslationSource(plaintext: "Hola. Adiós.", isDeleted: false) }
        )
        let message = message(body: "Hola. Adiós.")
        translation.request(
            MessageTranslationRequest(
                messageId: message.id, text: message.trimmedBody,
                sourceDigest: MessageTranslationSource.digest(of: message.wireBody)))
        await translation.drain(using: FakeMessageTranslator())
        guard case .translated(let translated, _) = translation.phase(for: message.id) else {
            Issue.record("expected a translation")
            return
        }
        MessageRowAction.readAloudAction(for: message, readAloud: model, translation: translation)?.run()
        #expect(speaker.spoken.first?.voice == "en.voice")
        let firstSentence = ReadAloudText.sentences(in: translated).first
        #expect(firstSentence != nil)
        #expect(speaker.spoken.first?.text == firstSentence)
    }

    @Test func aShownTranslationWithNoWordsOffersNothingToRead() async {
        let (model, _, _) = makeModel()
        let translation = MessageTranslationViewModel(
            target: Locale.Language(identifier: "en"),
            source: { _ in MessageTranslationSource(plaintext: "Hola. Adiós.", isDeleted: false) }
        )
        let message = message(body: "Hola. Adiós.")
        translation.request(
            MessageTranslationRequest(
                messageId: message.id, text: message.trimmedBody,
                sourceDigest: MessageTranslationSource.digest(of: message.wireBody)))
        let translator = FakeMessageTranslator()
        translator.translatedText = { _ in "https://example.com" }
        await translation.drain(using: translator)
        guard case .translated = translation.phase(for: message.id) else {
            Issue.record("expected a translation")
            return
        }
        // The original has words, but the bubble shows the translation, which has none.
        #expect(MessageRowAction.readAloudAction(for: message, readAloud: model, translation: translation) == nil)
        translation.showOriginal(messageId: message.id)
        #expect(MessageRowAction.readAloudAction(for: message, readAloud: model, translation: translation) != nil)
    }

    @Test func readAloudSitsWithTheEverydayActions() {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let (model, _, _) = makeModel()
        let actions = MessageRowAction.all(for: message(), workspace: state, readAloud: model)
        let readAloud = actions.first { $0.kind == .readAloud }
        #expect(readAloud?.menuSection == .compose)
        let kinds = actions.map(\.kind)
        if let copy = kinds.firstIndex(of: .copy), let read = kinds.firstIndex(of: .readAloud) {
            #expect(read > copy)
        } else {
            Issue.record("expected Copy Text and Read Aloud")
        }
    }
}

import Foundation
import Observation

/// What the transport says about a passage that could not be read as asked.
nonisolated enum ReadAloudNotice: Equatable, Sendable {
    /// No voice is installed at all; nothing plays.
    case noVoice
    /// No voice for the passage's language is installed; another voice is reading it.
    case fallbackVoice
    /// The message being read was edited or deleted; reading stopped.
    case sourceUnavailable

    var message: String {
        switch self {
        case .noVoice:
            L10n.string("No voice is installed for reading aloud. Add one in System Settings.")
        case .fallbackVoice:
            L10n.string("No voice for this message’s language is installed. Add one in System Settings.")
        case .sourceUnavailable:
            L10n.string("The spoken message is no longer available.")
        }
    }

    /// Whether the notice offers System Settings, where voices are added.
    var opensVoiceSettings: Bool { self != .sourceUnavailable }
}

/// Read Aloud for one open conversation: the passage being read, where in it, and whether it is
/// playing. Owned by `ConversationViewModel`, so leaving the chat or switching accounts ends it.
///
/// Speech is on device (`ReadAloudSpeaking`). The transport keeps its passage only while the window
/// still holds that revision of the message: an edit or a deletion stops it (`reconcile()`), and a
/// voice message started meanwhile pauses it through the conversation's `MessagePlaybackFocus`.
/// While the microphone records a voice message or dictates, nothing starts or resumes, so the
/// voice never lands in the take or the transcript; Stop still works.
/// A disappearing message that has already expired is never started, but a passage already playing
/// when its message expires plays on: cutting a sentence off is more confusing than finishing it.
@MainActor
@Observable
final class ReadAloudViewModel {
    nonisolated enum Phase: Equatable, Sendable {
        case playing
        case paused
    }

    private(set) var passage: ReadAloudPassage?
    private(set) var sentenceIndex = 0
    private(set) var phase: Phase = .paused
    private(set) var notice: ReadAloudNotice?

    @ObservationIgnored private let makeSpeaker: @MainActor () -> any ReadAloudSpeaking
    @ObservationIgnored private var speakerInstance: (any ReadAloudSpeaking)?
    @ObservationIgnored private let voices: @MainActor () -> [ReadAloudVoice]
    @ObservationIgnored private let preferredLanguages: @MainActor () -> [String]
    @ObservationIgnored private let source: @MainActor (_ messageId: String) -> MessageTranslationSource?
    @ObservationIgnored private let playbackFocus: MessagePlaybackFocus?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let microphoneBusy: @MainActor () -> Bool
    @ObservationIgnored private var focusID: UUID?
    @ObservationIgnored private var voiceIdentifier: String?
    /// The token of the utterance the speaker is playing or holds paused, nil when none is. A
    /// cancelled task cannot fence this: the synthesizer reports a finish from its own delegate,
    /// possibly after the utterance was stopped and another started, so each utterance carries the
    /// token it was spoken with and only the current one may advance the passage.
    @ObservationIgnored private var currentUtterance: Int?
    @ObservationIgnored private var lastUtterance = 0

    /// `source` reads a message's current revision from the conversation's window (nil when the
    /// window no longer holds it). The speaker is made on the first passage, so a chat nobody
    /// listens in never creates a synthesizer.
    init(
        source: @escaping @MainActor (_ messageId: String) -> MessageTranslationSource?,
        playbackFocus: MessagePlaybackFocus? = nil,
        voices: @escaping @MainActor () -> [ReadAloudVoice] = { ReadAloudVoice.installed() },
        preferredLanguages: @escaping @MainActor () -> [String] = {
            [AppLanguage.currentLocale.identifier] + Locale.preferredLanguages
        },
        makeSpeaker: @escaping @MainActor () -> any ReadAloudSpeaking = { SystemReadAloudSpeaker() },
        now: @escaping @MainActor () -> Date = Date.init,
        isMicrophoneBusy: @escaping @MainActor () -> Bool = { false }
    ) {
        self.source = source
        self.playbackFocus = playbackFocus
        self.voices = voices
        self.preferredLanguages = preferredLanguages
        self.makeSpeaker = makeSpeaker
        self.now = now
        self.microphoneBusy = isMicrophoneBusy
    }

    var isActive: Bool { passage != nil }
    /// Whether a voice recording or dictation has the microphone. Read live from their observable
    /// state, so a view that reads it updates, and the block lifts, as soon as capture ends —
    /// stopped, failed or cancelled.
    var isMicrophoneBusy: Bool { microphoneBusy() }
    /// Whether Resume would play: a paused passage, with the microphone free.
    var canResume: Bool { passage != nil && phase == .paused && !isMicrophoneBusy }
    var isPlaying: Bool { passage != nil && phase == .playing }
    var canGoToPreviousSentence: Bool { passage != nil && sentenceIndex > 0 }
    var canGoToNextSentence: Bool {
        guard let passage else { return false }
        return sentenceIndex + 1 < passage.sentences.count
    }

    /// Whether `messageId` is the message being read.
    func isReading(messageId: String) -> Bool {
        passage?.messageId == messageId
    }

    // MARK: Transport

    /// Starts reading a message from its first sentence, replacing whatever was being read. A
    /// request built from a revision the window no longer holds (edited or deleted while the menu
    /// was open), or for a disappearing message that has expired since, reads nothing. While the
    /// microphone is busy it does nothing at all, and whatever was being read stays as it was.
    func start(_ request: ReadAloudRequest) {
        guard !isMicrophoneBusy else { return }
        // Releases the focus too, so a request that reads nothing leaves no holder behind.
        stop()
        notice = nil
        if let current = source(request.messageId),
            current.isDeleted || current.digest != request.sourceDigest
        {
            notice = .sourceUnavailable
            return
        }
        if let expiresAt = request.expiresAt, expiresAt <= now() {
            notice = .sourceUnavailable
            return
        }
        guard
            let passage = ReadAloudPassage(
                messageId: request.messageId, text: request.text, sourceDigest: request.sourceDigest,
                language: request.language, languageSample: request.languageSample)
        else { return }
        switch ReadAloudVoiceResolver.choose(
            for: passage.language, preferredLanguages: preferredLanguages(), voices: voices())
        {
        case .unavailable:
            notice = .noVoice
            return
        case .matched(let identifier):
            voiceIdentifier = identifier
        case .fallback(let identifier):
            voiceIdentifier = identifier
            notice = .fallbackVoice
        }
        self.passage = passage
        sentenceIndex = 0
        phase = .playing
        claimFocus()
        speakCurrentSentence()
    }

    func togglePause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        guard passage != nil, phase == .playing else { return }
        phase = .paused
        if currentUtterance != nil { speaker.pause() }
    }

    func resume() {
        guard canResume else { return }
        phase = .playing
        claimFocus()
        if currentUtterance != nil {
            speaker.resume()
        } else {
            speakCurrentSentence()
        }
    }

    func nextSentence() {
        guard canGoToNextSentence else { return }
        move(to: sentenceIndex + 1)
    }

    func previousSentence() {
        guard canGoToPreviousSentence else { return }
        move(to: sentenceIndex - 1)
    }

    /// Ends the passage. Nothing more is read, and the transport goes away, and with it the
    /// fallback-voice notice, which was about that passage.
    func stop() {
        stopSpeaking()
        passage = nil
        sentenceIndex = 0
        phase = .paused
        playbackFocus?.release(focusID)
        focusID = nil
        if notice == .fallbackVoice { notice = nil }
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: Source

    /// Stops reading when the window says the passage is stale: its message was deleted, or edited
    /// since the passage was built. A message the window no longer holds (scrolled out of it) is
    /// still the same message, and keeps playing.
    func reconcile() {
        guard let passage, let current = source(passage.messageId) else { return }
        if current.isDeleted || current.digest != passage.sourceDigest {
            stop()
            notice = .sourceUnavailable
        }
    }

    /// The conversation is going away: nothing is read afterwards.
    func end() {
        stop()
        notice = nil
    }

    // MARK: Speaking

    private var speaker: any ReadAloudSpeaking {
        if let speakerInstance { return speakerInstance }
        let speaker = makeSpeaker()
        speaker.onUtteranceFinished = { [weak self] token in self?.utteranceFinished(token) }
        speakerInstance = speaker
        return speaker
    }

    private func move(to index: Int) {
        stopSpeaking()
        sentenceIndex = index
        if phase == .playing { speakCurrentSentence() }
    }

    private func speakCurrentSentence() {
        guard let passage, passage.sentences.indices.contains(sentenceIndex) else { return }
        lastUtterance += 1
        currentUtterance = lastUtterance
        speaker.speak(passage.sentences[sentenceIndex], voiceIdentifier: voiceIdentifier, token: lastUtterance)
    }

    private func utteranceFinished(_ token: Int) {
        guard token == currentUtterance, let passage else { return }
        currentUtterance = nil
        if sentenceIndex + 1 < passage.sentences.count {
            sentenceIndex += 1
            if phase == .playing { speakCurrentSentence() }
        } else {
            stop()
        }
    }

    private func stopSpeaking() {
        guard currentUtterance != nil else { return }
        currentUtterance = nil
        speaker.stop()
    }

    private func claimFocus() {
        guard let playbackFocus, !playbackFocus.holds(focusID) else { return }
        focusID = playbackFocus.claim { [weak self] in
            self?.focusID = nil
            self?.pause()
        }
    }
}

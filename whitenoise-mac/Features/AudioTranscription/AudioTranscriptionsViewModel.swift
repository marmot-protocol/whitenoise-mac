import Foundation
import Observation

/// Where one received recording's transcript stands.
nonisolated enum AudioTranscriptionPhase: Equatable, Sendable {
    case working
    /// The person asked macOS for the speech model; recognition starts by itself once it is in.
    case downloadingModel
    case transcribed(text: String, isShown: Bool)
    case failed(AudioTranscriptionFailure)
}

/// On-device transcripts of one conversation's received recordings.
///
/// Owned by the `ConversationViewModel`, so a transcript and the work behind it belong to exactly
/// one account and one chat: leaving the chat or switching profiles stops the conversation, which
/// cancels every recognition still running here and drops every transcript. Each is keyed by the
/// message, the attachment and its content, so a deleted message or a replaced attachment cancels
/// its own work too (`retain(liveMessageIDs:)`, `adopt(_:)`), and a result that arrives for a source
/// that is gone is discarded rather than shown.
///
/// Transcripts live in memory only. Nothing here is persisted, logged or sent: the recognizer is
/// Apple's on-device model, and the text never reaches the composer or the message store.
@MainActor
@Observable
final class AudioTranscriptionsViewModel {
    private(set) var phases: [AudioTranscriptionKey: AudioTranscriptionPhase] = [:]
    @ObservationIgnored private var tasks: [AudioTranscriptionKey: Task<Void, Never>] = [:]
    @ObservationIgnored private let engine: AudioTranscriptionEngine
    @ObservationIgnored private let localeIdentifiers: @MainActor () -> [String]
    /// Asks macOS for the model and resolves to the status the install settles on.
    @ObservationIgnored private let requestModelDownload:
        @MainActor (_ localeIdentifiers: [String]) async -> DictationModelStatus

    init(
        engine: AudioTranscriptionEngine = .live,
        localeIdentifiers: @escaping @MainActor () -> [String] = { DictationLanguages.candidates },
        requestModelDownload: @escaping @MainActor (_ localeIdentifiers: [String]) async -> DictationModelStatus =
            AudioTranscriptionsViewModel.installSpeechModel
    ) {
        self.engine = engine
        self.localeIdentifiers = localeIdentifiers
        self.requestModelDownload = requestModelDownload
    }

    /// Whether any recording has a transcript, or work under way for one: the only time the
    /// conversation needs to tell this model which messages are still in its window.
    var hasWork: Bool { !phases.isEmpty }

    /// Whether this Mac offers Transcribe at all.
    var isAvailable: Bool { engine.isAvailable }

    func phase(for key: AudioTranscriptionKey) -> AudioTranscriptionPhase? {
        phases[key]
    }

    /// Whether recognition, or the model download it waits for, is running for `key`.
    func isTranscribing(_ key: AudioTranscriptionKey) -> Bool {
        tasks[key] != nil
    }

    /// Starts recognizing `audio`, the downloaded bytes of the attachment `key` names. Does nothing
    /// while a run for it is already going or once it has a transcript.
    func transcribe(_ key: AudioTranscriptionKey, audio: Data) {
        guard engine.isAvailable, tasks[key] == nil else { return }
        if case .transcribed = phases[key] { return }
        adopt(key)
        let engine = engine
        let locales = localeIdentifiers()
        phases[key] = .working
        tasks[key] = Task { [weak self] in
            let outcome: AudioTranscriptionPhase
            do {
                let text = try await engine.transcribe(audio, locales)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                outcome = text.isEmpty ? .failed(.noSpeech) : .transcribed(text: text, isShown: true)
            } catch let failure as AudioTranscriptionFailure {
                outcome = .failed(failure)
            } catch {
                outcome = .failed(.recognitionFailed)
            }
            // A cancelled run's result belongs to a source that is gone or was given up on. Both
            // the check and the write run on the main actor, so no cancel can land between them.
            guard !Task.isCancelled, let self else { return }
            self.tasks[key] = nil
            self.phases[key] = outcome
        }
    }

    /// Stops recognition for `key` and forgets anything shown for it.
    func cancel(_ key: AudioTranscriptionKey) {
        tasks.removeValue(forKey: key)?.cancel()
        phases[key] = nil
    }

    func setShown(_ isShown: Bool, for key: AudioTranscriptionKey) {
        guard case .transcribed(let text, _) = phases[key] else { return }
        phases[key] = .transcribed(text: text, isShown: isShown)
    }

    /// Asks macOS for the speech model the failure named, then transcribes `audio` as soon as the
    /// model is in. The model comes from Apple and is shared between apps. The wait is this key's
    /// task, so cancelling, deleting the message or leaving the chat stops it like a recognition
    /// (macOS finishes the download either way). A download macOS has not finished when the
    /// install stops waiting leaves Try Again; one that failed offers the download again.
    func downloadModel(for key: AudioTranscriptionKey, audio: Data) {
        guard phases[key] == .failed(.modelNotInstalled), tasks[key] == nil else { return }
        let requestModelDownload = requestModelDownload
        let locales = localeIdentifiers()
        phases[key] = .downloadingModel
        tasks[key] = Task { [weak self] in
            let status = await requestModelDownload(locales)
            guard !Task.isCancelled, let self else { return }
            self.tasks[key] = nil
            switch status {
            case .ready:
                self.phases[key] = nil
                self.transcribe(key, audio: audio)
            case .downloading, .checking:
                self.phases[key] = .failed(.modelDownloading)
            case .unsupportedLanguage:
                self.phases[key] = .failed(.unsupportedLanguage)
            case .unknown, .notInstalled, .failed:
                self.phases[key] = .failed(.modelNotInstalled)
            }
        }
    }

    /// `key` is the attachment's current content: any other version of the same slot — an
    /// attachment the message replaced — is cancelled and forgotten.
    func adopt(_ key: AudioTranscriptionKey) {
        for stale in Set(phases.keys).union(tasks.keys) where stale != key && stale.isSameSlot(as: key) {
            cancel(stale)
        }
    }

    /// Cancels and forgets everything for messages not in `liveMessageIDs`: the conversation
    /// deleted them, hid them from this device, or moved them out of its window.
    func retain(liveMessageIDs: Set<String>) {
        for key in Set(phases.keys).union(tasks.keys) where !liveMessageIDs.contains(key.messageID) {
            cancel(key)
        }
    }

    /// The conversation is going away.
    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        phases.removeAll()
    }

    /// Installs the model recognition reported missing for these languages, and resolves to that
    /// model's own status, never another install's.
    static func installSpeechModel(localeIdentifiers: [String]) async -> DictationModelStatus {
        guard #available(macOS 26.0, *) else { return .unsupportedLanguage }
        return await SpeechAnalyzerAudioTranscription.installModel(for: localeIdentifiers)
    }
}

/// Which messages a conversation's transcripts may still belong to.
nonisolated enum AudioTranscriptionSources {
    /// The window's messages that still carry their content: a deleted one keeps its row but not
    /// its recording.
    static func liveMessageIDs(in messages: [MessageItem]) -> Set<String> {
        Set(messages.lazy.filter { !$0.isDeleted }.map(\.id))
    }
}

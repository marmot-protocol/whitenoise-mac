import Foundation
import MarmotKit

/// Why a received recording could not be transcribed, each with its own way forward.
nonisolated enum AudioTranscriptionFailure: Error, Equatable, Sendable {
    /// The bytes are not a container the app hands to AVFoundation, or AVFoundation could not
    /// read them. Playback is the only way to the content.
    case unsupportedFormat
    /// Neither of Apple's on-device models speaks any of the Mac's languages.
    case unsupportedLanguage
    /// The model for the language is supported but not on this Mac: the person can ask macOS for it.
    case modelNotInstalled
    /// macOS is fetching the model; the person tries again after.
    case modelDownloading
    /// The recognizer finished and heard no words.
    case noSpeech
    /// The recognizer stopped with an error.
    case recognitionFailed

    var message: String {
        switch self {
        case .unsupportedFormat:
            L10n.string("This audio’s format can’t be transcribed. You can still play it.")
        case .unsupportedLanguage:
            L10n.string("Transcription isn’t available for your language.")
        case .modelNotInstalled:
            L10n.string("Transcription needs the speech model for your language.")
        case .modelDownloading:
            L10n.string("macOS is downloading the speech model for your language. Try again in a moment.")
        case .noSpeech:
            L10n.string("No speech was recognized in this audio.")
        case .recognitionFailed:
            L10n.string("This audio couldn’t be transcribed.")
        }
    }

    /// What the person can do about it from the row.
    var recovery: AudioTranscriptionRecovery? {
        switch self {
        case .modelNotInstalled: .downloadModel
        case .modelDownloading, .recognitionFailed: .tryAgain
        case .unsupportedFormat, .unsupportedLanguage, .noSpeech: nil
        }
    }
}

nonisolated enum AudioTranscriptionRecovery: Equatable, Sendable {
    case downloadModel
    case tryAgain
}

/// The one attachment a transcript belongs to. The owning `ConversationViewModel` binds it to an
/// account and a chat; the content hash binds it to the bytes, so a replaced attachment is a new
/// key and never shows the old recording's words.
nonisolated struct AudioTranscriptionKey: Hashable, Sendable {
    let messageID: String
    let attachmentID: String
    let contentID: String

    init(messageID: String, attachmentID: String, contentID: String) {
        self.messageID = messageID
        self.attachmentID = attachmentID
        self.contentID = contentID
    }

    /// The key of `attachment` in `messageID`. Its content is named by the reference, in the order
    /// the attachment's own id falls back (`mediaAttachmentId`), never by a download: downloading
    /// the same recording again keeps its transcript.
    init(messageID: String, attachment: MessageMediaAttachment) {
        let reference = attachment.reference
        self.init(
            messageID: messageID,
            attachmentID: attachment.id,
            contentID: reference.plaintextSha256.nilIfBlank ?? reference.ciphertextSha256.nilIfBlank
                ?? reference.fileName
        )
    }

    /// Whether `other` is a different version of the same attachment slot.
    func isSameSlot(as other: AudioTranscriptionKey) -> Bool {
        messageID == other.messageID && attachmentID == other.attachmentID
    }
}

/// Which received bytes the recognizer may read, and what to call them on disk so AVFoundation
/// picks the right parser.
///
/// Received content is untrusted: only the containers `MediaContentSniffer` lets AVFoundation see
/// for playback reach it here, so a recording that does not play is not transcribed either. That
/// covers the voice notes every White Noise client records — AAC in MPEG-4 (`.m4a`), which is
/// also what Android sends — plus MP3, ADTS AAC and WAVE files.
nonisolated enum AudioTranscriptionInput {
    static func fileExtension(for audio: Data) -> String? {
        switch MediaContentSniffer.audioVisualFormat(of: audio) {
        case .isoBaseMedia: "m4a"
        case .quickTime: "mov"
        case .mp3: "mp3"
        case .adtsAAC: "aac"
        case .wave: "wav"
        case nil: nil
        }
    }
}

/// Where the on-device model for one candidate language stands.
nonisolated enum AudioTranscriptionModelState: Equatable, Sendable {
    case installed
    /// Supported, but not on this Mac.
    case notInstalled
    case downloading
    /// Neither model speaks the language.
    case unsupported
}

/// Which of the Mac's languages a recording is transcribed in.
nonisolated enum AudioTranscriptionModelChoice {
    /// The first candidate whose model is installed, so a missing model for an earlier language
    /// never blocks a later one that is ready (switching keyboard layouts reorders the
    /// candidates). Only when none is installed is the first supported one's state reported: that
    /// is the language a download asks macOS for.
    static func choose(_ states: [AudioTranscriptionModelState]) -> Result<Int, AudioTranscriptionFailure> {
        if let installed = states.firstIndex(of: .installed) { return .success(installed) }
        switch states.first(where: { $0 != .unsupported }) {
        case .notInstalled: return .failure(.modelNotInstalled)
        case .downloading: return .failure(.modelDownloading)
        case .installed, .unsupported, nil: return .failure(.unsupportedLanguage)
        }
    }

    /// The candidate Download Speech Model asks macOS for: the one `choose` reports when none is
    /// installed. Nil when one is installed (nothing to download) or none is supported.
    static func download(_ states: [AudioTranscriptionModelState]) -> Int? {
        guard !states.contains(.installed) else { return nil }
        return states.firstIndex { $0 != .unsupported }
    }
}

/// The recognizer behind received-audio transcription. Production reads the recording with
/// `SpeechAnalyzer` (macOS 26), entirely on this Mac; tests inject a scripted one.
nonisolated struct AudioTranscriptionEngine: Sendable {
    /// Whether this Mac can transcribe at all. When false the Transcribe action is not offered.
    var isAvailable: Bool
    /// Transcribes `audio` in the first of `localeIdentifiers` whose model is installed
    /// (`AudioTranscriptionModelChoice`). Throws `AudioTranscriptionFailure`, or
    /// `CancellationError` once the calling task is cancelled.
    var transcribe: @Sendable (_ audio: Data, _ localeIdentifiers: [String]) async throws -> String

    static var live: AudioTranscriptionEngine {
        if #available(macOS 26.0, *) {
            return AudioTranscriptionEngine(isAvailable: true) { audio, localeIdentifiers in
                try await SpeechAnalyzerAudioTranscription.transcribe(
                    audio: audio, localeIdentifiers: localeIdentifiers)
            }
        }
        // `SpeechAnalyzer` arrived in macOS 26. As with dictation, older systems don't offer the
        // feature rather than falling back to the server-backed `SFSpeechRecognizer`.
        return unavailable
    }

    /// Never asked while `isAvailable` is false; should it leak, it says the Mac can't do it.
    static let unavailable = AudioTranscriptionEngine(isAvailable: false) { _, _ in
        throw AudioTranscriptionFailure.unsupportedLanguage
    }
}

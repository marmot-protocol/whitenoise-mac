// coverage:ignore-file
// Drives Apple's on-device recognizer and its model inventory, which a unit test cannot run; what
// the app does with the outcome lives in `AudioTranscriptionsViewModel`, which is tested, and the
// format gate in `AudioTranscriptionInput`, which is tested too.

@preconcurrency import AVFAudio
import AVFoundation
import Foundation
import OSLog
import Speech

@available(macOS 26.0, *)
nonisolated enum SpeechAnalyzerAudioTranscription {
    private static let log = Logger(subsystem: "dev.ipf.whitenoise.mac", category: "audio-transcription")

    /// Transcribes a received recording in the first language in `localeIdentifiers` whose
    /// on-device model is installed (`AudioTranscriptionModelChoice`). It never asks macOS for a
    /// model: when none is installed the first supported language's is reported, and the person
    /// chooses whether to download it.
    ///
    /// `AVAudioFile` reads only from a URL, so the bytes are written for the duration of the run to
    /// the protected playback scratch directory (`MediaPlaybackTempStore`: in the app container,
    /// excluded from backups, purged at launch) and removed as soon as it ends, however it ends.
    /// The transcript itself is returned, never written or logged.
    @concurrent
    static func transcribe(audio: Data, localeIdentifiers: [String]) async throws -> String {
        guard let fileExtension = AudioTranscriptionInput.fileExtension(for: audio) else {
            throw AudioTranscriptionFailure.unsupportedFormat
        }
        let recognizer = try await installedRecognizer(for: localeIdentifiers)
        try Task.checkCancellation()

        let fileManager = FileManager.default
        let directory = try MediaPlaybackTempStore.directoryURL(fileManager: fileManager)
        try MediaProtectedTempDirectory.prepareDirectory(directory, fileManager: fileManager)
        let url =
            directory
            .appendingPathComponent("transcription-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        try MediaProtectedTempDirectory.writeProtectedData(audio, to: url, fileManager: fileManager)
        defer { MediaPlaybackTempStore.remove(at: url, fileManager: fileManager) }

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            log.error("Received audio didn't open: \(String(describing: type(of: error)), privacy: .public)")
            throw AudioTranscriptionFailure.unsupportedFormat
        }
        guard file.length > 0 else { throw AudioTranscriptionFailure.noSpeech }

        let analyzer = SpeechAnalyzer(
            modules: [recognizer.module],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        let results = recognizer.results()
        let collector = Task<String, Error> {
            var transcript = DictationTranscript()
            for try await result in results {
                transcript.apply(result.text, isFinal: result.isFinal)
            }
            return transcript.finalized
        }

        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                collector.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
            try Task.checkCancellation()
            return try await collector.value
        } catch {
            collector.cancel()
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            if let failure = error as? AudioTranscriptionFailure { throw failure }
            log.error("Received audio wasn't transcribed: \(String(describing: type(of: error)), privacy: .public)")
            throw AudioTranscriptionFailure.recognitionFailed
        }
    }

    /// Asks macOS for the model a `modelNotInstalled` failure named: the one candidate
    /// `AudioTranscriptionModelChoice` reported, with the module recognition reads it through, so a
    /// model the install reports ready is the model the next run finds. Ready at once when a
    /// candidate's model is already installed.
    @MainActor
    static func installModel(for localeIdentifiers: [String]) async -> DictationModelStatus {
        guard let states = try? await survey(localeIdentifiers).states else { return .unknown }
        if states.contains(.installed) { return .ready }
        guard let index = AudioTranscriptionModelChoice.download(states) else { return .unsupportedLanguage }
        return await DictationModelInstaller.shared.install(
            localeIdentifiers: [localeIdentifiers[index]], source: .recording
        ).value
    }

    private static func installedRecognizer(for localeIdentifiers: [String]) async throws -> DictationRecognizer {
        let (recognizers, states) = try await survey(localeIdentifiers)
        switch AudioTranscriptionModelChoice.choose(states) {
        case .success(let index):
            guard let recognizer = recognizers[index] else { throw AudioTranscriptionFailure.unsupportedLanguage }
            return recognizer
        case .failure(let failure):
            throw failure
        }
    }

    /// Resolves each candidate on its own, so one language's missing model does not hide the next
    /// one's installed model. Stops at the first installed one.
    private static func survey(
        _ localeIdentifiers: [String]
    ) async throws -> (recognizers: [DictationRecognizer?], states: [AudioTranscriptionModelState]) {
        var recognizers: [DictationRecognizer?] = []
        var states: [AudioTranscriptionModelState] = []
        for identifier in localeIdentifiers {
            try Task.checkCancellation()
            guard let recognizer = await DictationRecognizer.resolve([identifier], source: .recording) else {
                recognizers.append(nil)
                states.append(.unsupported)
                continue
            }
            let state: AudioTranscriptionModelState =
                switch await AssetInventory.status(forModules: [recognizer.module]) {
                case .installed: .installed
                case .supported: .notInstalled
                case .downloading: .downloading
                case .unsupported: .unsupported
                @unknown default: .unsupported
                }
            recognizers.append(recognizer)
            states.append(state)
            // Nothing later can beat the first installed model.
            if state == .installed { break }
        }
        return (recognizers, states)
    }
}

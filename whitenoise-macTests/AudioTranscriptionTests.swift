import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// A recognizer the test drives by hand: each run waits until the test finishes it, and a run
/// whose task is cancelled ends with `CancellationError` and is counted.
@MainActor
private final class ScriptedTranscriber {
    private(set) var requests: [(audio: Data, locales: [String])] = []
    private(set) var cancelledRuns = 0
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]
    /// A recognizer that keeps going after its task is cancelled and answers anyway.
    var ignoresCancellation = false

    var engine: AudioTranscriptionEngine {
        AudioTranscriptionEngine(isAvailable: true) { [self] audio, locales in
            try await run(audio: audio, locales: locales)
        }
    }

    private func run(audio: Data, locales: [String]) async throws -> String {
        let run = requests.count
        requests.append((audio, locales))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending[run] = $0 }
        } onCancel: {
            Task { @MainActor in self.cancel(run: run) }
        }
    }

    private func cancel(run: Int) {
        guard pending[run] != nil else { return }
        cancelledRuns += 1
        guard !ignoresCancellation, let continuation = pending.removeValue(forKey: run) else { return }
        continuation.resume(throwing: CancellationError())
    }

    var openRuns: Int { pending.count }

    /// Ends run `run` (0-based; the latest by default) with `result`.
    func finish(_ result: Result<String, Error>, run: Int? = nil) {
        guard let run = run ?? pending.keys.max(), let continuation = pending.removeValue(forKey: run) else { return }
        continuation.resume(with: result)
    }
}

/// macOS's model install, settled by hand: each request waits until the test answers it.
@MainActor
private final class ScriptedModelInstaller {
    private(set) var requests: [[String]] = []
    private var pending: [CheckedContinuation<DictationModelStatus, Never>] = []

    var openRequests: Int { pending.count }

    func install(_ locales: [String]) async -> DictationModelStatus {
        requests.append(locales)
        return await withCheckedContinuation { pending.append($0) }
    }

    func settle(_ status: DictationModelStatus) {
        guard !pending.isEmpty else { return }
        pending.removeFirst().resume(returning: status)
    }

    /// Answers every request still waiting, so none outlives the test.
    func drain() {
        while !pending.isEmpty { settle(.unknown) }
    }
}

@MainActor
private func makeModel(
    _ transcriber: ScriptedTranscriber,
    locales: [String] = ["es-CL", "en-US"],
    requestModelDownload: @escaping @MainActor ([String]) async -> DictationModelStatus = { _ in .downloading }
) -> AudioTranscriptionsViewModel {
    AudioTranscriptionsViewModel(
        engine: transcriber.engine,
        localeIdentifiers: { locales },
        requestModelDownload: requestModelDownload
    )
}

private func key(
    message: String = "m1", attachment: String = "a1", content: String = "sha-1"
) -> AudioTranscriptionKey {
    AudioTranscriptionKey(messageID: message, attachmentID: attachment, contentID: content)
}

private let voiceNote = Data("voice note".utf8)

@MainActor
@Suite struct AudioTranscriptionTests: WorkspaceTestSupport {
    private func settle(_ model: AudioTranscriptionsViewModel, _ key: AudioTranscriptionKey) async {
        await Self.waitUntil { !model.isTranscribing(key) }
    }

    @Test func transcribesTheDownloadedBytesInTheMacsLanguagesAndShowsTheResult() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()

        model.transcribe(key, audio: voiceNote)
        #expect(model.phase(for: key) == .working)
        await Self.waitUntil { transcriber.openRuns == 1 }
        #expect(transcriber.requests.first?.audio == voiceNote)
        #expect(transcriber.requests.first?.locales == ["es-CL", "en-US"])

        transcriber.finish(.success("  Llego en diez minutos.\n"))
        await settle(model, key)
        #expect(model.phase(for: key) == .transcribed(text: "Llego en diez minutos.", isShown: true))
    }

    @Test func showAndHideKeepTheTranscript() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.success("Hello"))
        await settle(model, key)

        model.setShown(false, for: key)
        #expect(model.phase(for: key) == .transcribed(text: "Hello", isShown: false))
        model.setShown(true, for: key)
        #expect(model.phase(for: key) == .transcribed(text: "Hello", isShown: true))
        // A finished transcript is not recognized again.
        model.transcribe(key, audio: voiceNote)
        #expect(transcriber.requests.count == 1)
    }

    @Test func aSecondRequestWhileRunningDoesNotStartAnotherRecognition() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        #expect(transcriber.requests.count == 1)
        model.cancelAll()
    }

    @Test func silenceIsReportedAsNoSpeech() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.success("   "))
        await settle(model, key)
        #expect(model.phase(for: key) == .failed(.noSpeech))
    }

    @Test func recognizerFailuresKeepTheirRecovery() async {
        let cases: [(Error, AudioTranscriptionFailure, AudioTranscriptionRecovery?)] = [
            (AudioTranscriptionFailure.unsupportedFormat, .unsupportedFormat, nil),
            (AudioTranscriptionFailure.unsupportedLanguage, .unsupportedLanguage, nil),
            (AudioTranscriptionFailure.modelNotInstalled, .modelNotInstalled, .downloadModel),
            (AudioTranscriptionFailure.modelDownloading, .modelDownloading, .tryAgain),
            (URLError(.unknown), .recognitionFailed, .tryAgain),
        ]
        for (thrown, expected, recovery) in cases {
            let transcriber = ScriptedTranscriber()
            let model = makeModel(transcriber)
            let key = key()
            model.transcribe(key, audio: voiceNote)
            await Self.waitUntil { transcriber.openRuns == 1 }
            transcriber.finish(.failure(thrown))
            await settle(model, key)
            #expect(model.phase(for: key) == .failed(expected))
            #expect(expected.recovery == recovery)
            #expect(!expected.message.isEmpty)
        }
    }

    @Test func tryAgainAfterAFailedRecognitionLandsATranscript() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.failure(URLError(.unknown)))
        await settle(model, key)
        #expect(model.phase(for: key) == .failed(.recognitionFailed))
        #expect(AudioTranscriptionFailure.recognitionFailed.recovery == .tryAgain)

        // What the row's Try Again does.
        model.cancel(key)
        model.transcribe(key, audio: voiceNote)
        #expect(model.phase(for: key) == .working)
        await Self.waitUntil { transcriber.openRuns == 1 }
        #expect(transcriber.requests.count == 2)
        transcriber.finish(.success("Second time lucky"))
        await settle(model, key)
        #expect(model.phase(for: key) == .transcribed(text: "Second time lucky", isShown: true))
    }

    /// Runs `key` to a missing-model failure, the state the Download Speech Model action offers.
    private func failForMissingModel(
        _ model: AudioTranscriptionsViewModel, _ transcriber: ScriptedTranscriber, _ key: AudioTranscriptionKey
    ) async {
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.failure(AudioTranscriptionFailure.modelNotInstalled))
        await settle(model, key)
    }

    @Test func aMissingModelIsRequestedFromMacOSOnlyWhenThePersonAsks() async {
        let transcriber = ScriptedTranscriber()
        let installer = ScriptedModelInstaller()
        let model = makeModel(transcriber, locales: ["fr-FR"], requestModelDownload: installer.install)
        let key = key()
        await failForMissingModel(model, transcriber, key)
        #expect(installer.requests.isEmpty)

        model.downloadModel(for: key, audio: voiceNote)
        await Self.waitUntil { installer.openRequests == 1 }
        #expect(installer.requests == [["fr-FR"]])
        #expect(model.phase(for: key) == .downloadingModel)
        // Only a missing model is downloaded from the row, and only once.
        model.downloadModel(for: key, audio: voiceNote)
        await Self.yieldUntil { installer.requests.count > 1 }
        #expect(installer.requests.count == 1)
        model.cancelAll()
        installer.drain()
    }

    @Test func aDownloadedModelTranscribesTheRecordingByItself() async {
        let transcriber = ScriptedTranscriber()
        let installer = ScriptedModelInstaller()
        let model = makeModel(transcriber, requestModelDownload: installer.install)
        let key = key()
        await failForMissingModel(model, transcriber, key)

        model.downloadModel(for: key, audio: voiceNote)
        await Self.waitUntil { installer.openRequests == 1 }
        installer.settle(.ready)

        await Self.waitUntil { transcriber.openRuns == 1 }
        #expect(model.phase(for: key) == .working)
        #expect(transcriber.requests.count == 2)
        #expect(transcriber.requests.last?.audio == voiceNote)
        transcriber.finish(.success("Ya llegó el modelo."))
        await settle(model, key)
        #expect(model.phase(for: key) == .transcribed(text: "Ya llegó el modelo.", isShown: true))
    }

    @Test func aReadyModelThatStillIsNotFoundOffersTheDownloadInsteadOfLooping() async {
        let transcriber = ScriptedTranscriber()
        let installer = ScriptedModelInstaller()
        let model = makeModel(transcriber, requestModelDownload: installer.install)
        let key = key()
        await failForMissingModel(model, transcriber, key)

        model.downloadModel(for: key, audio: voiceNote)
        await Self.waitUntil { installer.openRequests == 1 }
        installer.settle(.ready)
        // The automatic run after the install still finds no model.
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.failure(AudioTranscriptionFailure.modelNotInstalled))
        await settle(model, key)

        #expect(model.phase(for: key) == .failed(.modelNotInstalled))
        #expect(installer.requests.count == 1)
        #expect(transcriber.requests.count == 2)
    }

    @Test func anUnfinishedOrFailedDownloadSaysSo() async {
        let outcomes: [(DictationModelStatus, AudioTranscriptionPhase)] = [
            // macOS is still fetching it after the install stopped waiting: Try Again.
            (.downloading, .failed(.modelDownloading)),
            // The download failed: the row offers it again rather than saying it is under way.
            (.failed, .failed(.modelNotInstalled)),
            (.notInstalled, .failed(.modelNotInstalled)),
            (.unsupportedLanguage, .failed(.unsupportedLanguage)),
        ]
        for (status, expected) in outcomes {
            let transcriber = ScriptedTranscriber()
            let installer = ScriptedModelInstaller()
            let model = makeModel(transcriber, requestModelDownload: installer.install)
            let key = key()
            await failForMissingModel(model, transcriber, key)

            model.downloadModel(for: key, audio: voiceNote)
            await Self.waitUntil { installer.openRequests == 1 }
            installer.settle(status)
            await settle(model, key)
            #expect(model.phase(for: key) == expected)
            #expect(transcriber.requests.count == 1)
        }
    }

    @Test func cancellingTheDownloadWaitDropsItsOutcome() async {
        let transcriber = ScriptedTranscriber()
        let installer = ScriptedModelInstaller()
        let model = makeModel(transcriber, requestModelDownload: installer.install)
        let key = key()
        await failForMissingModel(model, transcriber, key)
        model.downloadModel(for: key, audio: voiceNote)
        await Self.waitUntil { installer.openRequests == 1 }

        // The message is deleted while macOS downloads.
        model.retain(liveMessageIDs: [])
        #expect(model.phase(for: key) == nil)
        #expect(!model.isTranscribing(key))

        installer.settle(.ready)
        await Self.yieldUntil { transcriber.requests.count > 1 }
        #expect(transcriber.requests.count == 1)
        #expect(model.phase(for: key) == nil)
    }

    @Test func cancellingStopsRecognitionAndSuppressesItsResult() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }

        model.cancel(key)
        #expect(model.phase(for: key) == nil)
        await Self.waitUntil { transcriber.cancelledRuns == 1 }
        #expect(transcriber.cancelledRuns == 1)
        #expect(model.phase(for: key) == nil)
    }

    @Test func aLateResultFromACancelledRunNeverLands() async {
        let transcriber = ScriptedTranscriber()
        transcriber.ignoresCancellation = true
        let model = makeModel(transcriber)
        let key = key()
        model.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        model.cancel(key)
        await Self.waitUntil { transcriber.cancelledRuns == 1 }
        // The recognizer answers anyway, after the source was given up on.
        transcriber.finish(.success("old words"), run: 0)
        await Self.yieldUntil { false }
        #expect(model.phase(for: key) == nil)
        #expect(!model.isTranscribing(key))
    }

    @Test func deletingOrHidingTheMessageCancelsItsTranscription() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let running = key(message: "deleted")
        let finished = key(message: "hidden")
        let kept = key(message: "kept")
        for key in [finished, kept] {
            model.transcribe(key, audio: voiceNote)
            await Self.waitUntil { transcriber.openRuns == 1 }
            transcriber.finish(.success("text of \(key.messageID)"))
            await settle(model, key)
        }
        model.transcribe(running, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }

        model.retain(liveMessageIDs: ["kept"])

        await Self.waitUntil { transcriber.cancelledRuns == 1 }
        #expect(transcriber.cancelledRuns == 1)
        #expect(model.phase(for: running) == nil)
        #expect(model.phase(for: finished) == nil)
        #expect(model.phase(for: kept) == .transcribed(text: "text of kept", isShown: true))
    }

    @Test func onlyATranscriptOrItsWorkMakesTheWindowWorthWatching() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let key = key()
        #expect(!model.hasWork)
        model.transcribe(key, audio: voiceNote)
        #expect(model.hasWork)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.success("Hola"))
        await settle(model, key)
        #expect(model.hasWork)
        model.cancel(key)
        #expect(!model.hasWork)
    }

    @Test func aDeletedMessageLeavesTheLiveSetEvenThoughItsRowStays() {
        let live = MessageItem(id: "live", senderName: "Avery", body: "", sentAt: Date(), isOutgoing: false)
        let deleted = MessageItem(
            id: "gone", senderName: "Avery", body: "", sentAt: Date(), isDeleted: true, isOutgoing: false)
        #expect(AudioTranscriptionSources.liveMessageIDs(in: [live, deleted]) == ["live"])
    }

    @Test func replacingTheAttachmentCancelsTheOldRecordingsWork() async {
        let transcriber = ScriptedTranscriber()
        let model = makeModel(transcriber)
        let original = key(content: "sha-old")
        let replacement = key(content: "sha-new")
        let otherAttachment = key(attachment: "a2", content: "sha-other")
        model.transcribe(otherAttachment, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }
        transcriber.finish(.success("other"))
        await settle(model, otherAttachment)
        model.transcribe(original, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }

        model.adopt(replacement)

        await Self.waitUntil { transcriber.cancelledRuns == 1 }
        #expect(model.phase(for: original) == nil)
        #expect(model.phase(for: replacement) == nil)
        #expect(model.phase(for: otherAttachment) == .transcribed(text: "other", isShown: true))
    }

    @Test func leavingTheConversationCancelsEveryTranscription() async {
        let transcriber = ScriptedTranscriber()
        let runtime = FakeMarmotRuntime(accounts: [])
        let conversation = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: runtime,
            audioTranscriptionEngine: transcriber.engine
        )
        let key = key()
        conversation.audioTranscriptions.transcribe(key, audio: voiceNote)
        await Self.waitUntil { transcriber.openRuns == 1 }

        // What a chat switch and a profile switch both do (`AccountScope.releaseConversation`,
        // `AccountScope.cancelAll`).
        conversation.stop()

        await Self.waitUntil { transcriber.cancelledRuns == 1 }
        #expect(transcriber.cancelledRuns == 1)
        #expect(conversation.audioTranscriptions.phase(for: key) == nil)
    }

    @Test func aRecordingsKeyComesFromItsReferenceNotItsDownload() {
        func attachment(plaintext: String, ciphertext: String) -> MessageMediaAttachment {
            MessageMediaAttachment(
                id: "a1",
                reference: MediaAttachmentReferenceFfi(
                    locators: [], ciphertextSha256: ciphertext, plaintextSha256: plaintext, nonceHex: "",
                    fileName: "note.m4a", mediaType: "audio/mp4", version: .v2, sourceEpoch: 0, dim: nil,
                    thumbhash: nil))
        }
        let both = AudioTranscriptionKey(messageID: "m1", attachment: attachment(plaintext: "pt", ciphertext: "ct"))
        #expect(both == key(content: "pt"))
        let noPlaintext = AudioTranscriptionKey(
            messageID: "m1", attachment: attachment(plaintext: " ", ciphertext: "ct"))
        #expect(noPlaintext == key(content: "ct"))
        let neither = AudioTranscriptionKey(messageID: "m1", attachment: attachment(plaintext: "", ciphertext: ""))
        #expect(neither == key(content: "note.m4a"))
    }

    @Test func aMacWithoutTheRecognizerOffersNothing() {
        let model = AudioTranscriptionsViewModel(
            engine: .unavailable, localeIdentifiers: { ["en"] }, requestModelDownload: { _ in .unknown })
        #expect(!model.isAvailable)
        model.transcribe(key(), audio: voiceNote)
        #expect(model.phase(for: key()) == nil)
    }
}

/// Which received bytes reach AVFoundation for recognition.
@Suite struct AudioTranscriptionInputTests {
    private func bytes(_ prefix: [UInt8]) -> Data {
        Data(prefix + [UInt8](repeating: 0, count: 32))
    }

    @Test func androidVoiceNotesQualifyAsMPEG4Audio() {
        // Android records AAC-LC in an MPEG-4 container: `ftyp` with an `M4A ` or `mp42` brand.
        let m4a = bytes([0, 0, 0, 0x20] + Array("ftypM4A ".utf8))
        let mp42 = bytes([0, 0, 0, 0x18] + Array("ftypmp42".utf8))
        #expect(AudioTranscriptionInput.fileExtension(for: m4a) == "m4a")
        #expect(AudioTranscriptionInput.fileExtension(for: mp42) == "m4a")
    }

    @Test func otherPlayableContainersQualify() {
        #expect(AudioTranscriptionInput.fileExtension(for: bytes(Array("ID3".utf8) + [4, 0])) == "mp3")
        #expect(AudioTranscriptionInput.fileExtension(for: bytes([0xFF, 0xF1, 0x50, 0x80])) == "aac")
        let wave = bytes(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVE".utf8))
        #expect(AudioTranscriptionInput.fileExtension(for: wave) == "wav")
    }

    @Test func unplayableOrUntrustedBytesAreRefused() {
        #expect(AudioTranscriptionInput.fileExtension(for: bytes(Array("OggS".utf8))) == nil)
        #expect(AudioTranscriptionInput.fileExtension(for: bytes(Array("%PDF-1.7".utf8))) == nil)
        #expect(AudioTranscriptionInput.fileExtension(for: Data()) == nil)
        // An image in an ISO box is not handed to AVFoundation as audio.
        let heic = bytes([0, 0, 0, 0x18] + Array("ftypheic".utf8))
        #expect(AudioTranscriptionInput.fileExtension(for: heic) == nil)
    }
}

/// Which of the Mac's languages a recording is transcribed in.
@Suite struct AudioTranscriptionModelChoiceTests {
    @Test func aLaterLanguagesInstalledModelIsUsedOverAnEarlierMissingOne() {
        // `[es, en]` with only English installed: English, not "download Spanish".
        #expect(AudioTranscriptionModelChoice.choose([.notInstalled, .installed]) == .success(1))
        #expect(AudioTranscriptionModelChoice.choose([.downloading, .unsupported, .installed]) == .success(2))
    }

    @Test func theFirstInstalledModelWins() {
        #expect(AudioTranscriptionModelChoice.choose([.installed, .installed]) == .success(0))
        #expect(AudioTranscriptionModelChoice.choose([.unsupported, .installed, .notInstalled]) == .success(1))
    }

    @Test func withNothingInstalledTheFirstSupportedLanguageIsReported() {
        #expect(
            AudioTranscriptionModelChoice.choose([.unsupported, .notInstalled, .downloading])
                == .failure(.modelNotInstalled))
        #expect(AudioTranscriptionModelChoice.choose([.downloading, .notInstalled]) == .failure(.modelDownloading))
        #expect(AudioTranscriptionModelChoice.choose([.unsupported]) == .failure(.unsupportedLanguage))
        #expect(AudioTranscriptionModelChoice.choose([]) == .failure(.unsupportedLanguage))
    }

    @Test func theDownloadAsksForTheLanguageTheFailureNamed() {
        // `[es, en]` with es unsupported by the inventory: English is what `choose` reported.
        #expect(AudioTranscriptionModelChoice.download([.unsupported, .notInstalled, .notInstalled]) == 1)
        #expect(AudioTranscriptionModelChoice.download([.downloading, .notInstalled]) == 0)
        #expect(AudioTranscriptionModelChoice.download([.notInstalled, .installed]) == nil)
        #expect(AudioTranscriptionModelChoice.download([.unsupported]) == nil)
        #expect(AudioTranscriptionModelChoice.download([]) == nil)
    }
}

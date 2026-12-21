import AVFoundation
import Foundation

/// Speaks one sentence at a time for `ReadAloudViewModel`. The model owns the passage and the
/// position in it; the speaker only plays the utterance it was last given, so seeking is a stop and
/// a new sentence rather than a jump inside the synthesizer's queue.
@MainActor
protocol ReadAloudSpeaking: AnyObject {
    /// Called with an utterance's token when it finishes on its own. An utterance ended by `stop()`
    /// never reports.
    var onUtteranceFinished: ((Int) -> Void)? { get set }
    func speak(_ text: String, voiceIdentifier: String?, token: Int)
    func pause()
    func resume()
    func stop()
}

/// `AVSpeechSynthesizer` with the system's installed voices: on device, so it works offline and the
/// decrypted text is never sent anywhere.
@MainActor
final class SystemReadAloudSpeaker: ReadAloudSpeaking {
    var onUtteranceFinished: ((Int) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var delegate: SpeechDelegate?
    /// The utterances handed to the synthesizer and not yet finished or stopped, kept alive here
    /// so an identifier the delegate reports can never belong to a reused address.
    private var pending: [ObjectIdentifier: (utterance: AVSpeechUtterance, token: Int)] = [:]

    init() {
        let delegate = SpeechDelegate { [weak self] id in
            Task { @MainActor in self?.didFinish(id) }
        }
        self.delegate = delegate
        synthesizer.delegate = delegate
    }

    func speak(_ text: String, voiceIdentifier: String?, token: Int) {
        let utterance = AVSpeechUtterance(string: text)
        if let voiceIdentifier {
            utterance.voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier)
        }
        pending[ObjectIdentifier(utterance)] = (utterance, token)
        synthesizer.speak(utterance)
    }

    func pause() {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume() {
        synthesizer.continueSpeaking()
    }

    func stop() {
        pending.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func didFinish(_ id: ObjectIdentifier) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        onUtteranceFinished?(entry.token)
    }
}

/// The synthesizer's delegate, which AVFoundation may call off the main thread: it only forwards
/// the finished utterance's identity to the speaker on the main actor.
private nonisolated final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, Sendable {
    private let finished: @Sendable (ObjectIdentifier) -> Void

    init(finished: @escaping @Sendable (ObjectIdentifier) -> Void) {
        self.finished = finished
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }
}

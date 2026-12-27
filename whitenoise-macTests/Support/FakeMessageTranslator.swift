import Foundation

@testable import whitenoise_mac

/// A `MessageTranslating` double: scripted language detection, availability and results, and an
/// optional hold that keeps `translate` suspended until released or cancelled, so a test can act
/// while a translation is in flight.
@MainActor
final class FakeMessageTranslator: MessageTranslating {
    /// The session's target; nil leaves the drain on the model's target when it starts.
    var target: Locale.Language?
    var detectedLanguages: [String: Locale.Language] = [:]
    var availabilityResult: MessageTranslationAvailability = .installed
    var availabilityError: MessageTranslatorError?
    var translateError: MessageTranslatorError?
    var sourceLanguage: Locale.Language? = Locale.Language(identifier: "es")
    /// While true, `translate` waits for `releaseHeldTranslations()` (or cancellation).
    var holdsTranslations = false
    /// What `translate` returns for a text.
    var translatedText: (String) -> String = { "Translated: \($0)" }
    private(set) var translateCalls: [String] = []
    private(set) var availabilityCalls: [Locale.Language] = []
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    var heldTranslationCount: Int { waiters.count }

    func dominantLanguage(of text: String) -> Locale.Language? {
        detectedLanguages[text]
    }

    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
        availabilityCalls.append(target)
        if let availabilityError { throw availabilityError }
        return availabilityResult
    }

    func translate(_ text: String) async throws -> MessageTranslatorOutput {
        translateCalls.append(text)
        if holdsTranslations {
            await waitForRelease()
        }
        if let translateError { throw translateError }
        return MessageTranslatorOutput(text: translatedText(text), sourceLanguage: sourceLanguage)
    }

    func releaseHeldTranslations() {
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    private func waitForRelease() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.resume(id) }
        }
    }

    private func resume(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }
}

/// An in-memory `MessageTranslationSettingsStoring`.
nonisolated final class InMemoryMessageTranslationSettingsStore: MessageTranslationSettingsStoring {
    struct WriteFailed: Error {}

    var records: [String: MessageTranslationSettingsRecord] = [:]
    /// While true, `write` and `remove` throw and keep nothing.
    var failsWrites = false

    func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord? { records[accountId] }

    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws {
        if failsWrites { throw WriteFailed() }
        records[accountId] = settings
    }

    func remove(forAccountId accountId: String) throws {
        if failsWrites { throw WriteFailed() }
        records[accountId] = nil
    }
}

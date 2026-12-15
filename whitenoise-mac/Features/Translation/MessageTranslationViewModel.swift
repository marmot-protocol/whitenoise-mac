import CryptoKit
import Foundation
import Observation
import Translation

/// The revision of a message's source text a translation was asked for: an edit changes the
/// digest, and a deletion marks it.
nonisolated struct MessageTranslationSource: Equatable, Sendable {
    let digest: String
    let isDeleted: Bool

    init(plaintext: String, isDeleted: Bool) {
        digest = Self.digest(of: plaintext)
        self.isDeleted = isDeleted
    }

    /// The digest of a revision's text, trimmed as a chat row's `wireBody` is, so the window's
    /// record and the row the menu was built from give the same digest for the same revision.
    static func digest(of plaintext: String) -> String {
        let trimmed = plaintext.trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256.hash(data: Data(trimmed.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// What a translation answers: one message, at one revision of its text, into one language. A
/// result is applied only while the entry still carries the key it was asked with.
nonisolated struct MessageTranslationKey: Hashable, Sendable {
    let messageId: String
    let sourceDigest: String
    /// `Locale.Language.minimalIdentifier` of the target.
    let target: String
}

/// One request to translate a message, carrying the text as the bubble shows it (mentions named,
/// never `wireBody`'s npub tokens) and the digest of the revision that text came from.
nonisolated struct MessageTranslationRequest: Equatable, Sendable {
    let messageId: String
    let text: String
    /// `MessageTranslationSource.digest(of:)` of the row's `wireBody` when the menu item was built.
    /// The text itself cannot be compared with the window's record: mentions are named in one and
    /// npub tokens in the other.
    let sourceDigest: String
}

nonisolated enum MessageTranslationFailure: Equatable, Sendable {
    /// The language pack was not downloaded: the person declined, or the download failed.
    case downloadCancelled
    /// The pair cannot be translated on this Mac. The source is nil when it could not be named.
    case unsupportedPair(source: Locale.Language?)
    case unidentifiedLanguage
    /// The message is already in the target language; nothing was translated.
    case alreadyInTarget
    case failed
}

nonisolated enum MessageTranslationPhase: Equatable, Sendable {
    case queued
    case translating
    case translated(text: String, sourceLanguage: Locale.Language?)
    /// The reader went back to the original; the translation is kept so Show Translation makes
    /// no second call.
    case showingOriginal(text: String, sourceLanguage: Locale.Language?)
    case failed(MessageTranslationFailure)

    var isInFlight: Bool {
        switch self {
        case .queued, .translating: true
        default: false
        }
    }
}

/// Manual Translate / Show Original for one open conversation. Owned by `ConversationViewModel`,
/// so leaving the chat or switching accounts destroys it along with every entry and request.
///
/// Translation runs through one `.translationTask` hosted on the conversation view
/// (`MessageTranslationHost`), never on the reused transcript rows: its session must not outlive
/// the view. The host's closure calls `drain(using:)`, which works through the queue in order.
@MainActor
@Observable
final class MessageTranslationViewModel {
    struct Entry: Equatable {
        let key: MessageTranslationKey
        let request: MessageTranslationRequest
        var phase: MessageTranslationPhase
    }

    private(set) var entries: [String: Entry] = [:]
    /// What the host view's `.translationTask` watches. Nil until the first request, so a chat
    /// nobody translates in never starts a session.
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var target: Locale.Language

    /// Message ids waiting to be translated, oldest first. Kept as requests rather than reading the
    /// menu state, so a lower-priority automatic queue can join it later.
    @ObservationIgnored private var queue: [String] = []
    /// The target of each drain running inside a host closure. A drain for the old target can
    /// still be finishing its last call when the session for a new one starts.
    @ObservationIgnored private var drainTargets: [UUID: String] = [:]
    @ObservationIgnored private let source: @MainActor (_ messageId: String) -> MessageTranslationSource?
    @ObservationIgnored private let availability: @MainActor () -> Bool

    /// `source` reads a message's current revision from the conversation's window (nil when the
    /// window no longer holds it); `isAvailable` is the account's cached regional availability.
    init(
        target: Locale.Language,
        isAvailable: @escaping @MainActor () -> Bool = { true },
        source: @escaping @MainActor (_ messageId: String) -> MessageTranslationSource?
    ) {
        self.target = target
        self.availability = isAvailable
        self.source = source
    }

    /// Whether Translate is offered at all: Apple Translation exists in this region.
    var isAvailable: Bool { availability() }

    private var targetIdentifier: String { target.minimalIdentifier }

    /// A drain for the current target is running inside the host's closure; a new request joins
    /// its queue instead of restarting the session, which would cancel the translation in flight.
    /// A drain still finishing for an old target does not count: it takes no new work.
    var isDraining: Bool { drainTargets.values.contains(targetIdentifier) }

    /// The phase to show for a message, or nil when it shows its original untouched. An entry for
    /// an older target is never shown.
    func phase(for messageId: String) -> MessageTranslationPhase? {
        guard let entry = entries[messageId], entry.key.target == targetIdentifier else { return nil }
        return entry.phase
    }

    // MARK: Requests

    /// Queues a translation of the message's text into the current target. A message already
    /// translated, or on its way, is left alone, and so is a request built from a revision the
    /// window no longer holds (an edit landed while the menu was open): its text is not the
    /// message's any more.
    func request(_ request: MessageTranslationRequest) {
        guard let current = source(request.messageId), !current.isDeleted,
            current.digest == request.sourceDigest
        else { return }
        let key = MessageTranslationKey(
            messageId: request.messageId, sourceDigest: current.digest, target: targetIdentifier)
        if let existing = entries[request.messageId], existing.key == key {
            switch existing.phase {
            case .queued, .translating, .translated:
                return
            case .showingOriginal(let text, let sourceLanguage):
                entries[request.messageId]?.phase = .translated(text: text, sourceLanguage: sourceLanguage)
                return
            case .failed:
                break
            }
        }
        entries[request.messageId] = Entry(key: key, request: request, phase: .queued)
        queue.removeAll { $0 == request.messageId }
        queue.append(request.messageId)
        wakeHost()
    }

    /// Asks again after a failure, with the same text (Try Again).
    func retry(messageId: String) {
        guard let entry = entries[messageId], case .failed = entry.phase else { return }
        entries[messageId] = nil
        request(entry.request)
    }

    func showOriginal(messageId: String) {
        guard case .translated(let text, let sourceLanguage) = entries[messageId]?.phase else { return }
        entries[messageId]?.phase = .showingOriginal(text: text, sourceLanguage: sourceLanguage)
    }

    /// Back to the translation already made: no new call.
    func showTranslation(messageId: String) {
        guard case .showingOriginal(let text, let sourceLanguage) = entries[messageId]?.phase else { return }
        entries[messageId]?.phase = .translated(text: text, sourceLanguage: sourceLanguage)
    }

    /// Forgets a message's translation or failure (dismissing a failure note).
    func dismiss(messageId: String) {
        guard let entry = entries[messageId], !entry.phase.isInFlight else { return }
        entries[messageId] = nil
    }

    /// The account's target changed. Every entry was made for the old one and goes; a result for
    /// it still on its way fails the key check. The session restarts for the new target.
    func setTarget(_ newTarget: Locale.Language) {
        guard newTarget.minimalIdentifier != targetIdentifier else { return }
        target = newTarget
        entries.removeAll()
        queue.removeAll()
        if configuration != nil {
            configuration = TranslationSession.Configuration(target: newTarget)
        }
    }

    /// Drops entries the window says are stale: the message was deleted, or edited since it was
    /// translated, so the row goes back to its original. A message the window no longer holds
    /// (scrolled out of it) keeps its entry.
    func reconcile() {
        guard !entries.isEmpty else { return }
        for (messageId, entry) in entries {
            guard let current = source(messageId) else { continue }
            if current.isDeleted || current.digest != entry.key.sourceDigest {
                entries[messageId] = nil
                queue.removeAll { $0 == messageId }
            }
        }
    }

    /// The conversation is going away: nothing queued or in flight is applied afterwards.
    func stop() {
        entries.removeAll()
        queue.removeAll()
        configuration = nil
    }

    /// Restarts the host's closure when it is idle, so the queue gets drained.
    private func wakeHost() {
        guard !isDraining else { return }
        if configuration == nil {
            configuration = TranslationSession.Configuration(target: target)
        } else {
            configuration?.invalidate()
        }
    }

    // MARK: Draining

    /// Works through the queue with `translator`, oldest request first. Called from inside the
    /// host's `.translationTask` closure; returns when the queue is empty, the task is cancelled
    /// (the chat closing) or the model's target is no longer the session's. A translation cut off
    /// by cancellation goes back to the front of the queue for the next session.
    ///
    /// The drain is pinned to its session's target: SwiftUI cancels the old session's task only
    /// some time after the configuration changes, and until then the old loop must not take a
    /// request made for the new target, which its session would translate into the old language.
    func drain(using translator: some MessageTranslating) async {
        let sessionTarget = translator.target ?? target
        let sessionIdentifier = sessionTarget.minimalIdentifier
        let token = UUID()
        drainTargets[token] = sessionIdentifier
        defer { drainTargets[token] = nil }
        while !Task.isCancelled, targetIdentifier == sessionIdentifier, !queue.isEmpty {
            let messageId = queue.removeFirst()
            guard let entry = entries[messageId], entry.phase == .queued, entry.key.target == sessionIdentifier
            else { continue }
            let key = entry.key
            entries[messageId]?.phase = .translating
            let outcome = await Self.translate(entry.request.text, into: sessionTarget, using: translator)
            guard targetIdentifier == sessionIdentifier else { return }
            guard entries[messageId]?.key == key, entries[messageId]?.phase == .translating else { continue }
            guard let outcome, !Task.isCancelled else {
                entries[messageId]?.phase = .queued
                queue.insert(messageId, at: 0)
                return
            }
            entries[messageId]?.phase = outcome
        }
    }

    /// One translation, mapped to the phase it leaves the entry in. Nil when the task was cancelled
    /// mid-way, so the request can be tried again rather than recorded as a failure.
    static func translate(
        _ text: String,
        into target: Locale.Language,
        using translator: some MessageTranslating
    ) async -> MessageTranslationPhase? {
        let detected = translator.dominantLanguage(of: text)
        if let detected, MessageLanguageDetection.isSameLanguage(detected, target) {
            return .failed(.alreadyInTarget)
        }
        let availability: MessageTranslationAvailability
        do {
            availability = try await translator.availability(for: text, to: target)
        } catch {
            if Task.isCancelled { return nil }
            return .failed(failure(for: MessageTranslatorError(error), detected: detected, availability: nil))
        }
        if Task.isCancelled { return nil }
        if availability == .unsupported {
            return .failed(.unsupportedPair(source: detected))
        }
        do {
            let output = try await translator.translate(text)
            if Task.isCancelled { return nil }
            if let source = output.sourceLanguage, MessageLanguageDetection.isSameLanguage(source, target) {
                return .failed(.alreadyInTarget)
            }
            return .translated(text: output.text, sourceLanguage: output.sourceLanguage ?? detected)
        } catch {
            if Task.isCancelled { return nil }
            return .failed(failure(for: MessageTranslatorError(error), detected: detected, availability: availability))
        }
    }

    private static func failure(
        for error: MessageTranslatorError,
        detected: Locale.Language?,
        availability: MessageTranslationAvailability?
    ) -> MessageTranslationFailure {
        switch error {
        case .unsupportedLanguagePairing: return .unsupportedPair(source: detected)
        case .unableToIdentifyLanguage, .nothingToTranslate: return .unidentifiedLanguage
        case .other:
            // A pair that was supported but not installed fails here when the download prompt was
            // declined or the download did not finish.
            return availability == .supported ? .downloadCancelled : .failed
        }
    }
}

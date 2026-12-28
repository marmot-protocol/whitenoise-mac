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

    /// The digest of a revision's text, trimmed as a chat row's `trimmedBody` is, so the window's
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
/// never `body`'s npub tokens) and the digest of the revision that text came from.
nonisolated struct MessageTranslationRequest: Equatable, Sendable {
    let messageId: String
    let text: String
    /// `MessageTranslationSource.digest(of:)` of the row's `body` when the menu item was built.
    /// The text itself cannot be compared with the window's record: mentions are named in one and
    /// npub tokens in the other.
    let sourceDigest: String

    init(messageId: String, text: String, sourceDigest: String) {
        self.messageId = messageId
        self.text = text
        self.sourceDigest = sourceDigest
    }

    /// The request for a received message with words in it. Nil for an own message, a deleted or
    /// undelivered one, and one with no words to translate (no text, a GIF, a single emoji, only
    /// links and mentions).
    init?(_ message: MessageItem, now: Date = .now) {
        guard message.presentation == .chat, message.canCopyText, !message.isOutgoing, !message.isDeleted,
            !message.isUndeliveredSend(at: now), message.pollDeliveryIndicator != .failed,
            let text = MessageTranslationText.translatable(message)
        else { return nil }
        self.init(
            messageId: message.id, text: text, sourceDigest: MessageTranslationSource.digest(of: message.body))
    }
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

/// Translate / Show Original for one open conversation, and automatic translation of its loaded
/// received messages when the chat has it on. Owned by `ConversationViewModel`,
/// so leaving the chat or switching accounts destroys it along with every entry and request.
///
/// Translation runs through one `.translationTask` hosted on the conversation view
/// (`MessageTranslationHost`), never on the reused transcript rows: its session must not outlive
/// the view. The host's closure calls `drain(using:)`, which works through the manual requests in
/// order and takes an automatic one only when none is waiting.
///
/// Automatic translation is quiet: a message shows its original, with Translate still in its menu,
/// until its translation is ready, and one that cannot be translated just stays as it is.
@MainActor
@Observable
final class MessageTranslationViewModel {
    struct Entry: Equatable {
        let key: MessageTranslationKey
        let request: MessageTranslationRequest
        var phase: MessageTranslationPhase
        /// Made by automatic translation and not touched by the reader since, so turning it off
        /// takes the translation away again.
        var isAutomatic = false
    }

    private(set) var entries: [String: Entry] = [:]
    /// What the host view's `.translationTask` watches. Nil until the first request, so a chat
    /// nobody translates in never starts a session.
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var target: Locale.Language

    /// Message ids the reader asked to translate, oldest first.
    @ObservationIgnored private var queue: [String] = []
    /// The messages automatic translation has left to look at. Drained only while `queue` is empty.
    @ObservationIgnored private var automatic = AutomaticTranslationQueue()
    /// The target of each drain running inside a host closure. A drain for the old target can
    /// still be finishing its last call when the session for a new one starts.
    @ObservationIgnored private var drainTargets: [UUID: String] = [:]
    @ObservationIgnored private let source: @MainActor (_ messageId: String) -> MessageTranslationSource?
    @ObservationIgnored private let availability: @MainActor () -> Bool
    @ObservationIgnored private let automaticMode: @MainActor () -> Bool
    @ObservationIgnored private let visibleMessageIds: @MainActor () -> Set<String>

    /// `source` reads a message's current revision from the conversation's window (nil when the
    /// window no longer holds it); `isAvailable` is the account's cached regional availability;
    /// `isAutomatic` is whether this chat translates without being asked, and `visibleMessageIds`
    /// what is on screen, which it translates first.
    init(
        target: Locale.Language,
        isAvailable: @escaping @MainActor () -> Bool = { true },
        isAutomatic: @escaping @MainActor () -> Bool = { false },
        visibleMessageIds: @escaping @MainActor () -> Set<String> = { [] },
        source: @escaping @MainActor (_ messageId: String) -> MessageTranslationSource?
    ) {
        self.target = target
        self.availability = isAvailable
        self.automaticMode = isAutomatic
        self.visibleMessageIds = visibleMessageIds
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
            case .showingOriginal:
                showTranslation(messageId: request.messageId)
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
        entries[messageId]?.isAutomatic = false
    }

    /// Back to the translation already made: no new call.
    func showTranslation(messageId: String) {
        guard case .showingOriginal(let text, let sourceLanguage) = entries[messageId]?.phase else { return }
        entries[messageId]?.phase = .translated(text: text, sourceLanguage: sourceLanguage)
        entries[messageId]?.isAutomatic = false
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
        automatic.reset()
        if configuration != nil {
            configuration = TranslationSession.Configuration(target: newTarget)
        }
        refreshAutomatic()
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
        automatic = AutomaticTranslationQueue()
        configuration = nil
    }

    // MARK: Automatic translation

    /// The transcript shows these messages, oldest first. Kept while automatic translation is off
    /// too, so turning it on starts with what is already loaded.
    func messagesDidLoad(_ messages: [MessageItem]) {
        automatic.load(messages)
        // An automatic translation goes with its message when that leaves the window, so a long
        // read back through the history does not pile them up. It is made again on the way back.
        for (messageId, entry) in entries where entry.isAutomatic && !automatic.isLoaded(messageId) {
            entries[messageId] = nil
        }
        refreshAutomatic()
    }

    /// The account's setting or this chat's own choice changed. Turning it off puts the originals
    /// back, except where the reader chose what to show.
    func automaticModeDidChange() {
        if !automaticMode() {
            automatic.reset()
            for (messageId, entry) in entries where entry.isAutomatic {
                entries[messageId] = nil
            }
        }
        refreshAutomatic()
    }

    /// Looks again at the messages passed over because their language was not on this Mac.
    func retryMissingLanguages() {
        guard automatic.forgetMissingLanguages() else { return }
        refreshAutomatic()
    }

    private func refreshAutomatic() {
        guard automaticMode(), isAvailable else {
            automatic.clearPending()
            return
        }
        automatic.refresh()
        if automatic.hasPending { wakeHost() }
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

    /// Works through the queue with `translator`, oldest request first, then the automatic work,
    /// looking for a new manual request before each automatic translation. Called from inside the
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
        while !Task.isCancelled, targetIdentifier == sessionIdentifier {
            guard !queue.isEmpty else {
                guard automaticMode(), let message = automatic.takeNext(preferring: visibleMessageIds()) else { return }
                await translateAutomatically(message, into: sessionTarget, using: translator)
                // Passing over a message may not suspend; a long run of them must not hold up the app.
                await Task.yield()
                continue
            }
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
            // It may have downloaded the language other messages were waiting for.
            if case .translated = outcome { retryMissingLanguages() }
        }
    }

    /// Translates one message nobody asked about, and shows the result only if the message, the
    /// target and the chat's choice are all still what they were when it started.
    private func translateAutomatically(
        _ message: MessageItem,
        into target: Locale.Language,
        using translator: some MessageTranslating
    ) async {
        // A translation is drawn whole, so a message collapsed behind Read More is left to the reader.
        guard let request = MessageTranslationRequest(message), MessageBodyCollapse.excerpt(for: message) == nil,
            let current = source(message.id), !current.isDeleted, current.digest == request.sourceDigest
        else { return }
        let key = MessageTranslationKey(
            messageId: message.id, sourceDigest: request.sourceDigest, target: target.minimalIdentifier)
        guard entries[message.id]?.key != key else { return }
        automatic.begin(key)
        let outcome = await AutomaticTranslationOutcome.of(request.text, into: target, using: translator)
        // Reset meanwhile: the chat closed, the target changed or automatic translation went off.
        guard automatic.finish(key) else { return }
        switch outcome {
        case .cancelled:
            automatic.putBack(message)
        case .languageMissing:
            automatic.markLanguageMissing(message)
        case .leftAsIs:
            break
        case .translated(let text, let sourceLanguage):
            guard let current = source(message.id), !current.isDeleted, current.digest == key.sourceDigest
            else { return }
            let phase = MessageTranslationPhase.translated(text: text, sourceLanguage: sourceLanguage)
            guard let existing = entries[message.id] else {
                entries[message.id] = Entry(key: key, request: request, phase: phase, isAutomatic: true)
                return
            }
            // The reader asked for this one while it was on its way: it answers that request.
            guard existing.key == key, existing.phase == .queued else { return }
            entries[message.id]?.phase = phase
            queue.removeAll { $0 == message.id }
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

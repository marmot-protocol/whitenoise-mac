import Foundation

/// The messages automatic translation has left to look at in one open conversation: received ones
/// the transcript holds, each looked at once per revision of its text.
///
/// Building it stays cheap, because the transcript hands its messages over on every update: whether
/// a message has words worth translating is only decided when its turn comes.
nonisolated struct AutomaticTranslationQueue {
    private nonisolated enum Result {
        case done
        /// Its language is not on this Mac. Looked at again once one may have been downloaded.
        case languageMissing
    }

    private nonisolated struct Visit {
        let body: String
        var result: Result
    }

    /// Newest first.
    private var pending: [MessageItem] = []
    private var loaded: [MessageItem] = []
    private var loadedIds: Set<String> = []
    private var visits: [String: Visit] = [:]
    private var inFlight: Set<MessageTranslationKey> = []

    var hasPending: Bool { !pending.isEmpty }

    func isLoaded(_ messageId: String) -> Bool { loadedIds.contains(messageId) }

    /// The transcript's messages, oldest first. One that left it is looked at again if it returns.
    mutating func load(_ messages: [MessageItem]) {
        loaded = messages
        loadedIds = Set(messages.map(\.id))
        visits = visits.filter { loadedIds.contains($0.key) }
    }

    /// Queues every loaded message not looked at yet at its present revision.
    mutating func refresh() {
        pending = loaded.reversed().filter { message in
            !message.isOutgoing && !message.isDeleted && visits[message.id]?.body != message.body
        }
    }

    mutating func clearPending() {
        pending.removeAll()
    }

    /// Forgets all work, done and under way, but not which messages are loaded.
    mutating func reset() {
        pending.removeAll()
        visits.removeAll()
        inFlight.removeAll()
    }

    /// The newest message on screen, else the newest of all. It counts as looked at from here.
    mutating func takeNext(preferring visibleIds: Set<String>) -> MessageItem? {
        guard !pending.isEmpty else { return nil }
        let index = pending.firstIndex { visibleIds.contains($0.id) } ?? 0
        let message = pending.remove(at: index)
        visits[message.id] = Visit(body: message.body, result: .done)
        return message
    }

    mutating func begin(_ key: MessageTranslationKey) {
        inFlight.insert(key)
    }

    /// Whether the work under `key` still counts, i.e. nothing reset the queue since it began.
    mutating func finish(_ key: MessageTranslationKey) -> Bool {
        inFlight.remove(key) != nil
    }

    /// The work was cut off before it had an answer.
    mutating func putBack(_ message: MessageItem) {
        guard visits[message.id]?.body == message.body else { return }
        visits[message.id] = nil
        pending.insert(message, at: 0)
    }

    mutating func markLanguageMissing(_ message: MessageItem) {
        guard visits[message.id]?.body == message.body else { return }
        visits[message.id]?.result = .languageMissing
    }

    /// Whether any message was waiting for a language.
    mutating func forgetMissingLanguages() -> Bool {
        let count = visits.count
        visits = visits.filter { $0.value.result != .languageMissing }
        return visits.count != count
    }
}

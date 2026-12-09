import Foundation
import Observation

/// A request to bring one search match on screen. Every step makes a new one, so stepping back to
/// a match already visited still reads as a change.
struct ConversationSearchNavigation: Equatable, Identifiable {
    let id = UUID()
    let messageId: String
}

/// In-conversation message search: the query, every match in the chat's history, and the cursor the
/// reader steps through them with. Owned by `ConversationViewModel`, so it lives and dies with the
/// conversation.
///
/// The chat's history is read once per search session into a folded corpus, off the main actor;
/// each keystroke then filters that corpus in memory, off the main actor too. The transcript only
/// learns about a match through `navigation`, which it answers by jumping its window there.
@MainActor
@Observable
final class ConversationSearchViewModel {
    typealias CorpusLoader =
        @Sendable (_ checkCancellation: @escaping @Sendable () throws -> Void) throws -> [ConversationSearchEntry]

    private(set) var isActive = false
    /// Matching message ids in timeline order, oldest first.
    private(set) var matches: [String] = []
    private(set) var currentIndex: Int?
    /// The history is still being read, or a query is waiting on its matches.
    private(set) var isSearching = false
    /// Reading the history failed; the search has nothing to match against.
    private(set) var didFail = false
    /// The match the transcript should bring on screen next.
    private(set) var navigation: ConversationSearchNavigation?
    /// Changes whenever the search is (re)opened, so the field can take focus again.
    private(set) var focusRequest = UUID()

    var query = "" {
        didSet {
            guard isActive, query != oldValue else { return }
            scrollsOnNextResult = true
            scheduleMatching(debounce: queryDebounce)
        }
    }

    /// What the transcript is not drawing. Changing it recounts without moving the reader.
    var exclusions: ConversationSearchExclusions = .none {
        didSet {
            guard isActive, exclusions != oldValue else { return }
            scheduleMatching(debounce: .zero)
        }
    }

    @ObservationIgnored private let loadCorpus: CorpusLoader
    @ObservationIgnored private let queryDebounce: Duration
    @ObservationIgnored private let refreshDebounce: Duration
    @ObservationIgnored private var corpus: [ConversationSearchEntry]?
    /// Reads the history. Cancelling it is the whole staleness story: a newer read replaces it, and
    /// `end()` drops it, so a late corpus never lands.
    @ObservationIgnored private var corpusTask: Task<Void, Never>?
    /// Filters the corpus for the current query, replaced (cancelled) by every newer keystroke.
    @ObservationIgnored private var matchTask: Task<Void, Never>?
    /// The next result moves the reader to its newest match: true after the query changed, false
    /// for a recount (new messages, a block) that should leave the reader where they are.
    @ObservationIgnored private var scrollsOnNextResult = false
    /// The reader's last step went toward newer matches, so a match that cannot be shown hands
    /// over to the next newer one instead of one already seen.
    @ObservationIgnored private var stepsNewer = false
    /// When jumping from global search into a specific message, land the cursor on that message
    /// once matches are computed instead of always jumping to the newest match.
    @ObservationIgnored private var preferredAnchorMessageId: String?

    init(
        loadCorpus: @escaping CorpusLoader,
        queryDebounce: Duration = .milliseconds(120),
        refreshDebounce: Duration = .milliseconds(400)
    ) {
        self.loadCorpus = loadCorpus
        self.queryDebounce = queryDebounce
        self.refreshDebounce = refreshDebounce
    }

    convenience init(runtime: any MarmotRuntime, accountRef: String, groupIdHex: String) {
        self.init { checkCancellation in
            try ConversationSearchCorpus.load(
                client: runtime,
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                checkCancellation: checkCancellation
            )
        }
    }

    var hasQuery: Bool {
        !GlobalMessageSearchText.tokens(in: query).isEmpty
    }

    var currentMatchMessageId: String? {
        guard let currentIndex, matches.indices.contains(currentIndex) else { return nil }
        return matches[currentIndex]
    }

    /// "1" is the oldest match, in transcript order; nil without a cursor, which a recount can leave even with matches.
    var displayPosition: Int? {
        guard let currentIndex, matches.indices.contains(currentIndex) else { return nil }
        return ConversationSearchEngine.displayPosition(index: currentIndex, matchCount: matches.count)
    }

    /// Whether Find Previous (`⇧⌘G` / ↑, older in transcript) can step; it wraps at the oldest match,
    /// so this is true whenever the search is open with matches.
    var canGoToOlderMatch: Bool {
        isActive && ConversationSearchEngine.olderIndex(from: currentIndex, matchCount: matches.count) != nil
    }

    /// Whether Find Next (`⌘G` / ↓, newer in transcript) can step; it wraps at the newest match, so
    /// this is true right after a fresh query lands there.
    var canGoToNewerMatch: Bool {
        isActive && ConversationSearchEngine.newerIndex(from: currentIndex, matchCount: matches.count) != nil
    }

    var canStep: Bool {
        canGoToOlderMatch || canGoToNewerMatch
    }

    // MARK: Lifetime

    /// Opens the search, or puts focus back in its field when it is already open.
    func activate() {
        focusRequest = UUID()
        guard !isActive else { return }
        isActive = true
        didFail = false
        reloadCorpus(after: .zero)
    }

    /// Opens conversation find seeded with `selection` (for `⌘E` Use Selection for Find or jumping
    /// from global message search). When `anchorMessageId` is given, the cursor lands on that
    /// message once matching completes.
    func activate(withQuery selection: String, anchorMessageId: String? = nil) {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activate()
            return
        }
        preferredAnchorMessageId = anchorMessageId
        let wasActive = isActive
        activate()
        if query == trimmed {
            if wasActive {
                scrollsOnNextResult = true
                scheduleMatching(debounce: .zero)
            }
        } else {
            query = trimmed
        }
    }

    func end() {
        guard isActive else { return }
        isActive = false
        corpusTask?.cancel()
        corpusTask = nil
        matchTask?.cancel()
        matchTask = nil
        corpus = nil
        query = ""
        matches = []
        currentIndex = nil
        navigation = nil
        isSearching = false
        didFail = false
        scrollsOnNextResult = false
        stepsNewer = false
        preferredAnchorMessageId = nil
    }

    /// The chat's newest message changed (an arrival, or an edit or deletion of that message; the
    /// shell keys this on the chat-list row). An open search re-reads the history, coalescing
    /// bursts, and recounts without moving the reader. Edits to older messages are not delivered
    /// here; a deleted older match is dropped by `matchUnavailable` when the reader reaches it.
    func historyDidChange() {
        guard isActive else { return }
        reloadCorpus(after: refreshDebounce)
    }

    // MARK: Stepping

    func goToOlderMatch() {
        stepsNewer = false
        step(to: ConversationSearchEngine.olderIndex(from: currentIndex, matchCount: matches.count))
    }

    func goToNewerMatch() {
        stepsNewer = true
        step(to: ConversationSearchEngine.newerIndex(from: currentIndex, matchCount: matches.count))
    }

    /// The transcript could not bring `messageId` into its window (deleted since the history was
    /// read, or expired). Forget it so the counter stops promising it; when the reader was on it,
    /// move them on to the next match in the direction they were stepping, clamping at the ends
    /// rather than wrapping, so the cursor never names a message they were not shown.
    func matchUnavailable(_ messageId: String) {
        guard isActive, let index = matches.lastIndex(of: messageId) else { return }
        corpus?.removeAll { $0.messageId == messageId }
        let wasCurrent = currentIndex == index
        matches.remove(at: index)
        if matches.isEmpty {
            currentIndex = nil
        } else if wasCurrent {
            // `index` now names the next newer match, `index - 1` the next older one. Clamp at the
            // ends rather than wrapping past the boundary.
            currentIndex =
                stepsNewer
                ? min(index, matches.count - 1)
                : max(0, index - 1)
        } else if let currentIndex, currentIndex > index {
            self.currentIndex = currentIndex - 1
        }
        // Each failed reveal drops one match, so the chain ends; with none left this is a no-op.
        if wasCurrent { requestNavigation() }
    }

    private func step(to index: Int?) {
        guard isActive, let index else { return }
        currentIndex = index
        requestNavigation()
    }

    private func requestNavigation() {
        guard let messageId = currentMatchMessageId else { return }
        navigation = ConversationSearchNavigation(messageId: messageId)
    }

    // MARK: Matching

    private func reloadCorpus(after delay: Duration) {
        corpusTask?.cancel()
        if hasQuery, corpus == nil { isSearching = true }
        let loadCorpus = loadCorpus
        corpusTask = Task { [weak self] in
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                let entries = try await FFIExecutor.runCancellable { checkCancellation in
                    try loadCorpus(checkCancellation)
                }
                guard let self, !Task.isCancelled else { return }
                self.corpusTask = nil
                self.corpus = entries
                self.didFail = false
                self.scheduleMatching(debounce: .zero)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.corpusTask = nil
                // A failed refresh keeps the history already read; only a first read fails the search.
                if self.corpus == nil {
                    self.didFail = true
                    self.isSearching = false
                }
            }
        }
    }

    private func scheduleMatching(debounce: Duration) {
        matchTask?.cancel()
        matchTask = nil
        let tokens = GlobalMessageSearchText.tokens(in: query)
        guard !tokens.isEmpty else {
            matches = []
            currentIndex = nil
            isSearching = false
            return
        }
        // Without a corpus the read in flight schedules this again when it lands.
        guard let corpus else {
            isSearching = !didFail
            return
        }
        isSearching = true
        let exclusions = exclusions
        matchTask = Task { [weak self] in
            if debounce > .zero {
                do { try await Task.sleep(for: debounce) } catch { return }
            }
            let found = await Task.detached(priority: .userInitiated) {
                ConversationSearchEngine.matches(tokens: tokens, in: corpus, excluding: exclusions)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.matchTask = nil
            self.apply(found)
        }
    }

    private func apply(_ found: [String]) {
        let anchor = currentMatchMessageId
        matches = found
        isSearching = false
        if scrollsOnNextResult {
            scrollsOnNextResult = false
            stepsNewer = false
            let preferred = preferredAnchorMessageId
            preferredAnchorMessageId = nil
            currentIndex =
                ConversationSearchEngine.reanchoredIndex(of: preferred, in: found)
                ?? ConversationSearchEngine.initialIndex(matchCount: found.count)
            requestNavigation()
        } else {
            // A recount never moves the reader. When their match is gone (edited, deleted, blocked)
            // or they had none (a match arrived after "No matches"), the counter shows the total
            // without a position, and the next step lands on the newest match.
            currentIndex = ConversationSearchEngine.reanchoredIndex(of: anchor, in: found)
        }
    }
}

import Foundation

/// One conversation window as Read Aloud sees it: every row it holds, in order.
nonisolated struct ReadAloudWindow: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let messageId: String
        let senderAccountIdHex: String
        let source: MessageTranslationSource
        /// When this Mac received the message, in seconds since 1970.
        var receivedAt: UInt64
        /// What reading the row aloud would say; nil for a row Auto-Read passes over: the
        /// account's own, a deleted or imported one, or one with no words.
        var request: ReadAloudRequest?
    }

    var rows: [Row]
    /// The first message MarmotKit reports unread, nil when none is.
    var firstUnreadMessageId: String?
    var hasMoreBefore = false
    var hasMoreAfter = false
}

/// The messages waiting to be read after the current one, for the one chat Auto-Read follows.
///
/// Every message is taken once: a row counts as an arrival only when it was not in the previous
/// window, sits below a row that was, and was received since listening started. So history is never
/// read, whether it was paged or moved into the window or came back into it, as a sender's messages
/// do when they are unblocked.
nonisolated struct ReadAloudQueue: Equatable, Sendable {
    /// The most that waits. A longer wait drops its oldest messages, so what is left is the newest
    /// messages with no gap among them.
    static let limit = 50

    /// What of the first window is to be read. Everything else in it was there before listening
    /// started.
    enum Baseline: Equatable, Sendable {
        /// Nothing: only what arrives from now on.
        case arrivalsOnly
        /// From this message on, the first unread one when the chat was opened.
        case unread(from: String)
        /// From the first message still unread when the window is read.
        case stillUnread
    }

    private(set) var requests: [ReadAloudRequest] = []
    /// The last window that had rows, or an empty one when there has been no other.
    private var lastWindow: ReadAloudWindow?
    /// When listening started, in seconds since 1970.
    private let since: UInt64

    init(since: UInt64 = 0) {
        self.since = since
    }

    var isEmpty: Bool { requests.isEmpty }

    /// Takes a window: refreshes what waits (an edit is read as edited, a deleted message goes) and
    /// appends what arrived. What waits and is no longer in the window stays as it was last seen, so
    /// it has to be looked up before it is read (`isInLastWindow`).
    ///
    /// `after` is the message being read, which starts the unread messages when it is among them;
    /// `heard` is what was already read aloud and is not read again.
    mutating func absorb(
        _ window: ReadAloudWindow, baseline: Baseline = .arrivalsOnly, after currentId: String? = nil,
        heard: Set<String> = []
    ) {
        let rowsById = Dictionary(window.rows.map { ($0.messageId, $0) }, uniquingKeysWith: { _, last in last })
        requests = requests.compactMap { waiting in
            guard let row = rowsById[waiting.messageId] else { return waiting }
            return row.request
        }

        let arrivals: ArraySlice<ReadAloudWindow.Row>
        if let lastWindow {
            let lastWindowIds = Set(lastWindow.rows.map(\.messageId))
            let firstKnown = window.rows.firstIndex { lastWindowIds.contains($0.messageId) }
            arrivals =
                window.rows[(firstKnown ?? 0)...]
                .filter { !lastWindowIds.contains($0.messageId) && $0.receivedAt >= since }[...]
        } else {
            arrivals = Self.unread(in: window, baseline: baseline, after: currentId)
        }
        append(arrivals, after: currentId, heard: heard)

        // A window that is empty for a moment must not make the whole chat an arrival.
        if !window.rows.isEmpty || lastWindow == nil {
            lastWindow = window
        }
    }

    /// Appends what is unread after `currentId` in the last window, for a session the listener starts
    /// in a chat that was followed only for what arrives.
    mutating func appendUnread(after currentId: String, heard: Set<String>) {
        guard let lastWindow else { return }
        append(
            Self.unread(in: lastWindow, baseline: .stillUnread, after: currentId), after: currentId, heard: heard)
    }

    private mutating func append(
        _ rows: ArraySlice<ReadAloudWindow.Row>, after currentId: String?, heard: Set<String>
    ) {
        let waitingIds = Set(requests.map(\.messageId))
        requests += rows.compactMap(\.request).filter {
            $0.messageId != currentId && !heard.contains($0.messageId) && !waitingIds.contains($0.messageId)
        }
        requests = requests.suffix(Self.limit)
    }

    func isInLastWindow(messageId: String) -> Bool {
        lastWindow?.rows.contains { $0.messageId == messageId } == true
    }

    mutating func popFirst() -> ReadAloudRequest? {
        requests.isEmpty ? nil : requests.removeFirst()
    }

    /// Drops what waits and keeps knowing what has been seen.
    mutating func discardWaiting() {
        requests = []
    }

    /// MarmotKit replaced the chat with another that has the same messages. The last window moves too:
    /// `appendUnread` takes from it until the new chat's first one is in.
    mutating func move(to groupIdHex: String) {
        for index in requests.indices { requests[index].groupIdHex = groupIdHex }
        guard var window = lastWindow else { return }
        for index in window.rows.indices { window.rows[index].request?.groupIdHex = groupIdHex }
        lastWindow = window
    }

    mutating func remove(messageId: String) {
        requests.removeAll { $0.messageId == messageId }
    }

    private static func unread(
        in window: ReadAloudWindow, baseline: Baseline, after currentId: String?
    ) -> ArraySlice<ReadAloudWindow.Row> {
        let firstUnread: String?
        switch baseline {
        case .arrivalsOnly: firstUnread = nil
        case .unread(let id): firstUnread = id
        case .stillUnread: firstUnread = window.firstUnreadMessageId
        }
        guard let firstUnread else { return [] }
        var start: Int
        if let index = window.rows.firstIndex(where: { $0.messageId == firstUnread }) {
            start = index
        } else if window.hasMoreBefore {
            // More unread than the window holds: all of it is.
            start = 0
        } else {
            return []
        }
        if let currentId, let current = window.rows.firstIndex(where: { $0.messageId == currentId }) {
            start = max(start, current + 1)
        }
        return window.rows[start...]
    }
}

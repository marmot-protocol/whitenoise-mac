import Foundation
import MarmotKit

/// What a feed reports to `ReadAloudViewModel`.
nonisolated enum ReadAloudFeedEvent: Equatable, Sendable {
    case window(ReadAloudWindow)
    /// The conversation cannot be followed: `sourceGone` when MarmotKit says the chat or the message
    /// is not there anymore, else reading it keeps failing. The feed has ended, except that one for
    /// the newest messages goes on trying while the chat is there.
    case failed(sourceGone: Bool)
}

/// Which part of a conversation a feed follows.
nonisolated enum ReadAloudFeedTarget: Equatable, Sendable {
    /// The newest messages, for arrivals.
    case tail
    /// One message and the rows around it: for its edits and its deletion, and for what comes after it
    /// when the listener chose where to start.
    case message(String)
}

@MainActor
protocol ReadAloudFeeding: AnyObject {
    /// Ends the feed. Nothing is reported afterwards.
    func stop()
}

/// Follows a conversation for Read Aloud through a window of its own. The open chat's window goes
/// when the listener leaves the chat, and while they scroll back it can stop taking arrivals.
///
/// MarmotKit ends a window for good when it replaces the worker behind it, so an ended window is
/// opened again. A chat that is gone ends the feed. So do `maximumFailures` failed opens in a row when
/// it follows one message; the newest messages are tried again for as long as they are followed.
@MainActor
final class ReadAloudFeed: ReadAloudFeeding {
    static let maximumFailures = 3
    /// More than `ReadAloudQueue.limit`, since not every row is one to read.
    static let tailRows: UInt32 = 100
    /// MarmotKit puts the message in the middle, so about half of these come after it.
    static let messageRows: UInt32 = 41

    private let account: AccountItem
    private let groupIdHex: String
    private let target: ReadAloudFeedTarget
    private let runtime: any MarmotRuntime
    private let nicknames: @MainActor () -> ContactNicknames
    private let onEvent: @MainActor (ReadAloudFeedEvent) -> Void
    private var task: Task<Void, Never>?
    /// The rows of the last window, so only new and changed ones are prepared again.
    private var prepared: [String: (record: TimelineMessageRecordFfi, row: ReadAloudWindow.Row)] = [:]

    init(
        account: AccountItem,
        groupIdHex: String,
        target: ReadAloudFeedTarget,
        runtime: any MarmotRuntime,
        nicknames: @escaping @MainActor () -> ContactNicknames = { .none },
        onEvent: @escaping @MainActor (ReadAloudFeedEvent) -> Void
    ) {
        self.account = account
        self.groupIdHex = groupIdHex
        self.target = target
        self.runtime = runtime
        self.nicknames = nicknames
        self.onEvent = onEvent
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        var retry = StreamRetryDelay()
        var failures = 0
        while !Task.isCancelled {
            do {
                try await followWindow {
                    failures = 0
                    retry.reset()
                }
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                let sourceGone = Self.isSourceGone(error)
                if sourceGone || failures >= Self.maximumFailures {
                    onEvent(.failed(sourceGone: sourceGone))
                    if sourceGone || target != .tail { return }
                }
            }
            try? await retry.wait()
        }
    }

    private func followWindow(didOpen: () -> Void) async throws {
        let mode: ConversationOpenModeFfi
        let messageId: String?
        let rows: UInt32
        switch target {
        case .tail: (mode, messageId, rows) = (.latest, nil, Self.tailRows)
        case .message(let id): (mode, messageId, rows) = (.message, id, Self.messageRows)
        }
        let subscription = try await runtime.openConversationWindow(
            accountRef: account.accountRef, groupIdHex: groupIdHex, mode: mode, messageIdHex: messageId,
            initialRows: rows, timeoutMs: 0)
        do {
            guard let initial = runtime.conversationWindowSnapshot(subscription: subscription) else {
                throw MarmotKitError.ConversationWindowClosed
            }
            try await report(initial)
            didOpen()
            while let next = try await runtime.nextConversationWindowSnapshot(subscription: subscription) {
                try await report(next)
            }
        } catch {
            await runtime.cancelConversationWindow(subscription: subscription)
            throw error
        }
        await runtime.cancelConversationWindow(subscription: subscription)
    }

    private func report(_ snapshot: ConversationWindowSnapshotFfi) async throws {
        let rows = try await rows(in: snapshot)
        try Task.checkCancellation()
        onEvent(
            .window(
                ReadAloudWindow(
                    rows: rows,
                    firstUnreadMessageId: snapshot.readState.unreadCount > 0
                        ? snapshot.readState.firstUnreadMessageIdHex : nil,
                    hasMoreBefore: snapshot.hasMoreBefore,
                    hasMoreAfter: snapshot.hasMoreAfter)))
    }

    private func rows(in snapshot: ConversationWindowSnapshotFfi) async throws -> [ReadAloudWindow.Row] {
        let records = snapshot.messages.map(\.timeline)
        let changed = records.filter { prepared[$0.messageIdHex]?.record != $0 }
        if !changed.isEmpty {
            let mentionNames = snapshot.mentionNames(
                activeAccount: account, nicknames: nicknames(),
                npubForAccountIdHex: { runtime.npub(accountIdHex: $0) })
            let accountIdHex = account.accountIdHex
            // History from another device is no arrival, but reading on from a chosen message includes it.
            let readsImported = target != .tail
            // Rendering a message's Markdown is the costly part.
            let rows = try await FFIExecutor.run {
                Self.rows(
                    from: changed, accountIdHex: accountIdHex, mentionNames: mentionNames,
                    readsImported: readsImported)
            }
            for (record, row) in zip(changed, rows) {
                prepared[record.messageIdHex] = (record, row)
            }
        }
        let present = Set(records.map(\.messageIdHex))
        prepared = prepared.filter { present.contains($0.key) }
        // Nothing in an invitation not yet accepted is read by itself.
        let readsNothing = snapshot.pendingConfirmation
        return records.compactMap { record in
            guard var row = prepared[record.messageIdHex]?.row else { return nil }
            if readsNothing { row.request = nil }
            return row
        }
    }

    nonisolated private static func rows(
        from records: [TimelineMessageRecordFfi], accountIdHex: String, mentionNames: MarkdownMentionNames,
        readsImported: Bool
    ) -> [ReadAloudWindow.Row] {
        let messages = MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: accountIdHex,
            mentionNames: mentionNames)
        return zip(records, messages).map { record, message in
            let isPassedOver =
                message.isOutgoing || (message.isImportedHistory && !readsImported) || message.agent?.item != nil
            return ReadAloudWindow.Row(
                messageId: record.messageIdHex,
                senderAccountIdHex: record.sender,
                source: MessageTranslationSource(plaintext: record.plaintext, isDeleted: record.deleted),
                receivedAt: record.receivedAt,
                request: isPassedOver ? nil : ReadAloudRequest(message: message))
        }
    }

    private static func isSourceGone(_ error: any Error) -> Bool {
        switch error as? MarmotKitError {
        case .UnknownGroup, .GroupRemoved, .ConversationWindowMessageNotRetained, .ConversationWindowInvalidTarget:
            true
        default:
            false
        }
    }
}

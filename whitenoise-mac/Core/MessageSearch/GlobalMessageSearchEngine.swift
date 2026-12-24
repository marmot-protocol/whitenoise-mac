//
//  GlobalMessageSearchEngine.swift
//  whitenoise-mac
//
//  Account-wide message search on MDK's timeline query: MDK matches and pages, the host drops what
//  MDK cannot filter yet and names the senders.
//

import Foundation
import MarmotKit

/// One load of search results and where the next one starts. An empty `results` with a cursor is
/// valid: every row MDK matched in this load was one the host has to hide.
nonisolated struct GlobalMessageSearchPage: Equatable, Sendable {
    var results: [GlobalMessageSearchResult]
    /// `nil` once MDK holds no older match.
    var nextCursor: MessageSearchCursor?

    init(results: [GlobalMessageSearchResult] = [], nextCursor: MessageSearchCursor? = nil) {
        self.results = results
        self.nextCursor = nextCursor
    }
}

nonisolated enum GlobalMessageSearchEngine {
    /// Native pages one `searchPage` load may read when the host hides every row MDK returned, so a
    /// run of hidden matches never turns one scroll into a read of the whole history.
    static let maxNativePagesPerLoad = 4

    private struct Hit {
        let record: TimelineMessageRecordFfi
        let chatTitle: String
        let snippetSourceText: String
    }

    /// The next page of matches for `query` and `filters` across `scopes`, newest first, starting
    /// below `cursor` (the newest matches when `nil`). MDK applies text, chat, sender, and date
    /// filters before `limit`; rows from chats outside `scopes` or hidden/expired on the host are
    /// dropped here.
    static func searchPage(
        client: any MarmotRuntime,
        accountRef: String,
        localAccountId: String,
        localDisplayName: String,
        nicknames: ContactNicknames = .none,
        scopes: [GlobalMessageSearchScope],
        blockedSenders: Set<String> = [],
        query: String,
        filters: MessageSearchFilters = .none,
        calendar: Calendar = .autoupdatingCurrent,
        cursor: MessageSearchCursor? = nil,
        now: Date = Date(),
        checkCancellation: @escaping @Sendable () throws -> Void
    ) throws -> GlobalMessageSearchPage {
        let needle = MessageSearchQuery.needle(from: query)
        guard needle != nil || !filters.isEmpty, !scopes.isEmpty else {
            return GlobalMessageSearchPage()
        }
        let scopesById = Dictionary(scopes.map { ($0.groupId, $0) }, uniquingKeysWith: { first, _ in first })
        let filterGroupId = filters.normalizedGroupIdHex
        if let filterGroupId, scopesById[filterGroupId] == nil {
            return GlobalMessageSearchPage()
        }
        let filterSender = filters.normalizedSenderAccountIdHex
        if let filterSender,
            filterSender != localAccountId.lowercased(),
            blockedSenders.contains(filterSender)
        {
            return GlobalMessageSearchPage()
        }
        let dateBounds = filters.normalizedDateRange?.unixBounds(calendar: calendar)
        if dateBounds?.isEmptyWindow == true {
            return GlobalMessageSearchPage()
        }

        var hits: [Hit] = []
        var seen = Set<String>()
        var pageCursor = cursor
        var nextCursor: MessageSearchCursor?

        for _ in 0..<maxNativePagesPerLoad {
            try checkCancellation()
            let page = try client.timelineMessages(
                accountRef: accountRef,
                query: MessageSearchQuery.ffiQuery(
                    needle: needle,
                    groupIdHex: filterGroupId,
                    sender: filterSender,
                    since: dateBounds?.since,
                    until: dateBounds?.until,
                    cursor: pageCursor
                )
            )

            for record in page.messages.reversed() {
                if let filterGroupId, record.groupIdHex != filterGroupId { continue }
                guard let scope = scopesById[record.groupIdHex],
                    MessageSearchQuery.admits(
                        record,
                        hiddenMessageIds: scope.hiddenMessageIDs ?? [],
                        blockedSenders: blockedSenders,
                        now: now
                    ),
                    let snippetSource = snippetSourceText(for: record),
                    seen.insert("\(record.groupIdHex):\(record.messageIdHex)").inserted
                else { continue }
                hits.append(Hit(record: record, chatTitle: scope.title, snippetSourceText: snippetSource))
            }

            guard page.hasMoreBefore, let oldest = page.messages.first else {
                nextCursor = nil
                break
            }
            let advanced = MessageSearchCursor(record: oldest)
            guard advanced != pageCursor else {
                nextCursor = nil
                break
            }
            pageCursor = advanced
            nextCursor = advanced
            if !hits.isEmpty { break }
        }

        return GlobalMessageSearchPage(
            results: try resolvedResults(
                from: hits,
                client: client,
                localAccountId: localAccountId,
                localDisplayName: localDisplayName,
                nicknames: nicknames,
                needle: needle,
                checkCancellation: checkCancellation
            ),
            nextCursor: nextCursor
        )
    }

    /// Re-verifies that a previously listed result still exists and remains admissible in MDK
    /// before opening it, so deleted, invalidated, locally hidden, blocked, or retention-expired
    /// messages do not reopen from a stale result row.
    static func isResultAdmissible(
        _ result: GlobalMessageSearchResult,
        client: any MarmotRuntime,
        accountRef: String,
        scopes: [GlobalMessageSearchScope],
        blockedSenders: Set<String> = [],
        now: Date = Date(),
        checkCancellation: @escaping @Sendable () throws -> Void
    ) throws -> Bool {
        try checkCancellation()
        guard let scope = scopes.first(where: { $0.groupId == result.groupId }) else { return false }
        let hiddenIds = scope.hiddenMessageIDs ?? []
        if hiddenIds.contains(result.messageId) { return false }
        if !result.senderId.isEmpty, blockedSenders.contains(result.senderId.lowercased()) { return false }
        if MessageSearchQuery.isRetentionExpired(expiresAt: result.retentionExpiresAt, now: now) { return false }

        let since = result.timelineAt
        let until: UInt64? = result.timelineAt < UInt64.max ? result.timelineAt + 1 : nil
        let sender = result.senderId.isEmpty ? nil : result.senderId
        var cursor: MessageSearchCursor?

        for _ in 0..<maxNativePagesPerLoad {
            try checkCancellation()
            let page = try client.timelineMessages(
                accountRef: accountRef,
                query: MessageSearchQuery.ffiQuery(
                    needle: nil,
                    groupIdHex: result.groupId,
                    sender: sender,
                    since: since,
                    until: until,
                    cursor: cursor
                )
            )
            if let match = page.messages.first(where: { $0.messageIdHex == result.messageId }) {
                return MessageSearchQuery.admits(
                    match,
                    hiddenMessageIds: hiddenIds,
                    blockedSenders: blockedSenders,
                    now: now
                ) && snippetSourceText(for: match) != nil
            }
            guard page.hasMoreBefore, let oldest = page.messages.first else { break }
            let advanced = MessageSearchCursor(record: oldest)
            guard advanced != cursor else { break }
            cursor = advanced
        }
        return false
    }

    /// The newest match in each chat of `scopes`, for the sidebar's chat rows. Each chat is one MDK
    /// query narrowed to that chat, so no chat's history is read on the host. Unlike `searchPage`
    /// it reads on until a chat's newest admissible match: this is one answer per chat that no
    /// caller can resume, and every row MDK returns already matches, so the cost is in matches.
    static func searchLatestByChat(
        hiddenIdsByChat: [String: Set<String>] = [:],
        blockedSenders: Set<String> = [],
        client: any MarmotRuntime,
        accountRef: String,
        localAccountId: String,
        localDisplayName: String,
        nicknames: ContactNicknames = .none,
        scopes: [GlobalMessageSearchScope],
        query: String,
        now: Date = Date(),
        checkCancellation: @escaping @Sendable () throws -> Void
    ) throws -> [GlobalMessageSearchResult] {
        guard let needle = MessageSearchQuery.needle(from: query) else { return [] }

        var newestHits: [Hit] = []
        newestHits.reserveCapacity(scopes.count)

        for scope in scopes {
            try checkCancellation()
            let hiddenIds = hiddenIdsByChat[scope.groupId] ?? scope.hiddenMessageIDs ?? []
            var cursor: MessageSearchCursor?

            searchScope: while true {
                try checkCancellation()
                let page = try client.timelineMessages(
                    accountRef: accountRef,
                    query: MessageSearchQuery.ffiQuery(needle: needle, groupIdHex: scope.groupId, cursor: cursor)
                )

                for record in page.messages.reversed()
                where record.groupIdHex == scope.groupId
                    && MessageSearchQuery.admits(
                        record,
                        hiddenMessageIds: hiddenIds,
                        blockedSenders: blockedSenders,
                        now: now
                    )
                {
                    guard let snippetSource = snippetSourceText(for: record) else { continue }
                    newestHits.append(Hit(record: record, chatTitle: scope.title, snippetSourceText: snippetSource))
                    break searchScope
                }

                guard page.hasMoreBefore, let oldest = page.messages.first else { break }
                let advanced = MessageSearchCursor(record: oldest)
                guard advanced != cursor else { break }
                cursor = advanced
            }
        }

        newestHits.sort { isNewer($0.record, than: $1.record) }
        return try resolvedResults(
            from: newestHits,
            client: client,
            localAccountId: localAccountId,
            localDisplayName: localDisplayName,
            nicknames: nicknames,
            needle: needle,
            checkCancellation: checkCancellation
        )
    }

    private static func resolvedResults(
        from hits: [Hit],
        client: any MarmotRuntime,
        localAccountId: String,
        localDisplayName: String,
        nicknames: ContactNicknames = .none,
        needle: String?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) throws -> [GlobalMessageSearchResult] {
        try checkCancellation()
        let senderIds = Set(hits.map(\.record.sender))
        var senderNames: [String: String] = [
            localAccountId: PeerDisplayText.sanitize(localDisplayName) ?? abbreviated(localAccountId)
        ]
        for senderId in senderIds where senderId != localAccountId {
            try checkCancellation()
            // The viewer's private nickname outranks the published sources, exactly as it does in
            // the timeline projection. `chatTitle` needs no equivalent: the scopes it comes from
            // are the already-nicknamed chat rows.
            if let nickname = nicknames.nickname(forContactAccountIdHex: senderId) {
                senderNames[senderId] = nickname
                continue
            }
            let profile = try? client.userProfile(accountIdHex: senderId)
            senderNames[senderId] =
                firstNonBlank([
                    PeerDisplayText.sanitize(profile?.displayName),
                    PeerDisplayText.sanitize(profile?.name),
                    PeerDisplayText.sanitize(client.displayName(accountIdHex: senderId)),
                ]) ?? abbreviated(senderId)
        }

        return hits.map { hit in
            let record = hit.record
            return GlobalMessageSearchResult(
                messageId: record.messageIdHex,
                groupId: record.groupIdHex,
                chatTitle: hit.chatTitle,
                senderName: senderNames[record.sender] ?? abbreviated(record.sender),
                isOutgoing: record.sender == localAccountId,
                timelineAt: record.timelineAt,
                // MDK matched the needle as one literal string, so the snippet centers on all of it,
                // found by the same rule rather than the looser token one. Filter-only searches
                // have no text needle and render the message's bounded leading excerpt (or its
                // media/sticker/GIF preview label when the plaintext is blank).
                snippet: GlobalMessageSearchText.snippet(from: hit.snippetSourceText, literal: needle ?? ""),
                senderId: record.sender,
                retentionExpiresAt: record.retentionExpiresAt
            )
        }
    }

    /// Resolves non-empty display text for a search snippet: plaintext when present (with GIPHY
    /// envelopes mapped to their preview label), falling back to sticker or media preview labels
    /// for captionless attachments so filter-only searches never render empty bubbles. Returns
    /// `nil` for blank non-media rows so they are excluded.
    static func snippetSourceText(for record: TimelineMessageRecordFfi) -> String? {
        let mediaAttachments = MessageMediaParser.attachments(
            resolvedMedia: record.media,
            mediaJson: record.mediaJson,
            tags: record.tags,
            messageIdHex: record.messageIdHex
        )
        if mediaAttachments.isEmpty,
            let giphyLabel = RemoteGiphyMedia.envelopePreviewText(for: record.plaintext)
        {
            return giphyLabel
        }
        if !record.plaintext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return record.plaintext
        }
        if record.sticker != nil, mediaAttachments.isEmpty {
            return L10n.string("Sticker")
        }
        if !mediaAttachments.isEmpty {
            let preview = MessageMediaAttachment.previewText(for: mediaAttachments)
            if !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return preview
            }
        }
        return nil
    }

    /// Newest first in MDK's account-wide search order, `(timelineAt, messageId, groupId)`, group
    /// last as the tie-breaker, so rows from different chats always order the way MDK pages them.
    private static func isNewer(_ lhs: TimelineMessageRecordFfi, than rhs: TimelineMessageRecordFfi) -> Bool {
        if lhs.timelineAt != rhs.timelineAt { return lhs.timelineAt > rhs.timelineAt }
        if lhs.messageIdHex != rhs.messageIdHex { return lhs.messageIdHex > rhs.messageIdHex }
        return lhs.groupIdHex > rhs.groupIdHex
    }

    private static func firstNonBlank(_ values: [String?]) -> String? {
        values.lazy.compactMap { value in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }.first
    }

    private static func abbreviated(_ value: String) -> String {
        guard value.count > 12 else { return value }
        return "\(value.prefix(8))…\(value.suffix(4))"
    }
}

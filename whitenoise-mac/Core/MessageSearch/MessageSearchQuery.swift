//
//  MessageSearchQuery.swift
//  whitenoise-mac
//
//  The typed MDK query behind message search, and the rows the host still has to drop itself.
//

import Foundation
import MarmotKit

/// Where the next page of an account-wide search starts: the oldest row MDK returned. MDK needs all
/// three together for an account-wide `searchWallClock` query, so the cursor is never partial.
nonisolated struct MessageSearchCursor: Equatable, Hashable, Sendable {
    let timelineAt: UInt64
    let messageIdHex: String
    let groupIdHex: String

    init(timelineAt: UInt64, messageIdHex: String, groupIdHex: String) {
        self.timelineAt = timelineAt
        self.messageIdHex = messageIdHex
        self.groupIdHex = groupIdHex
    }

    init(record: TimelineMessageRecordFfi) {
        self.init(timelineAt: record.timelineAt, messageIdHex: record.messageIdHex, groupIdHex: record.groupIdHex)
    }
}

/// MDK filters and pages message search: the text is a literal substring of the message after MDK
/// lowercases both by Unicode rules (`timelineMessages`' `search`, mdk `text_contains`), so
/// `привет` finds `Привет` and `école` finds `ÉCOLE`. The comparison is code unit for code unit with
/// no canonical equivalence: a message stored decomposed (NFD) is not found by the composed needle
/// sent here (mdk #1363 specifies normalized matching). Account-wide pages run newest first by
/// `(timelineAt, messageId, groupId)`. The host only drops what MDK cannot express yet (mdk #1363):
/// non-text rows, deleted or invalidated rows, messages deleted for me, blocked senders, chats
/// outside the search, and messages past their disappearing deadline.
nonisolated enum MessageSearchQuery {
    /// Rows asked of MDK per native page.
    static let pageLimit: UInt32 = 50

    /// The text MDK is asked to find: trimmed and in composed form, so a decomposed accent typed
    /// into the field finds the composed one messages carry. `nil` when nothing is left to find.
    static func needle(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        return trimmed.isEmpty ? nil : trimmed
    }

    /// One MDK search page. `groupIdHex` narrows it to one chat; `nil` searches the whole account,
    /// where the cursor's group is MDK's final tie-breaker.
    static func ffiQuery(
        needle: String?,
        groupIdHex: String? = nil,
        cursor: MessageSearchCursor? = nil,
        limit: UInt32 = pageLimit
    ) -> TimelineMessageQueryFfi {
        TimelineMessageQueryFfi(
            groupIdHex: groupIdHex,
            search: needle,
            sender: nil,
            since: nil,
            until: nil,
            searchWallClock: true,
            cursorGroupId: groupIdHex == nil ? cursor?.groupIdHex : nil,
            before: cursor?.timelineAt,
            beforeMessageId: cursor?.messageIdHex,
            after: nil,
            afterMessageId: nil,
            limit: limit
        )
    }

    /// The message disappeared under its chat's retention but the sweep has not removed it yet.
    /// The same deadline the open conversation schedules its sweep from.
    static func isRetentionExpired(_ record: TimelineMessageRecordFfi, now: Date) -> Bool {
        guard let expiresAt = record.retentionExpiresAt, expiresAt > 0 else { return false }
        let nowSeconds = UInt64(max(0, now.timeIntervalSince1970))
        return expiresAt <= nowSeconds
    }

    /// Whether a row MDK matched may be shown as a search result. MDK already matched the text, so
    /// only what it does not filter is checked here.
    static func admits(
        _ record: TimelineMessageRecordFfi,
        hiddenMessageIds: Set<String>,
        blockedSenders: Set<String>,
        now: Date
    ) -> Bool {
        MessageItem.isTextMessage(record)
            && !record.deleted
            && record.invalidationStatus == nil
            && !hiddenMessageIds.contains(record.messageIdHex)
            && !blockedSenders.contains(record.sender.lowercased())
            && !isRetentionExpired(record, now: now)
    }
}

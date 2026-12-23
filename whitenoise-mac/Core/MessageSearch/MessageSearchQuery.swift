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

/// Inclusive calendar-day date bounds for message search. Converted to MDK's half-open Unix-second
/// bounds (`[since, until)`) using the caller's calendar so local timezone offsets and DST transitions
/// land on exact local day boundaries.
nonisolated struct MessageSearchDateRange: Equatable, Hashable, Sendable {
    struct UnixBounds: Equatable, Sendable {
        let since: UInt64?
        let until: UInt64?
        /// True when both bounds are set and the interval is empty (`since >= until`), or when the
        /// exclusive upper bound falls at or before the Unix epoch.
        let isEmptyWindow: Bool
    }

    var startDate: Date?
    var endDate: Date?

    init(startDate: Date? = nil, endDate: Date? = nil) {
        self.startDate = startDate
        self.endDate = endDate
    }

    var isEmpty: Bool {
        startDate == nil && endDate == nil
    }

    /// Normalizes both endpoints to local start-of-day so time-of-day jitter from a date picker
    /// never triggers duplicate searches.
    func normalized(calendar: Calendar = .autoupdatingCurrent) -> MessageSearchDateRange {
        MessageSearchDateRange(
            startDate: startDate.map { calendar.startOfDay(for: $0) },
            endDate: endDate.map { calendar.startOfDay(for: $0) }
        )
    }

    func unixBounds(calendar: Calendar = .autoupdatingCurrent) -> UnixBounds {
        let since: UInt64? = startDate.map { date in
            let dayStart = calendar.startOfDay(for: date)
            return UInt64(max(0, floor(dayStart.timeIntervalSince1970)))
        }
        var upperBeforeEpoch = false
        let until: UInt64? = endDate.map { date in
            let dayStart = calendar.startOfDay(for: date)
            let nextDayStart =
                calendar.date(byAdding: .day, value: 1, to: dayStart)
                ?? dayStart.addingTimeInterval(86_400)
            let seconds = floor(nextDayStart.timeIntervalSince1970)
            if seconds <= 0 {
                upperBeforeEpoch = true
                return 0
            }
            return UInt64(seconds)
        }
        let inverted = if let since, let until { since >= until } else { false }
        return UnixBounds(since: since, until: until, isEmptyWindow: upperBeforeEpoch || inverted)
    }

    static func today(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> MessageSearchDateRange {
        let day = calendar.startOfDay(for: now)
        return MessageSearchDateRange(startDate: day, endDate: day)
    }

    /// An inclusive range covering `count` calendar days ending on `now` (e.g. `7` for the last
    /// seven days including today).
    static func lastDays(
        _ count: Int,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> MessageSearchDateRange {
        let clampedCount = max(1, count)
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(clampedCount - 1), to: today) ?? today
        return MessageSearchDateRange(startDate: start, endDate: today)
    }
}

/// Narrowing filters applied natively by MDK before pagination `limit`.
nonisolated struct MessageSearchFilters: Equatable, Hashable, Sendable {
    static let none = MessageSearchFilters()

    var groupIdHex: String?
    var senderAccountIdHex: String?
    var dateRange: MessageSearchDateRange?

    init(
        groupIdHex: String? = nil,
        senderAccountIdHex: String? = nil,
        dateRange: MessageSearchDateRange? = nil
    ) {
        self.groupIdHex = groupIdHex
        self.senderAccountIdHex = senderAccountIdHex
        self.dateRange = dateRange
    }

    var normalizedGroupIdHex: String? {
        guard let trimmed = groupIdHex?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    var normalizedSenderAccountIdHex: String? {
        guard let trimmed = senderAccountIdHex?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }

    var normalizedDateRange: MessageSearchDateRange? {
        guard let dateRange, !dateRange.isEmpty else { return nil }
        return dateRange
    }

    var isEmpty: Bool {
        normalizedGroupIdHex == nil && normalizedSenderAccountIdHex == nil && normalizedDateRange == nil
    }

    var activeCount: Int {
        (normalizedGroupIdHex == nil ? 0 : 1)
            + (normalizedSenderAccountIdHex == nil ? 0 : 1)
            + (normalizedDateRange == nil ? 0 : 1)
    }

    func normalized(calendar: Calendar = .autoupdatingCurrent) -> MessageSearchFilters {
        MessageSearchFilters(
            groupIdHex: normalizedGroupIdHex,
            senderAccountIdHex: normalizedSenderAccountIdHex,
            dateRange: normalizedDateRange?.normalized(calendar: calendar)
        )
    }
}

/// Complete search criteria (optional text needle plus optional chat, sender, and date filters).
nonisolated struct MessageSearchRequest: Equatable, Hashable, Sendable {
    let query: String
    let filters: MessageSearchFilters

    init(query: String = "", filters: MessageSearchFilters = .none) {
        self.query = query
        self.filters = filters
    }

    var needle: String? {
        MessageSearchQuery.needle(from: query)
    }

    var isEmpty: Bool {
        needle == nil && filters.isEmpty
    }
}

nonisolated struct MessageSearchChatOption: Identifiable, Equatable, Hashable, Sendable {
    let groupIdHex: String
    let title: String

    var id: String { groupIdHex }
}

nonisolated struct MessageSearchSenderOption: Identifiable, Equatable, Hashable, Sendable {
    let accountIdHex: String
    let displayName: String
    let isSelf: Bool

    var id: String { accountIdHex }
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

    static func hasCriteria(query: String, filters: MessageSearchFilters) -> Bool {
        needle(from: query) != nil || !filters.isEmpty
    }

    /// One MDK search page. `groupIdHex`, `sender`, inclusive `since`, and exclusive `until` are
    /// applied natively by MDK before `limit`; when `groupIdHex` is `nil`, the cursor's group is
    /// MDK's final tie-breaker.
    static func ffiQuery(
        needle: String?,
        groupIdHex: String? = nil,
        sender: String? = nil,
        since: UInt64? = nil,
        until: UInt64? = nil,
        cursor: MessageSearchCursor? = nil,
        limit: UInt32 = pageLimit
    ) -> TimelineMessageQueryFfi {
        TimelineMessageQueryFfi(
            groupIdHex: groupIdHex,
            search: needle,
            sender: sender,
            since: since,
            until: until,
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
        isRetentionExpired(expiresAt: record.retentionExpiresAt, now: now)
    }

    static func isRetentionExpired(expiresAt: UInt64?, now: Date) -> Bool {
        guard let expiresAt, expiresAt > 0 else { return false }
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

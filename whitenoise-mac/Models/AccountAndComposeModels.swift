import Foundation
import MarmotKit

nonisolated struct AccountItem: Identifiable, Hashable, Sendable {
    let id: String
    let accountRef: String
    let displayName: String
    let accountIdHex: String
    let npub: String?
    let initials: String
    let pictureURL: String?
    /// Pre-sanitized avatar URL (`RemoteImageURLPolicy`).
    let sanitizedPictureURL: URL?
    let localSigning: Bool
    let externalSigning: Bool
    let isRunning: Bool
    /// True when the account has been signed out (non-destructive): local data is
    /// retained but it is not active until signed back in.
    let signedOut: Bool
    /// True once another of the account's devices removed this Mac (MDK's `unlinked`). It stays
    /// signed out for good: signing in to it fails with `AccountUnlinked` until it is deleted here.
    let unlinked: Bool

    init(
        id: String,
        accountRef: String,
        displayName: String,
        accountIdHex: String,
        npub: String? = nil,
        initials: String? = nil,
        pictureURL: String? = nil,
        sanitizedPictureURL: URL? = nil,
        localSigning: Bool = true,
        externalSigning: Bool = false,
        isRunning: Bool = true,
        signedOut: Bool = false,
        unlinked: Bool = false
    ) {
        self.id = id
        self.accountRef = accountRef
        self.displayName = displayName
        self.accountIdHex = accountIdHex
        self.npub = npub
        self.initials = initials ?? DisplayText.initials(for: displayName, fallback: accountIdHex)
        self.pictureURL = pictureURL
        self.sanitizedPictureURL =
            sanitizedPictureURL ?? RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        self.localSigning = localSigning
        self.externalSigning = externalSigning
        self.isRunning = isRunning
        self.signedOut = signedOut
        self.unlinked = unlinked
    }
}

nonisolated extension AccountItem {
    static let samples: [AccountItem] = [
        AccountItem(
            id: "account-jeff",
            accountRef: "jeff",
            displayName: "Jeff",
            accountIdHex: "93f7d85ef9279a03e21b7a0f0716db579d45bbab0a664707d0af6c2e2d25aa11",
            initials: "JG"
        ),
        AccountItem(
            id: "account-lab",
            accountRef: "lab",
            displayName: "Lab",
            accountIdHex: "f46f35698b7d724aa0d746c7f6ef463d979df5e45756b7519e87f98535a44c01",
            initials: "LB"
        ),
        AccountItem(
            id: "account-field",
            accountRef: "field",
            displayName: "Field",
            accountIdHex: "20b014f1701db12b8d4732ad506ce310419eb86539913b010fe09f114d9ae51f",
            initials: "FD"
        ),
    ]
}

nonisolated struct NewChatRecipient: Equatable, Sendable {
    let sourceQuery: String
    let memberRef: String
    let accountIdHex: String
    let npub: String
    let displayName: String?
    let publishedDisplayName: String?
    let pictureURL: String?
    /// Pre-sanitized once from the peer-controlled raw URL so recipient rows only read it.
    let sanitizedPictureURL: URL?
    /// MDK's retained copy of the peer's avatar, drawn ahead of `sanitizedPictureURL`.
    let imagePayload: DownloadedMediaPayload?
    /// The published bio. Line breaks are kept — it is prose, not a label — but bidi controls are
    /// stripped so a peer cannot reorder the text around it.
    let about: String?
    /// `displayName` is a nickname standing in for a published name that never resolved. Only the
    /// site that built the label knows: a nickname equal to the published name also leaves
    /// `publishedDisplayName` nil, and there `displayName` *is* public.
    let displayNameIsPrivate: Bool

    init(
        sourceQuery: String,
        memberRef: String,
        accountIdHex: String,
        npub: String,
        displayName: String?,
        publishedDisplayName: String? = nil,
        displayNameIsPrivate: Bool = false,
        pictureURL: String?,
        imagePayload: DownloadedMediaPayload? = nil,
        about: String? = nil
    ) {
        self.sourceQuery = sourceQuery
        self.memberRef = memberRef
        self.accountIdHex = accountIdHex
        self.npub = npub
        self.displayName = PeerDisplayText.sanitize(displayName)
        self.publishedDisplayName = PeerDisplayText.sanitize(publishedDisplayName)
        self.pictureURL = pictureURL
        self.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        self.imagePayload = imagePayload
        self.about = about.flatMap {
            PeerDisplayText.strippingBidiControls($0).trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }
        self.displayNameIsPrivate = displayNameIsPrivate
    }

    /// The reference handed to the core when inviting this person: the normalized member ref, or
    /// the account id hex for a contact known only by key.
    var inviteRef: String {
        memberRef.isEmpty ? accountIdHex : memberRef
    }

    /// The same person under a new label, every other field kept. Rebuilding through `init` at
    /// the call site silently drops whatever was added to the type after that site was written.
    func relabeled(
        displayName: String?, publishedDisplayName: String?, displayNameIsPrivate: Bool
    ) -> NewChatRecipient {
        NewChatRecipient(
            sourceQuery: sourceQuery,
            memberRef: memberRef,
            accountIdHex: accountIdHex,
            npub: npub,
            displayName: displayName,
            publishedDisplayName: publishedDisplayName,
            displayNameIsPrivate: displayNameIsPrivate,
            pictureURL: pictureURL,
            imagePayload: imagePayload,
            about: about
        )
    }

    var title: String {
        displayName ?? DisplayText.short(accountIdHex)
    }

    /// What the contact calls themselves, nickname or not. `publishedDisplayName` is set only
    /// while a nickname overrides it; until then `displayName` *is* the published name, unless it
    /// is a nickname with no published name behind it.
    var profileName: String? {
        publishedDisplayName ?? (displayNameIsPrivate ? nil : displayName)
    }

    var subtitle: String {
        npub.isEmpty ? DisplayText.short(accountIdHex, head: 12, tail: 10) : npub
    }

    func matches(query: String) -> Bool {
        sourceQuery == query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Which panel of the new-chat flow the drawer shows while the composer is visible.
enum ComposePane: Equatable {
    case newChat
    case chooseMembers
    case nameGroup
}

/// A person reachable from the compose flow. Derived from already-loaded chats (direct-chat
/// peers and group rosters) because the core exposes no contact-enumeration call.
nonisolated struct ComposeContact: Identifiable, Equatable, Sendable {
    let accountIdHex: String
    private(set) var npub: String
    let displayName: String?
    let publishedDisplayName: String?
    /// `displayName` is a nickname with no published name behind it; see `NewChatRecipient`.
    let displayNameIsPrivate: Bool
    /// `private(set)` so the only in-place writer is `filling`, which re-derives
    /// `sanitizedPictureURL` alongside it. The two must never disagree.
    private(set) var pictureURL: String?
    private(set) var sanitizedPictureURL: URL?
    let lastActivity: Date?

    var id: String { accountIdHex }

    init(
        accountIdHex: String,
        npub: String,
        displayName: String?,
        publishedDisplayName: String? = nil,
        displayNameIsPrivate: Bool = false,
        pictureURL: String?,
        lastActivity: Date?
    ) {
        self.accountIdHex = accountIdHex
        self.npub = npub
        self.displayName = PeerDisplayText.sanitize(displayName)
        self.publishedDisplayName = PeerDisplayText.sanitize(publishedDisplayName)
        self.displayNameIsPrivate = displayNameIsPrivate
        self.pictureURL = pictureURL
        self.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        self.lastActivity = lastActivity
    }

    var title: String {
        displayName ?? DisplayText.short(npub.isEmpty ? accountIdHex : npub)
    }

    /// What the contact calls themselves, nickname or not; the same rule as `NewChatRecipient`.
    var profileName: String? {
        publishedDisplayName ?? (displayNameIsPrivate ? nil : displayName)
    }

    var searchableNames: [String] {
        [title, publishedDisplayName].compactMap { $0 }
    }

    var subtitle: String {
        DisplayText.short(npub.isEmpty ? accountIdHex : npub, head: 12, tail: 8)
    }

    /// A copy with an empty npub or a missing picture filled in; values already present win.
    ///
    /// Mutates a copy rather than re-invoking the initializer, so a field added to
    /// `ComposeContact` later is carried over instead of silently dropped.
    func filling(npub: String?, pictureURL: String?) -> ComposeContact {
        var copy = self
        if copy.npub.isEmpty, let npub {
            copy.npub = npub
        }
        if copy.pictureURL == nil, let pictureURL {
            copy.pictureURL = pictureURL
            copy.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        }
        return copy
    }

    var memberRef: String {
        npub.isEmpty ? accountIdHex : npub
    }

    var recipient: NewChatRecipient {
        NewChatRecipient(
            sourceQuery: "",
            memberRef: memberRef,
            accountIdHex: accountIdHex,
            npub: npub,
            displayName: displayName,
            publishedDisplayName: publishedDisplayName,
            displayNameIsPrivate: displayNameIsPrivate,
            pictureURL: pictureURL
        )
    }
}

nonisolated enum DisplayText {
    // Cached so per-message timestamp formatting during mapping does not re-resolve the
    // calendar or rebuild a format style for every message.
    private static let calendar = Calendar.autoupdatingCurrent
    private static let timeOnlyStyle = Date.FormatStyle(date: .omitted, time: .shortened)
    private static let dateTimeStyle = Date.FormatStyle(date: .abbreviated, time: .shortened)
    private static let longDateTimeStyle = Date.FormatStyle(date: .long, time: .shortened)
    private static let weekdayStyle = Date.FormatStyle.dateTime.weekday(.wide)
    private static let numericDateStyle = Date.FormatStyle(date: .numeric, time: .omitted)
    private static let completeDateTimeStyle = Date.FormatStyle(date: .complete, time: .shortened)
    private static let shortWeekdayStyle = Date.FormatStyle.dateTime.weekday(.abbreviated)
    private static let shortDayMonthStyle = Date.FormatStyle.dateTime.day().month(.abbreviated)
    private static let wideWeekdayStyle = Date.FormatStyle.dateTime.weekday(.wide)
    // A day header spells the day out ("Saturday, 28 November"), so it never reads as a numeric
    // date beside a time; the year joins only when it is not the current one.
    private static let dayHeaderStyle = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
    private static let dayHeaderWithYearStyle = dayHeaderStyle.year()

    static func short(_ value: String, head: Int = 8, tail: Int = 6) -> String {
        guard value.count > head + tail + 3 else { return value }
        return "\(value.prefix(head))...\(value.suffix(tail))"
    }

    /// Breaks an opaque identifier into fixed-size groups so a reader can check it a chunk at a
    /// time, and so a long key has somewhere to wrap. Matches `formatPublicKey` on the other
    /// clients, which is what makes a displayed npub look the same across them.
    ///
    /// Display only — the grouped string is never what gets copied.
    static func grouped(_ value: String, every size: Int = 4) -> String {
        guard size > 0 else { return value }
        return stride(from: 0, to: value.count, by: size)
            .map { offset in
                let start = value.index(value.startIndex, offsetBy: offset)
                let end = value.index(start, offsetBy: size, limitedBy: value.endIndex) ?? value.endIndex
                return String(value[start..<end])
            }
            .joined(separator: " ")
    }

    static func initials(for value: String, fallback: String) -> String {
        let source = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : value
        let parts =
            source
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            .prefix(2)
        let letters = parts.compactMap(\.first).map { String($0).uppercased() }.joined()
        if !letters.isEmpty { return letters }
        return String(source.prefix(2)).uppercased()
    }

    /// A chat row's time (M-21): the time today, "Yesterday", the weekday's name for the five days
    /// before that, and the locale's numeric date for anything older (or later than today).
    static func relativeTimestamp(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        // `calendar` only decides which day it is; the text keeps the format style's own calendar,
        // as every other date in the app does, and takes just the deciding time zone.
        func inDayTimeZone(_ style: Date.FormatStyle) -> Date.FormatStyle {
            var style = style
            style.timeZone = calendar.timeZone
            return style
        }
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(inDayTimeZone(timeOnlyStyle.locale(AppLanguage.deviceClockLocale(for: locale))))
        }
        // Civil dates rather than a `.day` count between start-of-day instants: on a day that begins
        // at 01:00 (a clock change at midnight) that count can read 0 for adjacent days. Not the
        // day's ordinal in the era either: the era starts on the zone's historical local mean time,
        // minutes off today's offset in many zones, which puts 23:50 and 00:10 on one "day".
        func civilDayNumber(_ instant: Date) -> Int? {
            var day = calendar.dateComponents([.era, .year, .month, .day, .isLeapMonth], from: instant)
            day.hour = 12
            var fixed = Calendar(identifier: calendar.identifier)
            fixed.timeZone = .gmt
            guard let noon = fixed.date(from: day) else { return nil }
            return Int((noon.timeIntervalSinceReferenceDate / 86_400).rounded(.down))
        }
        let daysAgo = civilDayNumber(now).flatMap { nowDay in civilDayNumber(date).map { nowDay - $0 } }
        switch daysAgo {
        case 1:
            return L10n.string("Yesterday", locale: locale)
        // Stops short of seven days, where the weekday would name today's.
        case .some(2...6):
            return date.formatted(inDayTimeZone(weekdayStyle.locale(locale)))
        default:
            return date.formatted(inDayTimeZone(numericDateStyle.locale(locale)))
        }
    }

    /// A message's time, on the Mac's own 12- or 24-hour clock (`AppLanguage.deviceClockLocale`).
    /// Dated when it is not today, for surfaces with no day header above them (edit history, voters).
    static func messageTimestamp(for date: Date, now: Date = Date(), locale: Locale = AppLanguage.currentLocale)
        -> String
    {
        let clockLocale = AppLanguage.deviceClockLocale(for: locale)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(timeOnlyStyle.locale(clockLocale))
        }
        return date.formatted(dateTimeStyle.locale(clockLocale))
    }

    /// The time in a transcript row's footer. The day header above the row (or the pinned date)
    /// already names the day, so the footer never repeats it; `messageDateTime` is its hover help.
    static func messageTime(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(timeOnlyStyle.locale(AppLanguage.deviceClockLocale(for: locale)))
    }

    /// A message's full date and time on the same clock as its footer, for hover help.
    static func messageDateTime(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(longDateTimeStyle.locale(AppLanguage.deviceClockLocale(for: locale)))
    }

    static func dateTimeTimestamp(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(dateTimeStyle.locale(locale))
    }

    static func longDateTimeTimestamp(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(longDateTimeStyle.locale(locale))
    }

    /// A day's number on a fixed count, from `calendar`'s civil date (era, year, month, day). Not
    /// the day's ordinal in the era: the era starts on the zone's historical local mean time,
    /// minutes off today's offset in many zones, which puts 23:50 and 00:10 on one "day".
    private static func civilDayNumber(of instant: Date, in calendar: Calendar) -> Int? {
        var day = calendar.dateComponents([.era, .year, .month, .day, .isLeapMonth], from: instant)
        day.hour = 12
        var fixed = Calendar(identifier: calendar.identifier)
        fixed.timeZone = .gmt
        guard let noon = fixed.date(from: day) else { return nil }
        return Int((noon.timeIntervalSinceReferenceDate / 86_400).rounded(.down))
    }

    /// A day header's title: "Today", "Yesterday", the weekday for the five days before that, and
    /// the spelled-out day and month for anything older (or later), with the year when it is not
    /// this one. Every word comes from `locale`, the app's language.
    static func timelineDayLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        // Civil dates rather than a `.day` count between start-of-day instants: on a day that begins
        // at 01:00 (a clock change at midnight) that count can read 0 for adjacent days.
        let daysAgo = civilDayNumber(of: now, in: calendar).flatMap { nowDay in
            civilDayNumber(of: date, in: calendar).map { nowDay - $0 }
        }
        var style: Date.FormatStyle
        switch daysAgo {
        case 0:
            return L10n.string("Today", locale: locale)
        case 1:
            return L10n.string("Yesterday", locale: locale)
        // Stops short of seven days, where the weekday would name today's.
        case .some(2...6):
            style = wideWeekdayStyle.locale(locale)
        default:
            style = spelledOutDayStyle(for: date, now: now, calendar: calendar).locale(locale)
        }
        // `calendar` decides which day it is; the text keeps the format style's own calendar, as
        // every other date in the app does, and takes just the deciding time zone.
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// A deadline's full date and time, such as a poll's end in its hover help: the spelled-out
    /// date with its weekday, and the time in the transcript's own shortened style on the Mac's
    /// clock, so it reads like every other time in the chat.
    static func longDayTimestamp(
        for date: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        var style = completeDateTimeStyle.locale(AppLanguage.deviceClockLocale(for: locale))
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// A deadline short enough for a footer line, such as a poll's end: the time alone today, the
    /// abbreviated weekday and the time within the coming week, otherwise the abbreviated day and
    /// month (with the year when it is not this one) and the time. The time is always the
    /// transcript's shortened style on the Mac's clock; `longDayTimestamp` is its hover help.
    static func shortDeadline(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        var timeStyle = timeOnlyStyle.locale(AppLanguage.deviceClockLocale(for: locale))
        timeStyle.timeZone = calendar.timeZone
        let time = date.formatted(timeStyle)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        // Civil dates rather than a `.day` count between start-of-day instants: on a day that begins
        // at 01:00 (a clock change at midnight) that count can read 0 for adjacent days.
        let daysAhead = civilDayNumber(of: date, in: calendar).flatMap { day in
            civilDayNumber(of: now, in: calendar).map { day - $0 }
        }
        var dayStyle: Date.FormatStyle
        switch daysAhead {
        // Stops short of seven days, where the weekday would name today's.
        case .some(1...6):
            dayStyle = shortWeekdayStyle
        default:
            dayStyle =
                calendar.isDate(date, equalTo: now, toGranularity: .year)
                ? shortDayMonthStyle : shortDayMonthStyle.year()
        }
        dayStyle = dayStyle.locale(locale)
        dayStyle.timeZone = calendar.timeZone
        // Two separately formatted parts: a format style that names the weekday cannot also use the
        // locale's shortened time pattern, and the time has to match the rest of the transcript.
        return "\(date.formatted(dayStyle)) \(time)"
    }

    private static func spelledOutDayStyle(for date: Date, now: Date, calendar: Calendar) -> Date.FormatStyle {
        calendar.isDate(date, equalTo: now, toGranularity: .year) ? dayHeaderStyle : dayHeaderWithYearStyle
    }
}

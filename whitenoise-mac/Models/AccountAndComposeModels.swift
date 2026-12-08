import Foundation
import MarmotKit

struct AccountItem: Identifiable, Hashable {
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

    nonisolated init(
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

extension AccountItem {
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

struct NewChatRecipient: Equatable {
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
struct ComposeContact: Identifiable, Equatable {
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
    private static let weekdayStyle = Date.FormatStyle.dateTime.weekday(.abbreviated)
    private static let monthDayStyle = Date.FormatStyle.dateTime.month(.abbreviated).day()
    private static let dayHeaderStyle = Date.FormatStyle(date: .abbreviated, time: .omitted)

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

    static func relativeTimestamp(for date: Date, now: Date = Date(), locale: Locale = AppLanguage.currentLocale)
        -> String
    {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(timeOnlyStyle.locale(AppLanguage.twelveHourLocale(for: locale)))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) {
            return date.formatted(weekdayStyle.locale(locale))
        }
        return date.formatted(monthDayStyle.locale(locale))
    }

    /// A message's time, on the Mac's own 12- or 24-hour clock (`AppLanguage.deviceClockLocale`).
    static func messageTimestamp(for date: Date, now: Date = Date(), locale: Locale = AppLanguage.currentLocale)
        -> String
    {
        let clockLocale = AppLanguage.deviceClockLocale(for: locale)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(timeOnlyStyle.locale(clockLocale))
        }
        return date.formatted(dateTimeStyle.locale(clockLocale))
    }

    static func dateTimeTimestamp(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(dateTimeStyle.locale(locale))
    }

    static func longDateTimeTimestamp(for date: Date, locale: Locale = AppLanguage.currentLocale) -> String {
        date.formatted(longDateTimeStyle.locale(locale))
    }

    static func timelineDayLabel(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return L10n.string("Today")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.string("Yesterday")
        }
        return date.formatted(dayHeaderStyle.locale(locale))
    }
}

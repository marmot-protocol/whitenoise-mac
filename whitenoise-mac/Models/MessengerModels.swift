import AVFoundation
import AppKit
import Foundation
import ImageIO
import MarmotKit
import UniformTypeIdentifiers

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

/// Whether the local account is still a member of a group, and if not, whether it
/// left voluntarily or was removed. Mirrors the FFI's `SelfMembershipFfi`: ended
/// chats stay in the list so the history remains readable, but the core rejects
/// sends to them (`invalid_transition`), so the composer must not offer to send.
nonisolated enum ChatSelfMembership: Hashable {
    case member
    case left
    case removed
    /// This device left the chat, but the account is still in it through another of its devices.
    /// MDK asks hosts not to call that a removal: the person was not removed, this Mac was.
    case deviceRemoved

    /// One-word name for the ended state (the inspector's developer section), `nil` while still a
    /// member. The sidebar row says it in a sentence instead — see `ChatItem.previewNotice(locale:)`.
    var statusLabel: String? {
        switch self {
        case .member:
            return nil
        case .left:
            return L10n.string("Left")
        case .removed:
            return L10n.string("Removed")
        case .deviceRemoved:
            return L10n.string("Device removed")
        }
    }

    /// One-line explanation of the ended membership, used by the sidebar row's preview line and the
    /// composer notice. `nil` while still a member.
    var endedDescription: String? {
        endedDescription(locale: AppLanguage.currentLocale)
    }

    /// The same line resolved against a caller-supplied locale, for the surfaces that are not
    /// rebuilt on a language switch — see `ChatItem.previewNotice(locale:)`.
    func endedDescription(locale: Locale) -> String? {
        switch self {
        case .member:
            return nil
        case .left:
            return L10n.string("You left this group", locale: locale)
        case .removed:
            return L10n.string("You were removed from this group", locale: locale)
        case .deviceRemoved:
            return L10n.string("This device is no longer in this chat", locale: locale)
        }
    }

    /// SF Symbol shown alongside the ended state, `nil` while still a member.
    var endedSymbolName: String? {
        switch self {
        case .member:
            return nil
        case .left:
            return "rectangle.portrait.and.arrow.right"
        case .removed:
            return "person.fill.xmark"
        case .deviceRemoved:
            return "laptopcomputer.slash"
        }
    }

    /// Secondary line shown under `endedDescription` wherever the ended state is
    /// explained (composer notice, group details).
    static var endedHistoryExplanation: String {
        L10n.string("You can keep reading the history, but new messages can't be sent.")
    }
}

nonisolated struct ChatItem: Identifiable, Hashable {
    let id: String
    var title: String
    var publishedTitle: String?
    let subtitle: String
    /// The chat's last message as the row draws it, or empty when the chat has none.
    ///
    /// Deliberately *not* pre-filled with a "No messages yet" placeholder: what an empty chat
    /// says depends on why it is empty — an unanswered invite explains itself here — and the
    /// answer is localized, so it is resolved at render time by `previewPlaceholder(locale:)`.
    ///
    /// `private(set)` so the only in-place writer is `relabelingPreviewSender` below, which
    /// recomposes the attribution prefix from `previewAttribution`.
    private(set) var preview: String
    /// Set when the last message carries attachments, so the row can mark the preview with a
    /// media glyph. Travels with `preview` — anything that carries one forward carries both.
    private(set) var previewAttachmentKind: ChatPreviewAttachmentKind?
    /// The parts `preview` was composed from, set only when the line is attributed to another
    /// account. Travels with `preview` for the same reason `previewAttachmentKind` does.
    let previewAttribution: ChatPreviewAttribution?
    /// MDK's activity time: what the chat list sorts by. Not what the row prints — a history
    /// import or other maintenance moves it without anyone having said anything (see
    /// `displayedAt`).
    let updatedAt: Date?
    /// When the last message was sent, if the chat has one. Travels with `preview`. The row's
    /// time label prefers it, so chats brought over by device linking show when their last
    /// message was sent rather than when the history arrived.
    let lastMessageAt: Date?
    /// Only a seed for the placeholder avatar's color and initials. A direct chat seeds it with the
    /// peer's hex, so its color matches that person everywhere else they appear; a group, a named
    /// two-member one included, seeds it with its group id. `ChatItem.init(row:…)` is the single
    /// source of that rule: the chat list's presented rows and the conversation header both go
    /// through it, so they cannot drift apart. Never read a person's identity from it.
    private(set) var avatarSeed: String
    /// The other party's account hex, for a direct chat whose peer has actually resolved.
    ///
    /// Nil for a group, before roster enrichment lands, and permanently for a note-to-self chat,
    /// which has no other member. Contact affordances key off this so they never offer to act on
    /// a group id or an avatar cache key as though it were a person.
    let directPeerAccountIdHex: String?
    /// `private(set)` so the only in-place writer is `replacingPeerPresentation` below, which
    /// re-derives `sanitizedPictureURL` alongside it. The two must never disagree.
    private(set) var pictureURL: String?
    /// Pre-sanitized avatar URL for chat rows/headers (`RemoteImageURLPolicy`).
    private(set) var sanitizedPictureURL: URL?
    /// Locally held avatar bytes, drawn ahead of any URL: the decrypted encrypted-Blossom group
    /// image, or — for any chat built from a prepared row — MDK's retained copy of the avatar it
    /// selected, which for a direct chat is the peer's picture. The payload id is the content hash
    /// or asset reference, so decoded-image caching invalidates when the image is replaced.
    let groupImagePayload: DownloadedMediaPayload?
    let groupImageHashHex: String?
    let unreadCount: Int
    /// Includes ordinary unread messages and the user's durable manual-unread reminder.
    let hasUnread: Bool
    let manuallyMarkedUnread: Bool
    /// Unread messages in this chat that @-mention the active account.
    let unreadMentionCount: Int
    let isDirect: Bool
    /// The live account block list, overlaid by the host on MarmotKit's prepared row.
    /// Message text from a blocked direct peer must never remain visible in the inbox preview.
    private(set) var isBlockedDirectPeer: Bool
    /// True when MDK supplied `.direct`/`.group`; false permits legacy roster enrichment.
    let hasAuthoritativeConversationKind: Bool
    /// MarmotKit's own `.group` classification: the chat has a name or a member count other than
    /// two. Only then does MarmotKit count membership and admin changes as unread activity. Not
    /// `!isDirect`, which also treats a chat with a remembered peer as direct after MarmotKit has
    /// already reclassified it (an unnamed chat the other person left).
    let isAuthoritativeGroup: Bool
    let muted: Bool
    /// Absolute Unix epoch milliseconds for a finite mute; nil means indefinite while muted.
    let mutedUntilMs: Int64?
    let leaveRequestPending: Bool
    /// A pending leave MDK cannot finish because this account became the group's last active admin
    /// after the leave was accepted (MarmotKit 0.15). Cancelling it keeps the chat.
    let leaveBlocked: Bool
    let latestMessageDelivery: ChatMessageDeliveryState
    let pendingConfirmation: Bool
    let selfMembership: ChatSelfMembership
    /// Whether the group is still in use, being ended, or over. Independent of membership: a
    /// disband ends the group for everyone at once, members included.
    let lifecycle: GroupLifecycle
    /// Precomputed once from `displayedAt` (which is immutable for a given value) to
    /// avoid re-formatting the date on every chat-row render.
    let timestampLabel: String

    /// Whether this chat has at least one unread @-mention of the active account.
    var hasMention: Bool { unreadMentionCount > 0 }

    /// True when the local account left or was removed from this group.
    var isNoLongerMember: Bool { selfMembership != .member }

    /// True when the chat is filed under the sidebar's Left filter instead of Chats and Unread: the
    /// account left or was removed, or the group is ending or has ended. A disband closes the group
    /// for everyone, members included, so a still-a-member row of an ended group is just as done as
    /// a departed one. Matches the iOS client's `belongsToLeft`.
    var belongsToLeft: Bool { isNoLongerMember || !lifecycle.allowsMessaging }

    /// True when the local account can use the outbound composer for this chat.
    var canUseComposer: Bool { !pendingConfirmation && !isNoLongerMember && lifecycle.allowsMessaging }

    /// What the row draws where the last message would go, whenever something other than the last
    /// message belongs there. `nil` means `preview` speaks for itself.
    ///
    /// An ended membership (left, removed, or this device removed) outranks the last message: the
    /// chat is closed to the reader, so the row reports that fact in the same words the chat's own
    /// composer notice uses, instead of a capsule beside the title. It stays first because an
    /// ended group's departed members are ended too, and their own departure is the more specific
    /// fact.
    ///
    /// An ended group outranks the last message the same way. The line cannot wait for the
    /// disband's system row to arrive as the last message: MDK keeps that row in the timeline only
    /// and never projects it onto the chat list, so an ended row carries whichever message or
    /// membership change came before it (or nothing). The lifecycle is the one signal every
    /// account's row agrees on, so the row needs no "Ended" capsule beside the title. A group still
    /// `.ending` keeps its message; its "Ending" capsule says the rest.
    ///
    /// Every other state only fills the line when there is no message to draw — see
    /// `previewPlaceholder(locale:)`.
    func previewNotice(locale: Locale = AppLanguage.currentLocale) -> String? {
        if let ended = selfMembership.endedDescription(locale: locale) {
            return ended
        }
        if lifecycle == .ended {
            return GroupLifecycle.disbandedSystemText(locale: locale)
        }
        if isBlockedDirectPeer {
            return L10n.string("You blocked this user", locale: locale)
        }
        return previewPlaceholder(locale: locale)
    }

    /// What the row draws where the last message would go, for a chat that has no last message.
    /// `nil` means `preview` carries a real message and should be drawn as-is.
    ///
    /// An unanswered invite spends this line saying so, the way the other clients do, rather than
    /// wearing a capsule beside its title: the line is the one part of the row that is otherwise
    /// empty for exactly the chats an invite arrives in, and it has the width to say who invited
    /// you. The `+` badge in the unread slot is the other half of that reading.
    ///
    /// Resolved here rather than baked into `preview` at mapping time because it is localized:
    /// the chat list is not rebuilt on a language switch, so a stored translation would keep the
    /// previous language until some unrelated update happened to rebuild the row.
    ///
    /// An ended group never reaches the placeholder through `previewNotice(locale:)`, which reports
    /// "Group ended" before asking for one.
    func previewPlaceholder(locale: Locale = AppLanguage.currentLocale) -> String? {
        guard preview.isEmpty else { return nil }
        guard ChatRowStatus.status(for: self) == .pendingInvite else {
            return L10n.string("No messages yet", locale: locale)
        }
        // A direct invite's row title is the person who sent it, so this line continues from it.
        // A group invite's title is the group, and the chat-list row carries no welcomer, so it
        // stays subjectless rather than guessing at a name.
        return isDirect
            ? L10n.string("Has invited you to a secure chat", locale: locale)
            : L10n.string("You have been invited to a secure chat", locale: locale)
    }

    /// The person a direct chat is titled after, or nil when its title names nobody.
    ///
    /// Nil for a group, for a direct chat whose peer never resolved, and while the title is still
    /// only that peer's account hex (which `ChatItem.init(row:…)` shortens), so a key is never
    /// offered as a name.
    var rememberedDirectPeerTitle: String? {
        guard let peer = directPeerAccountIdHex, title != peer, title != DisplayText.short(peer) else {
            return nil
        }
        return title
    }

    /// A chat row's last-message line with the sender it is attributed to, or the line alone when
    /// nobody's name precedes it.
    ///
    /// The name is bidi-isolated so a peer-controlled display name cannot reorder the message text
    /// that follows it. An empty name means "unattributed" — a member who published no name and
    /// carries no nickname has nothing to put here.
    nonisolated static func attributedPreviewText(body: String, senderName: String?) -> String {
        guard let senderName, !senderName.isEmpty else { return body }
        return
            "\(PeerDisplayText.templateFragment(senderName))\(previewAttributionSeparator)\(body)"
    }

    /// The separator `attributedPreviewText` joins a sender's name to their message with, and the
    /// seam `previewAttributionParts` splits the line back apart on.
    nonisolated static let previewAttributionSeparator = ": "

    /// `preview` split back into the sender's displayed name and their message, or `nil` when this
    /// row's line carries no attribution.
    ///
    /// The chat row sets the name in Bold and leaves the message in the row's ordinary weight, so
    /// it needs the two apart. It cannot rebuild the prefix from `previewAttribution`, whose
    /// `publishedSenderName` is the *published* name — a private nickname would have replaced it in
    /// `preview` through `relabelingPreviewSender`, and the row must show what the line actually
    /// says. So the split is anchored on the tail instead: `previewAttribution.body` is the message
    /// verbatim, which makes everything before its separator the name, however many colons the name
    /// itself contains.
    ///
    /// The name keeps the bidi isolation `attributedPreviewText` wrapped it in — a peer-controlled
    /// display name must not be able to reorder the message text after it, and that holds just as
    /// much when the name is drawn as its own run.
    nonisolated var previewAttributionParts: (senderName: String, body: String)? {
        guard let previewAttribution else { return nil }
        let separated = Self.previewAttributionSeparator + previewAttribution.body
        guard preview.hasSuffix(separated) else { return nil }
        let senderName = String(preview.dropLast(separated.count))
        guard !senderName.isEmpty else { return nil }
        return (senderName, previewAttribution.body)
    }

    /// A copy whose last-message attribution reflects `nickname`, or `self` when this row's
    /// preview is not attributed to that account.
    ///
    /// Recomposing the line beats re-projecting the row: a nickname write must not put chat-list
    /// enrichment (roster + profile FFI) back on a user gesture. Rows the nickname does not touch
    /// return unchanged so an unrelated contact's rename never churns the chat-list generation.
    nonisolated func relabelingPreviewSender(accountIdHex: String, nickname: String?) -> ChatItem {
        guard let previewAttribution,
            ContactNicknames.normalizedHex(previewAttribution.senderAccountIdHex) == accountIdHex
        else { return self }

        let text = Self.attributedPreviewText(
            body: previewAttribution.body,
            senderName: nickname ?? previewAttribution.publishedSenderName
        )
        guard text != preview else { return self }
        var copy = self
        copy.preview = text
        return copy
    }

    /// A copy whose title reflects `nickname`, leaving every other field identical.
    ///
    /// Applying a private nickname must not re-run chat-list enrichment, so a nickname write
    /// patches the affected rows through here instead. `publishedTitle` records the title being
    /// overridden, which is also what restores it when the nickname is cleared.
    nonisolated func applyingNickname(_ nickname: String?) -> ChatItem {
        let published = publishedTitle ?? title
        var copy = self
        if let nickname {
            copy.title = nickname
            copy.publishedTitle = nickname == published ? nil : published
        } else {
            copy.title = published
            copy.publishedTitle = nil
        }
        return copy
    }

    /// A copy whose peer-derived presentation — title, the published name a nickname is
    /// overriding, and the avatar — reflects a profile that resolved after this row was built.
    ///
    /// Mutates a copy rather than re-invoking the memberwise initializer. Listing the carried
    /// fields by hand reads as exhaustive but silently drops any field added to `ChatItem`
    /// later, and every one of them (unread counts, mute and membership state, the preview's
    /// attachment glyph) is row state a profile refresh has no business inventing.
    nonisolated func replacingPeerPresentation(
        displayName: String,
        publishedDisplayName: String?,
        pictureURL: String?
    ) -> ChatItem {
        var copy = self
        copy.title = displayName
        // A private nickname makes `title` the nickname and `publishedTitle` the name the peer
        // actually publishes, so the published name has to be carried explicitly here.
        copy.publishedTitle = publishedDisplayName
        if let pictureURL {
            copy.pictureURL = pictureURL
            copy.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        }
        return copy
    }

    /// Re-derives the relative spelling against a wall-clock reference date. Views use
    /// this when the calendar day changes; `timestampLabel` remains the cheap mapping-time
    /// value used during ordinary renders.
    nonisolated func timestampLabel(
        at now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        guard let displayedAt else { return "" }
        return DisplayText.relativeTimestamp(for: displayedAt, now: now, locale: locale)
    }

    /// The time the row prints: the last message's, falling back to MDK's activity time for a
    /// chat with no message yet.
    var displayedAt: Date? { lastMessageAt ?? updatedAt }

    init(
        id: String,
        title: String,
        publishedTitle: String? = nil,
        subtitle: String,
        preview: String,
        previewAttachmentKind: ChatPreviewAttachmentKind? = nil,
        previewAttribution: ChatPreviewAttribution? = nil,
        updatedAt: Date?,
        lastMessageAt: Date? = nil,
        avatarSeed: String,
        // Required whenever a direct row's `avatarSeed` is not the peer's hex. Omitted, a direct
        // row takes its seed as the peer unless the seed is the chat's own id.
        directPeerAccountIdHex: String? = nil,
        pictureURL: String?,
        sanitizedPictureURL: URL? = nil,
        groupImagePayload: DownloadedMediaPayload? = nil,
        groupImageHashHex: String? = nil,
        unreadCount: Int,
        hasUnread: Bool? = nil,
        manuallyMarkedUnread: Bool = false,
        unreadMentionCount: Int = 0,
        isDirect: Bool = false,
        isBlockedDirectPeer: Bool = false,
        hasAuthoritativeConversationKind: Bool = false,
        isAuthoritativeGroup: Bool = false,
        muted: Bool = false,
        mutedUntilMs: Int64? = nil,
        leaveRequestPending: Bool = false,
        leaveBlocked: Bool = false,
        latestMessageDelivery: ChatMessageDeliveryState = .notApplicable,
        pendingConfirmation: Bool = false,
        selfMembership: ChatSelfMembership = .member,
        lifecycle: GroupLifecycle = .active
    ) {
        self.id = id
        self.title = title
        self.publishedTitle = publishedTitle
        self.subtitle = subtitle
        self.preview = preview
        self.previewAttachmentKind = previewAttachmentKind
        self.previewAttribution = previewAttribution
        self.updatedAt = updatedAt
        self.lastMessageAt = lastMessageAt
        self.avatarSeed = avatarSeed
        // A hand-built direct row passes the peer's hex as its seed, so that is the fallback;
        // the group id is what a peerless one passes, and names nobody.
        self.directPeerAccountIdHex =
            isDirect ? (directPeerAccountIdHex ?? (avatarSeed == id ? nil : avatarSeed)) : nil
        self.pictureURL = pictureURL
        self.sanitizedPictureURL =
            sanitizedPictureURL ?? RemoteImageURLPolicy.sanitizedURL(from: pictureURL)
        self.groupImagePayload = groupImagePayload
        self.groupImageHashHex = groupImageHashHex
        self.unreadCount = unreadCount
        self.hasUnread = hasUnread ?? (unreadCount > 0)
        self.manuallyMarkedUnread = manuallyMarkedUnread
        self.unreadMentionCount = unreadMentionCount
        self.isDirect = isDirect
        self.isBlockedDirectPeer = isBlockedDirectPeer
        self.hasAuthoritativeConversationKind = hasAuthoritativeConversationKind
        self.isAuthoritativeGroup = isAuthoritativeGroup
        self.muted = muted
        self.mutedUntilMs = mutedUntilMs
        self.leaveRequestPending = leaveRequestPending
        self.leaveBlocked = leaveBlocked
        self.latestMessageDelivery = latestMessageDelivery
        self.pendingConfirmation = pendingConfirmation
        self.selfMembership = selfMembership
        self.lifecycle = lifecycle
        if let displayedAt = lastMessageAt ?? updatedAt {
            self.timestampLabel = DisplayText.relativeTimestamp(for: displayedAt)
        } else {
            self.timestampLabel = ""
        }
    }
}

nonisolated enum ChatMessageDeliveryState: Hashable, Sendable {
    case notApplicable
    case pending
    case delivered
    case failed
}

extension ChatItem {
    /// Whether MDK names nobody for a conversation that is still one-to-one.
    ///
    /// MDK only presents a peer while this account is a member (`presentation_peer` requires
    /// `SelfMembership::Member`), so a direct chat this account left keeps its two-person roster —
    /// `conversationKind` stays `.direct` — but is titled `.unnamedGroup` with no `peerId`. The
    /// remembered peer is what names it then, as it already does the open chat's header.
    nonisolated static func presentsNoPeerForDirectChat(_ presented: PresentedChatRowFfi) -> Bool {
        guard case .unnamedGroup = presented.presentation.title else { return false }
        return presented.row.conversationKind == .direct
            && presented.presentation.peerId?.nilIfBlank == nil
            && PeerDisplayText.sanitize(presented.row.groupName) == nil
    }

    /// Whether MDK titles `presented` as an unnamed conversation with nobody to name it after —
    /// the shape of both a direct chat this account left (`presentsNoPeerForDirectChat`) and one
    /// the *other* person left.
    ///
    /// Once the peer leaves, the roster holds only this account, and MDK's `conversation_kind`
    /// reports a one-member unnamed conversation as `.group`. So does it for a real unnamed group
    /// of three or more, which the row alone cannot tell apart: a `.group` row only takes a
    /// departed peer once its roster confirms nobody else is left (see
    /// `departedDirectPeer(of:remembered:cachedRoster:)`).
    nonisolated static func presentsNoPeerForUnnamedConversation(_ presented: PresentedChatRowFfi) -> Bool {
        guard case .unnamedGroup = presented.presentation.title else { return false }
        let kind = presented.row.conversationKind
        return (kind == .direct || kind == .group)
            && presented.presentation.peerId?.nilIfBlank == nil
            && PeerDisplayText.sanitize(presented.row.groupName) == nil
    }

    /// Whether `presented` is an unnamed `.group` row MDK names nobody for — a direct chat whose
    /// peer left, or a real unnamed group; only the roster tells which.
    nonisolated static func presentsNoPeerForUnnamedGroup(_ presented: PresentedChatRowFfi) -> Bool {
        presented.row.conversationKind == .group && presentsNoPeerForUnnamedConversation(presented)
    }

    /// Whether a fetched roster holds nobody but this account. A roster not fetched yet (`nil`)
    /// proves nothing, so it is not "empty".
    nonisolated static func rosterHasNoOtherMembers(_ roster: [GroupMemberDetailsFfi]?) -> Bool {
        guard let roster else { return false }
        return roster.allSatisfy(\.isSelf)
    }

    /// The remembered peer that names `presented`, or nil when MDK already names the row (or it is
    /// not a one-to-one chat at all, where one remembered person would mislabel a group).
    ///
    /// A direct chat this account left names its peer from `remembered` alone. An unnamed `.group`
    /// row does only when `cachedRoster` shows nobody else in it — the peer left — so a real
    /// unnamed group, or one whose roster has not been read yet, keeps MDK's placeholder.
    nonisolated static func departedDirectPeer(
        of presented: PresentedChatRowFfi,
        remembered: (String) -> RememberedDirectPeer?,
        cachedRoster: (String) -> [GroupMemberDetailsFfi]? = { _ in nil }
    ) -> RememberedDirectPeer? {
        let groupIdHex = presented.row.groupIdHex
        let qualifies =
            presentsNoPeerForDirectChat(presented)
            || (presentsNoPeerForUnnamedGroup(presented) && rosterHasNoOtherMembers(cachedRoster(groupIdHex)))
        guard qualifies else { return nil }
        return remembered(groupIdHex).flatMap { $0.accountIdHex.isEmpty ? nil : $0 }
    }

    /// Builds the row from MarmotKit's selected presentation without any group/profile fan-out.
    /// Device-local nicknames are the only presentation overlay applied by the host, plus the
    /// names that turn the preview's canonical `@npub1…` mentions back into people — the core
    /// hands the preview over in wire form, exactly as it was sent.
    ///
    /// `departedPeer` names a direct chat MDK presents without a peer (see
    /// `departedDirectPeer(of:remembered:cachedRoster:)`); `nickname` is then that peer's.
    init(
        presented: PresentedChatRowFfi,
        activeAccountIdHex: String,
        nickname: String? = nil,
        nicknames: ContactNicknames = .none,
        avatarBytes: AvatarBytesFfi? = nil,
        isBlockedDirectPeer: Bool = false,
        mentionNames: MarkdownMentionNames = [:],
        departedPeer: RememberedDirectPeer? = nil
    ) {
        // Re-checked rather than trusted: a caller can pass a remembered peer for any row, and on a
        // group (or a row MDK already names) one remembered person would mislabel it.
        let departedPeer = Self.presentsNoPeerForUnnamedConversation(presented) ? departedPeer : nil
        // A named conversation is a group whatever its member count (see `init(row:…)`), so a
        // nickname for the one other member must not replace the name the group was given. MDK
        // still hands such a row the peer's id, which is how the nickname reached it.
        let isNamedConversation = PeerDisplayText.sanitize(presented.row.groupName) != nil
        let nickname = isNamedConversation ? nil : nickname
        let selectedTitle: String
        switch presented.presentation.title {
        case .literal(let text):
            selectedTitle = PeerDisplayText.sanitize(text) ?? DisplayText.short(presented.row.groupIdHex)
        case .unnamedGroup:
            if let departedPeer {
                selectedTitle =
                    PeerDisplayText.sanitize(departedPeer.displayName)
                    ?? DisplayText.short(departedPeer.accountIdHex)
            } else {
                selectedTitle = L10n.string("Unnamed group")
            }
        case .unavailableConversation:
            selectedTitle =
                PeerDisplayText.sanitize(presented.row.title)
                ?? DisplayText.short(presented.row.groupIdHex)
        }

        // MDK gives a named two-member conversation without a group image the peer's picture,
        // but the app treats a named conversation as a group: `init(row:…)` drops its peer, so the
        // header and chat info draw the group's placeholder. Drop the peer's picture here too, URL
        // and retained bytes alike, so the chat list draws the same avatar as the open chat.
        let showsNamedRowsPeerPicture =
            isNamedConversation && presented.presentation.avatarSource == .peerProfile
        let pictureURL: String?
        switch presented.presentation.avatar {
        case .remoteImage(let url, _):
            pictureURL = showsNamedRowsPeerPicture ? nil : url
        case .encryptedGroupImage:
            pictureURL = nil
        case .placeholder:
            pictureURL = departedPeer?.pictureURL?.nilIfBlank
        }
        let avatarBytes = showsNamedRowsPeerPicture ? nil : avatarBytes

        // MDK's own placeholder seed and cache key are never used: they are account-scoped and
        // change with a photo, while the header seeds from `init(row:…)`. A blank `peerId` names
        // nobody, so it must not become a seed or a direct peer.
        let peer = (presented.presentation.peerId?.nilIfBlank ?? departedPeer?.accountIdHex).map {
            ChatPeerProfile(
                accountIdHex: $0,
                displayName: nickname ?? selectedTitle,
                publishedDisplayName: nickname == nil ? nil : selectedTitle,
                pictureURL: pictureURL
            )
        }
        self.init(
            row: presented.row,
            activeAccountIdHex: activeAccountIdHex,
            directPeer: peer,
            groupAvatarURL: peer == nil ? pictureURL : nil,
            selectedAvatarPayload: AvatarAssetReads.drawablePayload(avatarBytes),
            mentionNames: mentionNames,
            nicknames: nicknames
        )

        title = nickname ?? selectedTitle
        publishedTitle = nickname == nil ? nil : selectedTitle
        self.pictureURL = pictureURL
        sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: pictureURL)

        switch presented.preview {
        case .draft(let draft):
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, draft.attachmentCount > 0 {
                preview =
                    draft.attachmentCount == 1
                    ? L10n.string("Attachment")
                    : L10n.plural("%lld attachments", Int64(draft.attachmentCount))
            } else {
                // A draft is saved in canonical form, so a mention in it is an npub until named.
                preview = MentionDisplayResolver.resolve(in: text, mentionNames: mentionNames)
            }
            previewAttachmentKind =
                draft.attachmentCount > 0
                ? ChatPreviewAttachmentKind(draft.attachmentKind)
                : nil
        case .message:
            break
        case .invitation, .empty:
            preview = ""
            previewAttachmentKind = nil
        }
        self.isBlockedDirectPeer = isBlockedDirectPeer
    }
}

/// Who a chat row's last-message line is attributed to, kept alongside the composed `preview` so
/// a nickname write can recompose the prefix in place.
///
/// Present whenever the last message came from *another* account — including one that published no
/// name, since nicknaming them is exactly what gives that line a prefix. Your own messages read
/// "You:" in every language, which no private label can change, so they never carry one.
nonisolated struct ChatPreviewAttribution: Hashable, Sendable {
    let senderAccountIdHex: String
    /// The name that sender publishes — what the prefix falls back to with no nickname on file,
    /// and what clearing one restores. `nil` for a member who published none.
    let publishedSenderName: String?
    /// The last-message line without its attribution prefix.
    let body: String
}

/// Which attachment glyph a chat row draws ahead of its last-message preview.
///
/// Mirrors MDK's `ChatListAttachmentKindFfi`. `mixed` covers both a message carrying more than
/// one kind at once and one whose kind the core did not report, so an attachment always reads as
/// an attachment even when its media type is unknown.
nonisolated enum ChatPreviewAttachmentKind: Hashable, Sendable {
    case photo
    case video
    case audio
    case file
    case mixed

    var systemImageName: String {
        switch self {
        case .photo:
            "photo"
        case .video:
            "video"
        case .audio:
            "waveform"
        case .file:
            "doc"
        case .mixed:
            "paperclip"
        }
    }
}

/// What one bubble's delivery footer should read right now — the timeline counterpart of the
/// sidebar's `ChatMessageDeliveryState`.
///
/// The core commits an own send locally *before* it publishes, and the only per-message signal it
/// exposes is `sourceMessageIdHex`, which stays nil for both "still going out" and "never made
/// it". Collapsing those two into one red error made every ordinary send flash "not delivered"
/// before settling — most visibly for media, whose larger event spends longer in the publish
/// round-trip. `.sending` covers the in-flight window; the bubble only escalates to `.failed`
/// once the send has been outstanding past `MessageItem.pendingDeliveryGrace`.
///
/// `.warning` is a message convergence invalidated after the fact (a losing branch, beyond the
/// anchor): it went out, but some of the group may not have it. Painting that red read as "unsent",
/// so red is kept for `.failed` — an own send that really did not publish.
nonisolated enum MessageDeliveryIndicator: Hashable, Sendable {
    case none
    case sending
    case delivered
    case warning
    case failed
}

/// The parts of a `MessageItem` that decide its delivery footer.
nonisolated struct MessageDeliverySignature: Hashable, Sendable {
    let messageId: String
    let sentAt: Date
    let isPendingDelivery: Bool
    let isInvalidated: Bool
    let isOutgoing: Bool
}

// `Sendable` so the timeline window/projection mapping can capture the resolved
// sender-profile map in the off-main `MessageItem.timeline(...)` closure
// (whitenoise-mac#285). All stored properties are value types, so the conformance is
// checked; `nonisolated` opts the value type out of the module's default main-actor
// isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), a prerequisite for `Sendable`.
/// A reactor or poll voter as a row shows them: display name and avatar resolved from cached data.
nonisolated struct ReactionReactorDisplay: Identifiable, Hashable, Sendable {
    let accountIdHex: String
    let name: String
    let sanitizedPictureURL: URL?
    let isSelf: Bool
    var id: String { accountIdHex }
}

nonisolated struct ChatPeerProfile: Hashable, Sendable {
    let accountIdHex: String
    let displayName: String?
    let publishedDisplayName: String?
    let pictureURL: String?
    let imagePayload: DownloadedMediaPayload?

    init(
        accountIdHex: String,
        displayName: String?,
        publishedDisplayName: String? = nil,
        pictureURL: String?,
        imagePayload: DownloadedMediaPayload? = nil
    ) {
        self.accountIdHex = accountIdHex
        self.displayName = displayName
        self.publishedDisplayName = publishedDisplayName
        self.pictureURL = pictureURL
        self.imagePayload = imagePayload
    }
}

struct GroupMemberItem: Identifiable, Hashable {
    let id: String
    /// The viewer's private nickname for this member when one is set, else the published name.
    /// `private(set)` so the only in-place writer is `applyingNickname`.
    private(set) var displayName: String
    /// The published name `displayName` overrides; nil when no nickname applies.
    private(set) var publishedDisplayName: String?
    /// What the member calls themselves, nickname or not; nil when they published nothing. Not
    /// a label: a nameless member's `displayName` falls back to their shortened npub, which is
    /// no more their name than a nickname is.
    let profileName: String?
    let npub: String
    let accountLabel: String?
    let isLocal: Bool
    let isAdmin: Bool
    let isSelf: Bool
    let canRemove: Bool
    let canPromote: Bool
    let canDemote: Bool

    var initials: String {
        DisplayText.initials(for: displayName, fallback: id)
    }

    var detailLabel: String {
        if isSelf {
            return L10n.string("You")
        }
        if let accountLabel = PeerDisplayText.sanitize(accountLabel) {
            return accountLabel
        }
        return DisplayText.short(npub, head: 12, tail: 8)
    }

    /// A copy labelled with `nickname`, or with the published name again when it is nil. The
    /// published name survives either way, so a rename followed by a clear restores it exactly.
    func applyingNickname(_ nickname: String?) -> GroupMemberItem {
        let published = publishedDisplayName ?? displayName
        var copy = self
        copy.displayName = nickname ?? published
        copy.publishedDisplayName = nickname == nil ? nil : published
        return copy
    }

    /// The roster's order: you first, then admins, then everyone else by the name shown.
    static func areInRosterOrder(_ lhs: GroupMemberItem, _ rhs: GroupMemberItem) -> Bool {
        if lhs.isSelf != rhs.isSelf { return lhs.isSelf }
        if lhs.isAdmin != rhs.isAdmin { return lhs.isAdmin }
        return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }
}

/// The picture a group-info member row draws. Kept apart from `GroupMemberItem` because the roster
/// is a snapshot taken when the pane loads, while avatars keep arriving after it — a profile
/// resolves, a message brings a sender's bytes — and the row should pick them up in place.
struct GroupMemberAvatar: Hashable {
    /// Bytes MDK already holds for this member, drawn ahead of the URL; see `ContactAvatarPayload`.
    var imagePayload: DownloadedMediaPayload?
    /// The kind:0 picture, fetched when there are no retained bytes. The viewer's own row takes
    /// the active account's URL rather than the roster's.
    var sanitizedPictureURL: URL?
}

struct GroupDetailsSnapshot: Hashable {
    let groupIdHex: String
    let endpoint: String
    /// The group's name as the inspector header draws it, falling back to a localized "Unnamed
    /// group" so the header is never blank. A display label, not a name — read `customName` for
    /// anything that has to put the group's own name into a sentence or seed an editor with it.
    let name: String
    /// The name the group actually carries, or `nil` when it has none. Kept alongside `name`
    /// because the placeholder above is both localized and indistinguishable from a group somebody
    /// really did call "Unnamed group".
    let customName: String?
    let description: String
    let avatarURL: String?
    /// Pre-sanitized once from the group profile avatar URL for details/header rendering.
    let sanitizedAvatarURL: URL?
    let avatarDimension: String?
    let nostrGroupIdHex: String
    let relays: [String]
    let adminIds: [String]
    let archived: Bool
    let pendingConfirmation: Bool
    let selfMembership: ChatSelfMembership
    /// `private(set)` so the only in-place writer is `relabelingMember`.
    private(set) var members: [GroupMemberItem]
    let isSelfAdmin: Bool
    let isLastAdmin: Bool
    let canInvite: Bool
    let canLeave: Bool
    let requiresSelfDemoteBeforeLeave: Bool
    let leaveRequestPending: Bool
    let leaveRequestedAtMs: UInt64?
    /// The pending leave cannot finish: this account became the last active admin (MarmotKit 0.15).
    let leaveBlocked: Bool
    /// MDK will cancel that blocked leave on this device (`cancelLeave`).
    let canCancelLeave: Bool
    /// Per-group disappearing-message timer in seconds; `0` means messages never expire.
    let disappearingMessageSecs: UInt64
    /// Whether this group is being ended for everyone, and whether this account may end it.
    let disband: GroupDisbandState

    init(
        groupIdHex: String,
        endpoint: String,
        name: String,
        customName: String? = nil,
        description: String,
        avatarURL: String?,
        sanitizedAvatarURL: URL?,
        avatarDimension: String?,
        nostrGroupIdHex: String,
        relays: [String],
        adminIds: [String],
        archived: Bool,
        pendingConfirmation: Bool,
        selfMembership: ChatSelfMembership,
        members: [GroupMemberItem],
        isSelfAdmin: Bool,
        isLastAdmin: Bool,
        canInvite: Bool,
        canLeave: Bool,
        requiresSelfDemoteBeforeLeave: Bool,
        leaveRequestPending: Bool = false,
        leaveRequestedAtMs: UInt64? = nil,
        leaveBlocked: Bool = false,
        canCancelLeave: Bool = false,
        disappearingMessageSecs: UInt64,
        disband: GroupDisbandState = .inactive
    ) {
        self.groupIdHex = groupIdHex
        self.endpoint = endpoint
        self.name = name
        self.customName = customName
        self.description = description
        self.avatarURL = avatarURL
        self.sanitizedAvatarURL = sanitizedAvatarURL
        self.avatarDimension = avatarDimension
        self.nostrGroupIdHex = nostrGroupIdHex
        self.relays = relays
        self.adminIds = adminIds
        self.archived = archived
        self.pendingConfirmation = pendingConfirmation
        self.selfMembership = selfMembership
        self.members = members
        self.isSelfAdmin = isSelfAdmin
        self.isLastAdmin = isLastAdmin
        self.canInvite = canInvite
        self.canLeave = canLeave
        self.requiresSelfDemoteBeforeLeave = requiresSelfDemoteBeforeLeave
        self.leaveRequestPending = leaveRequestPending
        self.leaveRequestedAtMs = leaveRequestedAtMs
        self.leaveBlocked = leaveBlocked
        self.canCancelLeave = canCancelLeave
        self.disband = disband
        self.disappearingMessageSecs = disappearingMessageSecs
    }

    var memberCountLabel: String {
        L10n.plural("%lld members", Int64(members.count))
    }

    /// A copy whose roster labels `memberIdHex` with `nickname` (or with their published name
    /// again when it is nil), or nil when that member is not on the roster or already reads so.
    ///
    /// The snapshot bakes nicknames in when it is loaded, so the open pane — whose header a direct
    /// chat names after its one other member — would otherwise keep the old label until reopened.
    /// Your own row never takes a nickname, matching `GroupMemberDetailsFfi.nickname(from:)`.
    func relabelingMember(_ memberIdHex: String, nickname: String?) -> GroupDetailsSnapshot? {
        let target = ContactNicknames.normalizedHex(memberIdHex)
        guard
            let index = members.firstIndex(where: {
                !$0.isSelf && ContactNicknames.normalizedHex($0.id) == target
            })
        else { return nil }
        let relabeled = members[index].applyingNickname(nickname)
        guard relabeled != members[index] else { return nil }
        var copy = self
        copy.members[index] = relabeled
        copy.members.sort(by: GroupMemberItem.areInRosterOrder)
        return copy
    }

    var disappearingMessagesEnabled: Bool { disappearingMessageSecs > 0 }

    /// What the inspector header calls this conversation.
    ///
    /// A conversation with no name of its own and a single other member is a direct chat — the
    /// same rule MDK's `conversation_kind` applies — so it is titled with that member, not with the
    /// "Unnamed group" placeholder `name` falls back to. The peer comes from this snapshot's own
    /// roster, which already carries the private nickname when there is one.
    ///
    /// The app goes one step past MDK for an unnamed direct chat the other person has left: MDK
    /// then reports `.group` and the roster has nobody else in it, but the chat list keeps the
    /// remembered peer as the title (see `ChatItem.init(row:…)`). `rememberedPeerName` carries that
    /// title, so the header keeps naming the conversation the way the sidebar does.
    func headerTitle(rememberedPeerName: String?) -> String {
        if let customName { return customName }
        let others = members.filter { !$0.isSelf }
        if others.count == 1, let peerName = PeerDisplayText.sanitize(others[0].displayName) {
            return peerName
        }
        if others.isEmpty, let rememberedPeerName = PeerDisplayText.sanitize(rememberedPeerName) {
            return rememberedPeerName
        }
        return name
    }
}

struct ConversationMetadata: Hashable {
    let memberCount: Int
    let disappearingMessageSecs: UInt64
    let isSelfAdmin: Bool

    /// The member count. The disappearing-message timer is drawn beside it by the header
    /// (`DisappearingMessageHeaderSubtitle`) rather than replacing it.
    var subtitle: String {
        L10n.plural("%lld members", Int64(memberCount))
    }
}

enum GroupDetailsHeaderAvatar {
    static func sanitizedURL(snapshot: GroupDetailsSnapshot?, fallback chat: ChatItem) -> URL? {
        snapshot?.sanitizedAvatarURL ?? chat.sanitizedPictureURL
    }
}

nonisolated struct MessageReaction: Identifiable, Hashable {
    let emoji: String
    /// Exact number of distinct reactors, which can exceed `senders.count`: the prepared
    /// conversation window carries only a bounded reactor preview per emoji.
    let count: Int
    let isOwn: Bool
    /// Account-id-hex of the reactors the viewer can list. A bounded preview from the conversation
    /// window, so it is not a complete roster when `count` is larger.
    let senders: [String]
    /// The earliest active kind-7 carrying this emoji. For a NIP-30 `:shortcode:` reaction its
    /// image is that event's attachment, which `listMedia` lists under this id.
    let reactionMessageIdHex: String?

    init(emoji: String, count: Int, isOwn: Bool, senders: [String] = [], reactionMessageIdHex: String? = nil) {
        self.emoji = emoji
        self.count = count
        self.isOwn = isOwn
        self.senders = senders
        self.reactionMessageIdHex = reactionMessageIdHex
    }

    /// The custom emoji shortcode this reaction names, when it can carry an image.
    var customEmojiShortcode: String? {
        reactionMessageIdHex == nil ? nil : CustomEmojiText.reactionShortcode(emoji)
    }

    var id: String { emoji }

    var label: String {
        count > 1 ? "\(emoji) \(count)" : emoji
    }

    /// Removal goes through `unreactFromMessage`, which needs only the target message, so any
    /// reaction the viewing account holds is removable.
    var canRemoveOwnReaction: Bool {
        isOwn
    }
}

/// What picking an emoji from a reaction menu does to a message: react with it, or — when the
/// viewing account already reacted with that emoji — take the reaction back.
///
/// Re-sending an emoji the account already holds is an idempotent no-op in the core, so without
/// this the second click on a selected emoji silently does nothing. Removal goes through
/// `unreactFromMessage`, which retracts every reaction the account holds on the target; the FFI
/// has no per-emoji retraction.
nonisolated enum MessageReactionPick: Equatable {
    case add(String)
    case remove(MessageReaction)

    static func resolve(emoji: String, reactions: [MessageReaction]) -> Self {
        if let own = reactions.first(where: { $0.emoji == emoji && $0.canRemoveOwnReaction }) {
            return .remove(own)
        }
        return .add(emoji)
    }

    /// Whether this pick has to be confirmed before it is sent: a removal that may take more than
    /// the one emoji picked, since `unreactFromMessage` retracts all of the account's reactions.
    func needsConfirmation(on message: MessageItem) -> Bool {
        guard case .remove = self else { return false }
        return message.unreactMayRemoveSeveralReactions
    }

    /// The removal a confirmation should still send, re-resolved against the reactions as they are
    /// now. Nil when the account no longer holds the emoji — it was taken back on another device —
    /// and never an add: a confirmed removal must not turn into a reaction.
    func confirmedRemoval(in reactions: [MessageReaction]) -> Self? {
        guard case .remove(let held) = self,
            case .remove(let current) = Self.resolve(emoji: held.emoji, reactions: reactions)
        else { return nil }
        return .remove(current)
    }

    /// The emoji a reaction menu draws as selected.
    static func selectedEmojis(in reactions: [MessageReaction]) -> Set<String> {
        Set(reactions.lazy.filter(\.isOwn).map(\.emoji))
    }
}

/// One message's reactions as a conversation window prepares them: the per-emoji tallies plus the
/// exact aggregates for kinds the window left out.
nonisolated struct PreparedMessageReactions: Hashable {
    let reactions: [MessageReaction]
    /// Exact reaction total across every kind, including omitted ones.
    let totalCount: Int
    /// Emoji kinds past the window's cap, absent from `reactions`.
    let omittedKinds: Int
}

nonisolated struct MessageReplyContext: Hashable {
    let targetMessageId: String
    /// `var` so a private-nickname write can relabel a quote already on screen without
    /// re-projecting the timeline. See `MessageItem.applyingSenderNickname(_:)`.
    var senderName: String
    let body: String
    /// The quoted author's account, so a quote of the viewer's own message can say "You". Nil
    /// where the quote is built without one (a reply draft, a preview).
    var senderAccountIdHex: String? = nil
}

nonisolated struct MessageEditContext: Hashable {
    let targetMessageId: String
    let senderName: String
    let originalBody: String
    let preservedDraft: String
    let preservedMentionSelections: [ComposerMentionSelection]
    let preservedReplyContext: MessageReplyContext?
    let preservedMediaAttachments: [PendingMediaAttachment]
}

nonisolated enum MessageMediaKind: Hashable, Sendable {
    case image
    case audio
    case video
    case file

    var systemImageName: String {
        switch self {
        case .image:
            "photo"
        case .audio:
            "waveform"
        case .video:
            "play.rectangle"
        case .file:
            "doc"
        }
    }
}

nonisolated struct MessageMediaAttachment: Identifiable, Hashable {
    let id: String
    let reference: MediaAttachmentReferenceFfi
    let rejectionKind: MediaAttachmentRejectionKindFfi?
    /// The slot MDK resolved this attachment from, when it did. Nil for references parsed locally
    /// from a record that predates FFI media resolution, which MDK holds no slot for.
    let attachmentIndex: UInt32?

    init(
        id: String,
        reference: MediaAttachmentReferenceFfi,
        rejectionKind: MediaAttachmentRejectionKindFfi? = nil,
        attachmentIndex: UInt32? = nil
    ) {
        self.id = id
        self.reference = reference
        self.rejectionKind = rejectionKind
        self.attachmentIndex = attachmentIndex
    }

    /// The original source slot MDK retains this attachment under, which is what a handoff lease
    /// opens. Nil while the message has no source id yet (an own send still going out) or when the
    /// attachment was not resolved by MDK.
    func localTarget(in message: MessageItem) -> AttachmentLocalTargetFfi? {
        guard let attachmentIndex, rejectionKind == nil, let source = message.sourceMessageIdHex else { return nil }
        return AttachmentLocalTargetFfi(
            messageIdHex: message.id, sourceMessageIdHex: source, attachmentIndex: attachmentIndex)
    }

    static func rejected(
        id: String,
        kind: MediaAttachmentRejectionKindFfi
    ) -> MessageMediaAttachment {
        MessageMediaAttachment(
            id: id,
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: "",
                plaintextSha256: "",
                nonceHex: "",
                fileName: L10n.string("Attachment"),
                mediaType: "application/octet-stream",
                version: .v2,
                sourceEpoch: 0,
                dim: nil,
                thumbhash: nil
            ),
            rejectionKind: kind
        )
    }

    var rejectionMessage: String? {
        guard let rejectionKind else { return nil }
        return rejectionKind == .unsupportedFormat
            ? L10n.string("Unsupported attachment")
            : L10n.string("Attachment couldn’t be read")
    }

    var fileName: String {
        reference.fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L10n.string("Attachment")
            : reference.fileName
    }

    var mediaType: String {
        reference.mediaType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "application/octet-stream"
            : reference.mediaType
    }

    var kind: MessageMediaKind {
        OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
    }

    var previewLabel: String {
        if let rejectionMessage {
            return rejectionMessage
        }
        switch kind {
        case .image:
            return L10n.string("Photo")
        case .audio:
            return L10n.string("Audio")
        case .video:
            return L10n.string("Video")
        case .file:
            return L10n.string("Attachment")
        }
    }

    static func previewText(for attachments: [MessageMediaAttachment]) -> String {
        guard let first = attachments.first else { return "" }
        if attachments.count == 1 {
            return first.previewLabel
        }
        return L10n.plural("%lld attachments", Int64(attachments.count))
    }
}

nonisolated final class DownloadedMediaPayload: @unchecked Sendable, Hashable {
    let id: String
    private let storage: Data

    init(id: String = UUID().uuidString, data: Data) {
        self.id = id
        self.storage = data
    }

    var data: Data {
        storage
    }

    var byteCount: Int {
        storage.count
    }

    static func == (lhs: DownloadedMediaPayload, rhs: DownloadedMediaPayload) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

nonisolated struct MessageMediaDownload: Hashable, Sendable {
    let payload: DownloadedMediaPayload
    let fileName: String
    let mediaType: String
    let sizeBytes: UInt64
    let sizeLabel: String
    /// Whether this download's own type and name are both set, so they alone decide the kind
    /// and the caller's fallbacks never apply.
    private let ownValuesDecideKind: Bool
    /// The file extension this download's own type and name resolve to, worked out once like
    /// `sizeLabel`: `detailText` runs on every render of a document card, and a `UTType` lookup
    /// per call costs more than the formatter it replaced. Only the extension is kept, not the
    /// localized generic word, so the card picks up a language change the next time it renders;
    /// `L10n.string` is not something SwiftUI tracks, so that render has to come from elsewhere,
    /// as it does for the row's other `L10n.string` labels.
    private let ownFileExtensionKind: String?

    init(
        payload: DownloadedMediaPayload,
        fileName: String,
        mediaType: String,
        sizeBytes: UInt64
    ) {
        self.payload = payload
        self.fileName = fileName
        self.mediaType = mediaType
        self.sizeBytes = sizeBytes
        self.sizeLabel = Self.sizeLabel(for: sizeBytes)
        self.ownValuesDecideKind = mediaType.nilIfBlank != nil && fileName.nilIfBlank != nil
        self.ownFileExtensionKind =
            ownValuesDecideKind
            ? AttachmentContentType.fileExtensionKind(mediaType: mediaType, fileName: fileName) : nil
    }

    init(
        data: Data,
        fileName: String,
        mediaType: String,
        sizeBytes: UInt64,
        payloadId: String = UUID().uuidString
    ) {
        self.init(
            payload: DownloadedMediaPayload(id: payloadId, data: data),
            fileName: fileName,
            mediaType: mediaType,
            sizeBytes: sizeBytes
        )
    }

    var data: Data {
        payload.data
    }

    /// The document card's second line. The fallbacks are the attachment's own type and name,
    /// the same ones the card's title and icon fall back to, so the label never describes a
    /// different file than the title names.
    func detailText(fallbackMediaType: String, fallbackFileName: String) -> String {
        let fileExtensionKind =
            ownValuesDecideKind
            ? ownFileExtensionKind
            : AttachmentContentType.fileExtensionKind(
                mediaType: mediaType.nilIfBlank ?? fallbackMediaType,
                fileName: fileName.nilIfBlank ?? fallbackFileName
            )
        let kind = fileExtensionKind ?? AttachmentContentType.genericKindLabel
        return "\(kind) • \(sizeLabel)"
    }

    private static func sizeLabel(for sizeBytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: sizeBytes), countStyle: .file)
    }
}

/// What kind of file an attachment is: its MIME type when the system knows it (never a dynamic
/// type), then its file name's extension, then `.data`. The one resolution behind both a
/// document card's icon and its kind label.
nonisolated enum AttachmentContentType {
    static func resolve(mediaType: String, fileName: String) -> UTType {
        let trimmedMediaType = mediaType.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMediaType.isEmpty,
            let mimeType = UTType(mimeType: trimmedMediaType),
            !mimeType.isDynamic
        {
            return mimeType
        }
        let ext = URL(fileURLWithPath: fileName).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty, let extType = UTType(filenameExtension: ext) {
            return extType
        }
        return .data
    }

    /// A short, human-readable kind for a document: the file name's own extension when it is a
    /// more specific name for the declared type ("SWIFT" for `main.swift` sent as `text/plain`),
    /// else the type's preferred file extension ("PDF" for `application/pdf`), then the file
    /// name's own extension, then the generic
    /// "File", so a card never reads a MIME type such as `application/octet-stream`. Shared by
    /// the loaded and the still-downloading document card, so the label does not change when
    /// the bytes land.
    static func kindLabel(mediaType: String, fileName: String) -> String {
        fileExtensionKind(mediaType: mediaType, fileName: fileName) ?? genericKindLabel
    }

    /// Longer than this and an extension stops reading as a kind ("VERYLONGCUSTOMEXTENSION"),
    /// so the card says "File" instead.
    private static let maxKindLabelLength = 8

    static var genericKindLabel: String {
        L10n.string("File")
    }

    /// The upper-cased extension naming the file's kind, or nil when neither the type nor the
    /// name gives one. Reads the same resolved type as the card's icon. The name's extension
    /// wins only when its type conforms to that resolved type, since it is then the same kind
    /// said more precisely (`photo.jpg` reads "JPG", not "JPEG"); a name that contradicts the
    /// declared type (`x.bin` sent as `application/pdf`) never overrides it. The name's
    /// extension also covers a type with no preferred one (`public.data` for
    /// `application/octet-stream`).
    static func fileExtensionKind(mediaType: String, fileName: String) -> String? {
        let contentType = resolve(mediaType: mediaType, fileName: fileName)
        let nameExtension = (fileName as NSString).pathExtension.nilIfBlank
        let nameRefinesType =
            nameExtension.flatMap { UTType(filenameExtension: $0) }?.conforms(to: contentType) ?? false
        let ext =
            nameRefinesType
            ? nameExtension
            : contentType.preferredFilenameExtension?.nilIfBlank ?? nameExtension
        guard let ext, ext.count <= maxKindLabelLength else { return nil }
        return ext.uppercased()
    }
}

/// Where each visible tile of a message's photo/video album sits, in the album's own coordinates.
nonisolated struct MessageMediaGridLayout: Equatable {
    let size: CGSize
    let frames: [CGRect]
    /// Attachments past the last tile, counted on it as "+N".
    let overflowCount: Int
}

/// The album geometry of the iOS client's `MessageMediaGridPresentation`, at the Mac's width: its
/// 256 pt reference frames are thirds and halves of the width less fixed seams, so they are
/// computed here from the width rather than scaled, which keeps the seams a crisp 2 pt at 360 pt
/// where scaling would widen them to 2.81. iOS stops at five; a Mac album goes on to three over
/// three, with "+N" on the sixth tile. Pure, so a row's height follows from the message alone.
nonisolated enum MessageMediaGridPresentation {
    static let maxVisibleItems = 6
    /// The gap between tiles (iOS: 2 pt at its 256 pt reference width).
    static let seam: CGFloat = 2
    /// A lone image is never narrower than this (iOS: `min(192, extent)`).
    static let singleItemMinimumWidth: CGFloat = 192

    static func visibleCount(totalCount: Int) -> Int {
        min(max(totalCount, 0), maxVisibleItems)
    }

    static func hiddenCount(totalCount: Int) -> Int {
        max(0, totalCount - maxVisibleItems)
    }

    /// 1: the image's own shape (a square without dimensions); 2: side by side; 3: one large tile
    /// beside two stacked; 4: two by two; 5: two over three; 6 or more: three over three.
    static func layout(
        totalCount: Int, width: CGFloat, seam: CGFloat = seam, singleItemDim: String? = nil
    ) -> MessageMediaGridLayout {
        let width = max(1, width)
        let half = (width - seam) / 2
        let third = (width - 2 * seam) / 3
        func row(y: CGFloat, count: Int, side: CGFloat) -> [CGRect] {
            (0..<count).map { CGRect(x: CGFloat($0) * (side + seam), y: y, width: side, height: side) }
        }
        let frames: [CGRect]
        switch visibleCount(totalCount: totalCount) {
        case 0:
            frames = []
        case 1:
            frames = [CGRect(origin: .zero, size: singleItemSize(width: width, dim: singleItemDim))]
        case 2:
            frames = row(y: 0, count: 2, side: half)
        case 3:
            let large = 2 * third + seam
            frames = [
                CGRect(x: 0, y: 0, width: large, height: large),
                CGRect(x: large + seam, y: 0, width: third, height: third),
                CGRect(x: large + seam, y: third + seam, width: third, height: third),
            ]
        case 4:
            frames = row(y: 0, count: 2, side: half) + row(y: half + seam, count: 2, side: half)
        case 5:
            frames = row(y: 0, count: 2, side: half) + row(y: half + seam, count: 3, side: third)
        default:
            frames = row(y: 0, count: 3, side: third) + row(y: third + seam, count: 3, side: third)
        }
        return MessageMediaGridLayout(
            size: CGSize(
                width: frames.map(\.maxX).max() ?? 0,
                height: frames.map(\.maxY).max() ?? 0
            ),
            frames: frames,
            overflowCount: hiddenCount(totalCount: totalCount)
        )
    }

    /// A lone image or video in its own proportions, as iOS's
    /// `MessageVisualMediaBubblePresentation.displaySize`: the aspect clamped to 0.35…2.857, no
    /// narrower than `singleItemMinimumWidth`, and a small source not blown up past that floor.
    /// `dim` is the reference's `WIDTHxHEIGHT`; without a usable one the tile is square.
    static func singleItemSize(width: CGFloat, dim: String?) -> CGSize {
        let extent = max(1, width)
        let parts = dim?.lowercased().split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false)
        guard let parts, parts.count == 2,
            let sourceWidth = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let sourceHeight = Double(parts[1].trimmingCharacters(in: .whitespaces)),
            sourceWidth.isFinite, sourceHeight.isFinite, sourceWidth > 0, sourceHeight > 0
        else { return CGSize(width: extent, height: extent) }

        let ratio = min(1 / 0.35, max(0.35, sourceWidth / sourceHeight))
        let minimumWidth = min(singleItemMinimumWidth, extent)
        var tileWidth = max(minimumWidth, min(extent, extent * ratio))
        var tileHeight = min(extent, extent / ratio)
        let shortSide = min(tileWidth, tileHeight)
        if shortSide > minimumWidth, shortSide > min(sourceWidth, sourceHeight) {
            let scale = minimumWidth / shortSide
            tileWidth *= scale
            tileHeight *= scale
        }
        return CGSize(width: max(1, tileWidth.rounded()), height: max(1, tileHeight.rounded()))
    }
}

nonisolated enum MediaDurationLabel {
    /// Stands in for a duration that is not known yet — an audio attachment still downloading,
    /// whose length only its payload can reveal. Deliberately unlocalized: it is the digits of
    /// `string(for:)` blanked out, so it has to occupy the same monospaced slot.
    static let placeholder = "--:--"

    static func string(for durationSeconds: Double) -> String {
        // The duration can be peer-derived (see MediaWaveformAnalyzer), so it may be
        // NaN, ±Infinity, negative, or larger than Int.max. The trapping Int(_:)
        // initializer would crash on non-finite or out-of-range values, so clamp the
        // floored duration into the representable range before converting.
        let total: Int
        if durationSeconds.isFinite {
            let flooredSeconds = durationSeconds.rounded(.down)
            if flooredSeconds <= 0 {
                total = 0
            } else if flooredSeconds >= Double(Int.max) {
                total = Int.max
            } else {
                total = Int(flooredSeconds)
            }
        } else {
            total = 0
        }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let seconds = total % 60

        if hours > 0 {
            return "\(hours):" + String(format: "%02d:%02d", minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

enum MediaDownloadState: Equatable {
    case idle
    case loading
    case loaded(MessageMediaDownload)
    case failed(String)

    /// The case name alone, for the public half of a download-failure log line.
    ///
    /// Spelled out rather than derived with `String(describing:)`, which would carry the associated
    /// values along with the case: `.failed`'s reason is the core's own text and `.loaded`'s payload
    /// is the file, and neither belongs in a `.public` field. A new case has to be named here, which
    /// is the point.
    var logLabel: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .loaded: "loaded"
        case .failed: "failed"
        }
    }
}

/// Where a sent-but-not-yet-published media message has got to.
///
/// Both in-flight cases render identically — one spinner over the whole bubble, never a badge per
/// attachment — because the user pressed Send once and is waiting for one thing to happen. They
/// stay distinct so a retry knows whether it has to re-upload or only re-publish.
nonisolated enum PendingOutgoingMediaMessageState: Hashable, Sendable {
    case uploading
    case publishing
    case failed

    var isInFlight: Bool {
        self != .failed
    }
}

/// A media message the user has already sent, still on its way to the relay.
///
/// Send does not wait for Blossom: pressing it empties the composer and parks the attachments
/// here, where the bubble renders them from the plaintext we are still holding while the uploads
/// finish. This is the row the transcript shows in the gap between "sent" and "published".
nonisolated struct PendingOutgoingMediaMessage: Identifiable, Hashable, Sendable {
    let id: UUID
    /// Stable idempotency and reconciliation identity for the draft submission.
    /// Retries reuse this value unless MDK terminally refused the token with `.refusedNewMembers`.
    var clientToken: String
    let attachments: [PendingMediaAttachment]
    let caption: String
    /// The message this answers, carried so a retry re-sends it as the same reply. Sent as the
    /// upload's `e`/`q` message tags (`MessageReplyTags`).
    let replyContext: MessageReplyContext?
    let createdAt: Date
    var state: PendingOutgoingMediaMessageState
    /// Set only when MDK explicitly reports `.refusedNewMembers` (final for the current token), so
    /// Retry starts a fresh submission instead of resending a permanently refused token.
    var needsFreshClientTokenOnRetry: Bool

    init(
        id: UUID = UUID(),
        clientToken: String? = nil,
        attachments: [PendingMediaAttachment],
        caption: String,
        replyContext: MessageReplyContext? = nil,
        createdAt: Date = Date(),
        state: PendingOutgoingMediaMessageState = .uploading,
        needsFreshClientTokenOnRetry: Bool = false
    ) {
        self.id = id
        self.clientToken = clientToken ?? id.uuidString.lowercased()
        self.attachments = attachments
        self.caption = caption
        self.replyContext = replyContext
        self.createdAt = createdAt
        self.state = state
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    /// Transitions this failed submission back to `.uploading`, minting a fresh client token only
    /// when MDK terminally refused the previous token with `.refusedNewMembers`.
    mutating func prepareRetry() {
        if needsFreshClientTokenOnRetry {
            clientToken = UUID().uuidString.lowercased()
            needsFreshClientTokenOnRetry = false
        }
        state = .uploading
    }

    mutating func markFailed(needsFreshClientTokenOnRetry: Bool) {
        state = .failed
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.clientToken == rhs.clientToken
            && lhs.attachments == rhs.attachments
            && lhs.caption == rhs.caption
            && lhs.replyContext == rhs.replyContext
            && lhs.createdAt == rhs.createdAt
            && lhs.state == rhs.state
            && lhs.needsFreshClientTokenOnRetry == rhs.needsFreshClientTokenOnRetry
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(clientToken)
        hasher.combine(attachments)
        hasher.combine(caption)
        hasher.combine(replyContext)
        hasher.combine(createdAt)
        hasher.combine(state)
        hasher.combine(needsFreshClientTokenOnRetry)
    }

    /// Attachments that render as grid tiles, matching `MessageItem.visualMediaAttachments` so a
    /// pending bubble and the published one it becomes lay out the same way.
    var visualAttachments: [PendingMediaAttachment] {
        attachments.filter { $0.kind == .image || $0.kind == .video }
    }

    var nonvisualAttachments: [PendingMediaAttachment] {
        attachments.filter { $0.kind == .audio || $0.kind == .file }
    }

    /// The one audio attachment that carries this message's loading state inside its own row, or
    /// `nil` when the bubble has to fall back to the centered overlay.
    ///
    /// An audio row has a natural home for progress — the circular well the play button lands in,
    /// which `MessageAudioRow` reserves at the same size whatever the row's state. A grid of tiles
    /// and a document row do not, so a message carrying either keeps the overlay; lighting up both
    /// treatments would give one Send press two loading indicators.
    var inlineLoadingAudioAttachment: PendingMediaAttachment? {
        guard attachments.count == 1, let only = attachments.first, only.kind == .audio else { return nil }
        return only
    }
}

/// Where a sent-but-not-yet-published text message has got to.
///
/// Text has no upload leg, so this looks thinner than the media states — but it carries a wait
/// media does not: `.queued`. Sends in one conversation publish in the order Send was pressed,
/// which means a message can be waiting on the one ahead of it without having reached the core at
/// all. While it is there, nothing else on screen represents it: the composer emptied on the Send
/// press and the core has no row to project yet.
nonisolated enum PendingOutgoingTextMessageState: Hashable, Sendable {
    /// Waiting for the send ahead of it in this conversation. This row is the only thing carrying
    /// the message — a relay that takes the predecessor thirty seconds to give up on used to be
    /// thirty seconds with the message nowhere at all.
    case queued
    /// Handed to the core and still awaiting durable local admission.
    case publishing
    /// Durably admitted locally by MDK and waiting for the authoritative projection to return the
    /// row carrying this client token. Renders like `.publishing`, but can retire immediately if
    /// the user leaves the conversation before the projection arrives.
    case admitted
    /// The publish failed and the core retracted its local projection, leaving this row the only
    /// copy of what the user wrote. It keeps the text and owns the retry.
    case failed

    var isInFlight: Bool {
        self != .failed
    }
}

/// A text message the user has already sent, still on its way to the relay.
///
/// The counterpart of `PendingOutgoingMediaMessage`, and here for the same reason: Send empties the
/// composer without waiting, so something has to hold the message in the meantime. Media always
/// needed it for the uploads; text needs it for the two windows where the core cannot speak for the
/// message — before the send reaches it, and after a failed publish rolls its projection back.
nonisolated struct PendingOutgoingTextMessage: Identifiable, Hashable, Sendable {
    let id: UUID
    /// Stable idempotency and reconciliation identity owned by the durable-send contract.
    /// Retries reuse this exact value unless MDK terminally refused the token with
    /// `.refusedNewMembers`; only a projected row carrying it retires the placeholder.
    var clientToken: String
    /// Exactly the bytes handed to the core: mentions already canonicalized, ends already trimmed.
    let text: String
    /// Carried so a retry re-sends the message as the reply it was, rather than as a loose message
    /// under the one it was answering.
    let replyContext: MessageReplyContext?
    let createdAt: Date
    var state: PendingOutgoingTextMessageState
    /// Set only when MDK explicitly reports `.refusedNewMembers` (final for the current token), so
    /// Retry starts a fresh submission instead of resending a permanently refused token.
    var needsFreshClientTokenOnRetry: Bool

    init(
        id: UUID = UUID(),
        clientToken: String? = nil,
        text: String,
        replyContext: MessageReplyContext? = nil,
        createdAt: Date = Date(),
        state: PendingOutgoingTextMessageState = .queued,
        needsFreshClientTokenOnRetry: Bool = false
    ) {
        self.id = id
        self.clientToken = clientToken ?? id.uuidString.lowercased()
        self.text = text
        self.replyContext = replyContext
        self.createdAt = createdAt
        self.state = state
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }

    /// Transitions this failed submission back to `.publishing`, minting a fresh client token only
    /// when MDK terminally refused the previous token with `.refusedNewMembers`.
    mutating func prepareRetry() {
        if needsFreshClientTokenOnRetry {
            clientToken = UUID().uuidString.lowercased()
            needsFreshClientTokenOnRetry = false
        }
        state = .publishing
    }

    mutating func markFailed(needsFreshClientTokenOnRetry: Bool) {
        state = .failed
        self.needsFreshClientTokenOnRetry = needsFreshClientTokenOnRetry
    }
}

/// One row in the transcript's pending tail, whichever kind of send produced it.
///
/// The two pending lists are separate — they wait on entirely different things — but they share one
/// stretch of transcript, so they cannot each render their own `ForEach`: that orders every text
/// row before every media row, and a photo sent before a sentence would appear after it.
nonisolated enum PendingOutgoingMessageRow: Identifiable, Hashable, Sendable {
    case text(PendingOutgoingTextMessage)
    case media(PendingOutgoingMediaMessage)

    var id: UUID {
        switch self {
        case .text(let message): message.id
        case .media(let message): message.id
        }
    }

    var createdAt: Date {
        switch self {
        case .text(let message): message.createdAt
        case .media(let message): message.createdAt
        }
    }
}

nonisolated struct PendingMediaAttachment: Identifiable, Hashable, Sendable {
    let id: UUID
    let fileName: String
    let mediaType: String
    let data: Data
    /// SHA-256 of `data`, the digest a media reference carries as `plaintextSha256`.
    ///
    /// Computed once here rather than on demand: it is how a published row is recognized as one of
    /// *these* bytes — by `MessageBubble` looking for a plaintext it already holds, and by the
    /// placeholder's own retirement — and both would otherwise rehash megabytes inside a render.
    let plaintextSHA256: String
    let dim: String?
    let thumbhash: String?
    let durationSeconds: Double?
    let waveformSamples: [CGFloat]
    /// Set only for audio the user recorded here, in the composer. Such a recording is not a
    /// staged media file: it takes the composer over on its own and is sent as an audio-only
    /// message, so it never mixes with text or other attachments. Audio *files* the user
    /// attaches stay ordinary media and leave this `false`.
    let isVoiceMessage: Bool

    init(
        id: UUID = UUID(),
        fileName: String,
        mediaType: String,
        data: Data,
        dim: String?,
        thumbhash: String? = nil,
        durationSeconds: Double? = nil,
        waveformSamples: [CGFloat] = [],
        isVoiceMessage: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.mediaType = mediaType
        self.data = data
        self.plaintextSHA256 = MessageMediaDiskCacheKey.plaintextDigest(for: data)
        self.dim = dim
        self.thumbhash = thumbhash
        self.durationSeconds = durationSeconds
        self.waveformSamples = waveformSamples
        self.isVoiceMessage = isVoiceMessage
    }

    var kind: MessageMediaKind {
        OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
    }

    var uploadRequest: MediaUploadAttachmentRequestFfi {
        MediaUploadAttachmentRequestFfi(
            fileName: fileName,
            mediaType: mediaType,
            plaintext: data,
            dim: dim,
            thumbhash: thumbhash
        )
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    var durationLabel: String? {
        guard let durationSeconds else { return nil }
        return MediaDurationLabel.string(for: durationSeconds)
    }
}

nonisolated struct VoiceRecordingResult: Sendable {
    let url: URL
    let fileName: String
    let durationSeconds: Double
    let waveformSamples: [CGFloat]
}

nonisolated enum OutgoingMediaAttachmentPolicy {
    /// Recognizes a draft attachment as audio recorded in this composer.
    ///
    /// A persisted draft crosses the FFI boundary as a plain media record with no "recorded
    /// here" flag, so a restored recording is identified by the exact name
    /// `MediaPlaybackTempStore.prepareVoiceRecordingFile` gave it — `voice-<UUID>.m4a`.
    /// Requiring the UUID stem keeps a user's own `voice-notes.m4a` an ordinary attachment.
    static func isVoiceRecordingFileName(_ fileName: String, mediaType: String) -> Bool {
        guard supportedAudioMediaTypes.contains(mediaType.lowercased()) else { return false }
        let name = fileName.lowercased()
        guard name.hasSuffix(".m4a") else { return false }
        let stem = name.dropLast(".m4a".count)
        guard stem.hasPrefix("voice-") else { return false }
        return UUID(uuidString: String(stem.dropFirst("voice-".count))) != nil
    }

    static let supportedAudioMediaTypes: Set<String> = [
        "audio/aac",
        "audio/mp4",
        "audio/mpeg",
        "audio/wav",
        "audio/x-m4a",
        "audio/x-wav",
    ]

    static let supportedVideoMediaTypes: Set<String> = [
        "video/mp4",
        "video/quicktime",
    ]

    static let supportedDocumentMediaTypes: Set<String> = [
        "application/json",
        "application/msword",
        "application/pdf",
        "application/rtf",
        "application/vnd.ms-excel",
        "application/vnd.ms-powerpoint",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/x-yaml",
        "application/x-zip-compressed",
        "application/xml",
        "application/yaml",
        "application/zip",
        "text/csv",
        "text/html",
        "text/json",
        "text/markdown",
        "text/plain",
        "text/rtf",
        "text/x-markdown",
        "text/x-yaml",
        "text/xml",
        "text/yaml",
    ]

    static let supportedDocumentExtensions: Set<String> = [
        "csv",
        "doc",
        "docx",
        "htm",
        "html",
        "json",
        "markdown",
        "md",
        "pdf",
        "ppt",
        "pptx",
        "rtf",
        "txt",
        "xls",
        "xlsx",
        "xml",
        "yaml",
        "yml",
        "zip",
    ]

    static let fileImporterAllowedTypes: [UTType] = {
        var types: [UTType] = [.image, .movie, .audio, .pdf, .plainText, .rtf, .commaSeparatedText, .json]
        for ext in supportedDocumentExtensions.sorted() {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    static func canonicalMediaType(_ mediaType: String) -> String {
        let base =
            mediaType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? mediaType
        let canonical = base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return canonical == "image/jpg" ? "image/jpeg" : canonical
    }

    static func isDecodableImageMediaType(_ mediaType: String) -> Bool {
        let canonical = canonicalMediaType(mediaType)
        guard canonical.hasPrefix("image/") else { return false }
        return canonical != "image/svg+xml"
    }

    static func isSupported(mediaType: String, fileName: String? = nil) -> Bool {
        let canonical = canonicalMediaType(mediaType)
        if isDecodableImageMediaType(canonical) { return true }
        if supportedVideoMediaTypes.contains(canonical) { return true }
        if supportedAudioMediaTypes.contains(canonical) { return true }
        if supportedDocumentMediaTypes.contains(canonical) { return true }
        if let fileName {
            // `pathExtension`, as in `fileExtension(for:fileName:)`: `README` has no extension.
            let fileExtension = (fileName as NSString).pathExtension
            return supportedDocumentExtensions.contains(fileExtension.lowercased())
        }
        return false
    }

    static func mediaType(typeIdentifier: String?, fileName: String?, fallbackKind: MessageMediaKind?) -> String? {
        if let typeIdentifier,
            let type = UTType(typeIdentifier),
            let mediaType = type.preferredMIMEType
        {
            return canonicalMediaType(mediaType)
        }
        if let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let mediaType = mediaType(forFileExtension: fileExtension)
        {
            return canonicalMediaType(mediaType)
        }
        switch fallbackKind {
        case .video:
            return "video/mp4"
        case .audio:
            return "audio/mp4"
        case .image:
            return "image/jpeg"
        case .file, .none:
            return nil
        }
    }

    /// App-controlled extension-to-MIME mapping used for scratch suffix inference and as
    /// the first lookup in `mediaType(forFileExtension:)`. Extensions outside this list
    /// must not influence scratch paths even when UTType recognizes them.
    private static func allowlistedMediaType(forFileExtension fileExtension: String) -> String? {
        switch fileExtension.lowercased() {
        case "gif":
            return "image/gif"
        case "heic":
            return "image/heic"
        case "jpeg", "jpg":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "webp":
            return "image/webp"
        case "aac":
            return "audio/aac"
        case "m4a":
            return "audio/mp4"
        case "mp3":
            return "audio/mpeg"
        case "wav":
            return "audio/wav"
        case "mov":
            return "video/quicktime"
        case "mp4", "m4v":
            return "video/mp4"
        case "txt":
            return "text/plain"
        case "csv":
            return "text/csv"
        case "json":
            return "application/json"
        case "rtf":
            return "application/rtf"
        case "pdf":
            return "application/pdf"
        case "doc":
            return "application/msword"
        case "docx":
            return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls":
            return "application/vnd.ms-excel"
        case "xlsx":
            return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt":
            return "application/vnd.ms-powerpoint"
        case "pptx":
            return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default:
            return nil
        }
    }

    static func mediaType(forFileExtension fileExtension: String) -> String? {
        if let allowlisted = allowlistedMediaType(forFileExtension: fileExtension) {
            return allowlisted
        }
        return UTType(filenameExtension: fileExtension.lowercased())?.preferredMIMEType
    }

    static func fileExtension(for mediaType: String, fileName: String? = nil) -> String {
        // `pathExtension`, not the last `.`-separated piece: `README` has no extension, and
        // splitting would hand back the whole name as one. Every name lookup here parses it so.
        if let fileName {
            let ext = (fileName as NSString).pathExtension
            if !ext.isEmpty { return ext.lowercased() }
        }
        switch canonicalMediaType(mediaType) {
        case "image/jpeg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/gif":
            return "gif"
        case "image/heic":
            return "heic"
        case "image/webp":
            return "webp"
        case "video/mp4":
            return "mp4"
        case "video/quicktime":
            return "mov"
        case "audio/aac", "audio/mp4", "audio/x-m4a":
            return "m4a"
        case "audio/mpeg":
            return "mp3"
        case "audio/wav", "audio/x-wav":
            return "wav"
        case "application/pdf":
            return "pdf"
        case "application/json", "text/json":
            return "json"
        case "application/rtf", "text/rtf":
            return "rtf"
        case "text/csv":
            return "csv"
        case "text/plain":
            return "txt"
        case "application/msword":
            return "doc"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document":
            return "docx"
        case "application/vnd.ms-excel":
            return "xls"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":
            return "xlsx"
        case "application/vnd.ms-powerpoint":
            return "ppt"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation":
            return "pptx"
        case "text/markdown", "text/x-markdown":
            return "md"
        case "application/zip", "application/x-zip-compressed":
            return "zip"
        case "application/yaml", "application/x-yaml", "text/yaml", "text/x-yaml":
            return "yaml"
        case "application/xml", "text/xml":
            return "xml"
        case "text/html":
            return "html"
        default:
            return "bin"
        }
    }

    /// Canonical scratch-file suffix for decrypted media handoff.
    ///
    /// Peer `fileName` is consulted only when `mediaType` is empty or generic
    /// (`application/octet-stream`). In that case an allowlisted extension maps to a known
    /// media type, and a supported document extension with no mapping (`md`, `zip`, …) is
    /// kept as is so Launch Services can still pick an app. The returned suffix is always a
    /// member of an app-controlled list; peer basename text is never copied into the path.
    static func scratchFileExtension(for mediaType: String, fileName: String?) -> String {
        let canonical = canonicalMediaType(mediaType)
        if shouldInferKindFromFileName(canonicalMediaType: canonical),
            let fileName,
            case let fileExtension = (fileName as NSString).pathExtension.lowercased(), !fileExtension.isEmpty
        {
            if let resolved = allowlistedMediaType(forFileExtension: fileExtension) {
                return Self.fileExtension(for: canonicalMediaType(resolved))
            }
            if supportedDocumentExtensions.contains(fileExtension) {
                return fileExtension
            }
        }
        return fileExtension(for: canonical)
    }

    static func kind(mediaType: String, fileName: String? = nil) -> MessageMediaKind {
        let canonical = canonicalMediaType(mediaType)
        if let kind = kind(canonicalMediaType: canonical) { return kind }
        // Only generic/unknown media types should defer to the filename. Concrete
        // document types like `application/pdf` must remain authoritative even if a
        // mismatched extension is supplied.
        if shouldInferKindFromFileName(canonicalMediaType: canonical),
            let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let resolved = Self.mediaType(forFileExtension: fileExtension),
            let kind = kind(canonicalMediaType: canonicalMediaType(resolved))
        {
            return kind
        }
        return .file
    }

    private static func kind(canonicalMediaType canonical: String) -> MessageMediaKind? {
        if isDecodableImageMediaType(canonical) { return .image }
        if canonical.hasPrefix("video/") { return .video }
        if canonical.hasPrefix("audio/") { return .audio }
        return nil
    }

    private static func shouldInferKindFromFileName(canonicalMediaType canonical: String) -> Bool {
        canonical.isEmpty || canonical == "application/octet-stream"
    }
}

nonisolated struct OutgoingMediaPasteboardAttachment: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case fileURL(URL)
        case imageData(Data, typeIdentifier: String?)
    }

    let payload: Payload
}

@MainActor
enum OutgoingMediaPasteboardReader {
    /// GIF first: a copied GIF usually also offers a TIFF or PNG of its first frame, and taking
    /// that one would send a still.
    private static let preferredImagePasteboardTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.png.identifier),
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.tiff.identifier),
    ]
    private static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static func attachments(from pasteboard: NSPasteboard) -> [OutgoingMediaPasteboardAttachment] {
        let itemAttachments = pasteboard.pasteboardItems?.compactMap(attachment(from:)) ?? []
        if !itemAttachments.isEmpty {
            return itemAttachments
        }
        let fileAttachments = legacyFileURLs(from: pasteboard)
            .map { OutgoingMediaPasteboardAttachment(payload: .fileURL($0)) }
        if !fileAttachments.isEmpty {
            return fileAttachments
        }
        if let imageData = imageDataFromPasteboardFallback(pasteboard) {
            return [
                OutgoingMediaPasteboardAttachment(
                    payload: .imageData(imageData, typeIdentifier: UTType.tiff.identifier)
                )
            ]
        }
        return []
    }

    private static func attachment(from item: NSPasteboardItem) -> OutgoingMediaPasteboardAttachment? {
        if let url = fileURL(from: item) {
            return OutgoingMediaPasteboardAttachment(payload: .fileURL(url))
        }
        if let image = imageData(from: item) {
            return OutgoingMediaPasteboardAttachment(
                payload: .imageData(image.data, typeIdentifier: image.typeIdentifier)
            )
        }
        return nil
    }

    private static func fileURL(from item: NSPasteboardItem) -> URL? {
        guard let value = item.string(forType: .fileURL),
            let url = URL(string: value),
            url.isFileURL
        else {
            return nil
        }
        return url
    }

    private static func imageData(from item: NSPasteboardItem) -> (data: Data, typeIdentifier: String?)? {
        for type in orderedImagePasteboardTypes(from: item) {
            guard let data = item.data(forType: type), !data.isEmpty else { continue }
            return (data, type.rawValue)
        }
        return nil
    }

    private static func orderedImagePasteboardTypes(from item: NSPasteboardItem) -> [NSPasteboard.PasteboardType] {
        var ordered = preferredImagePasteboardTypes.filter { item.types.contains($0) }
        for type in item.types where !ordered.contains(type) && isImagePasteboardType(type) {
            ordered.append(type)
        }
        return ordered
    }

    private static func isImagePasteboardType(_ type: NSPasteboard.PasteboardType) -> Bool {
        UTType(type.rawValue)?.conforms(to: .image) == true
    }

    private static func legacyFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let paths = pasteboard.propertyList(forType: legacyFilenamesPasteboardType) as? [String] else {
            return []
        }
        return paths.map(URL.init(fileURLWithPath:)).filter(\.isFileURL)
    }

    private static func imageDataFromPasteboardFallback(_ pasteboard: NSPasteboard) -> Data? {
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return image.tiffRepresentation
    }
}

nonisolated enum OutgoingMediaDraftProcessor {
    static let maxAttachmentCount = 10
    static let maxLongEdge: CGFloat = 2048
    static let maxImageAttachmentBytes = 10 * 1024 * 1024
    /// Images are decoded into a resident bitmap before they are re-encoded, so their source stays
    /// under this bound whatever the attachment cap.
    static let maxImageSourceBytes = 50 * 1024 * 1024
    /// MDK's largest encrypted media blob (512 MiB) less the AEAD tag encryption adds to it.
    static let maxAttachmentBytes = 512 * 1024 * 1024 - Int(MediaFileUploadLimit.aeadTagBytes)
    /// The largest attachment whose bytes cross the FFI as one array: it is saved into the draft
    /// inline, sent through the byte upload and kept in the host media cache. A larger one is held
    /// in the draft as a file MDK copies (`ComposerDraftStore`) and streams to MDK from files on
    /// Send. It is also the old attachment cap, so everything it admits keeps the byte path.
    static let maxInlineAttachmentBytes = 50 * 1024 * 1024

    /// Whether a picked file of `kind` is sent as its own bytes. Images are decoded and re-encoded,
    /// so their source size is neither the upload size nor bound by the attachment cap.
    static func sendsSourceBytes(_ kind: MessageMediaKind?) -> Bool {
        kind != .image
    }

    /// The size a picked file may have before it is read: images are refused at their decode
    /// limit, everything else at the attachment cap.
    static func maxSourceBytes(for kind: MessageMediaKind?) -> Int {
        sendsSourceBytes(kind) ? maxAttachmentBytes : maxImageSourceBytes
    }

    /// Whether `attachment` is small enough for its bytes to cross the FFI as one array.
    static func isInline(_ attachment: PendingMediaAttachment) -> Bool {
        attachment.data.count <= maxInlineAttachmentBytes
    }

    /// The composer's attachments once `added` is staged: a recording is sent on its own, and new
    /// audio replaces the previous audio attachment.
    static func attachmentsKept(
        _ attachments: [PendingMediaAttachment],
        adding added: PendingMediaAttachment
    ) -> [PendingMediaAttachment] {
        if added.isVoiceMessage { return [] }
        if added.kind == .audio { return attachments.filter { $0.kind != .audio } }
        return attachments
    }

    /// Whether `attachment` still fits in one send beside `kept`, against MDK's per-send bound.
    static func fitsInOneSend(
        _ attachment: PendingMediaAttachment,
        alongside kept: [PendingMediaAttachment],
        limit: UInt64 = maxFileMediaCiphertextBytes()
    ) -> Bool {
        MediaFileUploadLimit.fits(attachment.data.count, alongside: kept.map(\.data.count), limit: limit)
    }

    enum Failure: LocalizedError {
        case unsupportedImage
        case unsupportedAttachment
        case encodingFailed
        /// The attachment's size and the cap it broke. Images have two caps — the raw file, and
        /// the re-encoded JPEG — so the limit travels with the failure rather than being assumed.
        case attachmentTooLarge(Int, limit: Int = OutgoingMediaDraftProcessor.maxAttachmentBytes)

        var errorDescription: String? {
            switch self {
            case .unsupportedImage:
                return L10n.string("That image could not be opened.")
            case .unsupportedAttachment:
                return L10n.string("That file type is not supported.")
            case .encodingFailed:
                return L10n.string("That attachment could not be prepared.")
            case .attachmentTooLarge(_, let limit):
                return String(
                    format: L10n.string("That attachment is too large to send. The limit is %@."),
                    AttachmentRejection.formattedLimit(limit, locale: AppLanguage.currentLocale)
                )
            }
        }
    }

    private struct SendableAttachment: @unchecked Sendable {
        let attachment: PendingMediaAttachment
    }

    static func preparedAttachment(fromFileURL url: URL) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () async throws -> SendableAttachment in
            // A dropped symlink stands for its target: measure and read the target, since the
            // clone `PickedMediaFile` maps would otherwise be the link itself. A no-op for a
            // regular file.
            let target = url.resolvingSymlinksInPath()
            let resourceValues = try target.resourceValues(forKeys: [
                .contentTypeKey, .nameKey, .fileSizeKey, .isDirectoryKey,
            ])
            guard resourceValues.isDirectory != true else {
                throw Failure.unsupportedAttachment
            }
            let fileName = resourceValues.name ?? target.lastPathComponent
            let sourceLimit = maxSourceBytes(
                for: kind(for: resourceValues.contentType?.identifier, fileName: fileName)
            )
            if let fileSize = resourceValues.fileSize, fileSize > sourceLimit {
                throw Failure.attachmentTooLarge(fileSize, limit: sourceLimit)
            }
            let data = try readAttachmentData(from: target)
            return try await SendableAttachment(
                attachment: preparedAttachmentValue(
                    from: data,
                    fileName: fileName,
                    typeIdentifier: resourceValues.contentType?.identifier
                ))
        }.value
        return prepared.attachment
    }

    static func preparedAttachment(
        fromPastedImageData data: Data,
        typeIdentifier: String?
    ) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () async throws -> SendableAttachment in
            let attachment = try await preparedAttachmentValue(
                from: data,
                fileName: "pasted-image-\(Int(Date().timeIntervalSince1970)).jpg",
                typeIdentifier: typeIdentifier
            )
            return SendableAttachment(attachment: attachment)
        }.value
        return prepared.attachment
    }

    /// Maps the file rather than reading it into resident memory: an attachment may be hundreds of
    /// megabytes. The mapping is of a private, already-unlinked clone (`PickedMediaFile`), so the
    /// picked file changing or vanishing afterwards cannot fault the mapped pages.
    private static func readAttachmentData(from url: URL) throws -> Data {
        let data = try PickedMediaFile.mappedData(from: url)
        try enforceRawAttachmentSize(data)
        return data
    }

    static func preparedVoiceAttachment(from recording: VoiceRecordingResult) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () throws -> SendableAttachment in
            defer { try? FileManager.default.removeItem(at: recording.url) }
            let data = try Data(contentsOf: recording.url)
            guard data.count <= maxAttachmentBytes else {
                throw Failure.attachmentTooLarge(data.count)
            }
            return SendableAttachment(
                attachment: PendingMediaAttachment(
                    fileName: sanitizedFileName(
                        recording.fileName,
                        fallbackStem: "voice-\(Int(Date().timeIntervalSince1970))",
                        fallbackExtension: "m4a"
                    ),
                    mediaType: "audio/mp4",
                    data: data,
                    dim: nil,
                    durationSeconds: recording.durationSeconds,
                    // Kept at the resolution the meter recorded it at, not folded down to the
                    // playback waveform's buckets: the staged recording draws one bar per 40 ms of
                    // sound, and it has to have a level per bar to draw.
                    waveformSamples: MediaWaveformAnalyzer.normalized(
                        recording.waveformSamples,
                        count: VoiceRecordingWaveform.storedSampleCount(
                            forMeteredCount: recording.waveformSamples.count
                        )
                    ),
                    isVoiceMessage: true
                ))
        }.value
        return prepared.attachment
    }

    private static func preparedAttachmentValue(
        from data: Data,
        fileName: String?,
        typeIdentifier: String?
    ) async throws -> PendingMediaAttachment {
        // Keep the raw-size invariant in the common funnel too, so no caller can
        // branch into image decoding with unbounded data.
        try enforceRawAttachmentSize(data)
        let kind = kind(for: typeIdentifier, fileName: fileName)
        if kind == .image {
            guard data.count <= maxImageSourceBytes else {
                throw Failure.attachmentTooLarge(data.count, limit: maxImageSourceBytes)
            }
            return try imageAttachment(from: data, fileName: fileName)
        }
        guard
            let mediaType = OutgoingMediaAttachmentPolicy.mediaType(
                typeIdentifier: typeIdentifier,
                fileName: fileName,
                fallbackKind: kind
            ),
            OutgoingMediaAttachmentPolicy.isSupported(mediaType: mediaType, fileName: fileName)
        else {
            throw Failure.unsupportedAttachment
        }
        let videoDim = kind == .video ? await MediaVideoMetadata.dim(from: data, mediaType: mediaType) : nil
        return try genericAttachment(
            from: data,
            fileName: fileName,
            mediaType: mediaType,
            kind: kind,
            videoDim: videoDim
        )
    }

    private static func enforceRawAttachmentSize(_ data: Data) throws {
        guard data.count <= maxAttachmentBytes else {
            throw Failure.attachmentTooLarge(data.count)
        }
    }

    static func kind(for typeIdentifier: String?, fileName: String?) -> MessageMediaKind? {
        if let typeIdentifier, let type = UTType(typeIdentifier) {
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .movie) { return .video }
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .pdf) || type.conforms(to: .text) {
                return .file
            }
        }
        if let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let mediaType = OutgoingMediaAttachmentPolicy.mediaType(forFileExtension: fileExtension)
        {
            return OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
        }
        return nil
    }

    private static func genericAttachment(
        from data: Data,
        fileName: String?,
        mediaType: String,
        kind: MessageMediaKind?,
        videoDim: String?
    ) throws -> PendingMediaAttachment {
        let sanitizedName = sanitizedFileName(
            fileName,
            fallbackStem: kind == .audio
                ? "audio-\(Int(Date().timeIntervalSince1970))" : "attachment-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType, fileName: fileName)
        )
        let audioMetadata = kind == .audio ? MediaWaveformAnalyzer.metadata(from: data, mediaType: mediaType) : nil
        return PendingMediaAttachment(
            fileName: sanitizedName,
            mediaType: mediaType,
            data: data,
            dim: videoDim,
            durationSeconds: audioMetadata?.durationSeconds,
            waveformSamples: audioMetadata?.samples ?? []
        )
    }

    private static func imageAttachment(from data: Data, fileName: String?) throws -> PendingMediaAttachment {
        if let gif = gifAttachment(from: data, fileName: fileName) {
            return gif
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw Failure.unsupportedImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongEdge),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unsupportedImage
        }
        let encoded = try encodeJPEG(image)
        guard encoded.count <= maxImageAttachmentBytes else {
            throw Failure.attachmentTooLarge(encoded.count, limit: maxImageAttachmentBytes)
        }
        return PendingMediaAttachment(
            fileName: sanitizedImageFileName(fileName),
            mediaType: "image/jpeg",
            data: encoded,
            dim: "\(image.width)x\(image.height)"
        )
    }

    /// A GIF stays a GIF: flattening it to a JPEG kept only its first frame. One that is
    /// malformed, out of bounds, or still over the byte cap once re-encoded falls back to the
    /// still-image path, so the user gets a photo rather than an error.
    private static func gifAttachment(from data: Data, fileName: String?) -> PendingMediaAttachment? {
        guard AttachmentGIF.hasSignature(data),
            let encoded = AttachmentGIF.reencoded(data, maxPixelEdge: Int(maxLongEdge)),
            encoded.data.count <= maxImageAttachmentBytes
        else { return nil }
        var name = sanitizedFileName(
            fileName,
            fallbackStem: "animation-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: "gif"
        )
        if !name.lowercased().hasSuffix(".gif") {
            name = "\((name as NSString).deletingPathExtension).gif"
        }
        return PendingMediaAttachment(
            fileName: name,
            mediaType: AttachmentGIF.mediaType,
            data: encoded.data,
            dim: "\(encoded.width)x\(encoded.height)"
        )
    }

    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        for quality in [0.86, 0.74, 0.62, 0.52] as [CGFloat] {
            if let data = jpegData(from: image, quality: quality), data.count <= maxImageAttachmentBytes {
                return data
            }
        }
        throw Failure.encodingFailed
    }

    private static func jpegData(from image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func sanitizedImageFileName(_ fileName: String?) -> String {
        let name = sanitizedFileName(
            fileName,
            fallbackStem: "photo-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: "jpg"
        )
        let lower = name.lowercased()
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
            return name
        }
        return "\(name).jpg"
    }

    /// The attachment's own name, kept as the user sees it in Finder — spaces, accents and all.
    ///
    /// Only what could mislead a receiver is removed: any directory part, control and bidi characters,
    /// the HFS `:` separator, and leading dots (`MediaFileDownloader.sanitizedFileName`, the rule
    /// the receiving side applies when it saves). A name without an extension keeps none: the
    /// receiver types the attachment by its media type, not by its name. The fallback name is
    /// only for an attachment that arrived with no usable name at all.
    /// C0/C1 controls and the bidi controls that can make `fdp.exe` read as `exe.pdf`.
    ///
    /// Not all of `Cf` (`CharacterSet.controlCharacters`): that also holds U+200C ZWNJ, which
    /// Persian spelling depends on, and U+200D ZWJ, which joins emoji sequences like 👨‍👩‍👧.
    private static let strippedFormatScalars: Set<Unicode.Scalar> = {
        let values: [UInt32] = [0x061C, 0x200E, 0x200F] + Array(0x202A...0x202E) + Array(0x2066...0x2069)
        return Set(values.compactMap(Unicode.Scalar.init))
    }()

    private static func isStrippedFromAttachmentNames(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || strippedFormatScalars.contains(scalar)
    }

    static func sanitizedFileName(
        _ fileName: String?,
        fallbackStem: String,
        fallbackExtension: String
    ) -> String {
        let scalars = (fileName ?? "").unicodeScalars.filter { !isStrippedFromAttachmentNames($0) }
        let withoutControls = String(String.UnicodeScalarView(scalars))
        guard let sanitized = MediaFileDownloader.sanitizedFileNameIfUsable(withoutControls) else {
            return "\(fallbackStem).\(fallbackExtension)"
        }
        return sanitized
    }
}

nonisolated enum MediaWaveformAnalyzer {
    struct Metadata: Equatable, Sendable {
        let durationSeconds: Double?
        let samples: [CGFloat]
    }

    static let sampleCount = 36
    static let fallbackSamples: [CGFloat] = fallback()
    static let chunkFrameCapacityCeiling: AVAudioFrameCount = 65_536
    static let maxChunkBytes: Int = 4 * 1024 * 1024
    static let maxChannelCount: AVAudioChannelCount = 32
    static let maxAnalyzedFrames: AVAudioFramePosition = 48_000 * 60 * 30

    static func normalized(_ values: [CGFloat], count: Int = sampleCount) -> [CGFloat] {
        let bounded = values.map { min(1, max(0.05, $0)) }
        guard !bounded.isEmpty else { return fallback(count: count) }
        if bounded.count == count { return bounded }
        let bucketSize = Double(bounded.count) / Double(count)
        return (0..<count).map { index in
            let start = Int((Double(index) * bucketSize).rounded(.down))
            let end = min(bounded.count, Int((Double(index + 1) * bucketSize).rounded(.up)))
            let slice = bounded[max(0, start)..<max(start + 1, end)]
            return max(0.08, slice.reduce(0, +) / CGFloat(slice.count))
        }
    }

    static func fallback(count: Int = sampleCount) -> [CGFloat] {
        (0..<count).map { index in
            let phase = CGFloat(index % 9) / 8
            return 0.24 + sin(phase * .pi) * 0.48
        }
    }

    static func chunkFrameCapacity(
        channelCount: AVAudioChannelCount,
        bytesPerSample: Int
    ) -> AVAudioFrameCount {
        let channels = max(1, Int(channelCount))
        let sampleBytes = max(1, bytesPerSample)
        let perFrameBytes = channels * sampleBytes
        let framesInBudget = max(1, maxChunkBytes / perFrameBytes)
        return AVAudioFrameCount(min(framesInBudget, Int(chunkFrameCapacityCeiling)))
    }

    static func analyzedFrameCount(totalFrames: AVAudioFramePosition) -> AVAudioFramePosition {
        guard totalFrames > 0 else { return 0 }
        return min(totalFrames, maxAnalyzedFrames)
    }

    static func nextChunkFrameCount(
        analyzedFrames: AVAudioFramePosition,
        framesProcessed: AVAudioFramePosition,
        chunkCapacity: AVAudioFrameCount
    ) -> AVAudioFrameCount {
        let remaining = analyzedFrames - framesProcessed
        guard remaining > 0 else { return 0 }
        return AVAudioFrameCount(min(AVAudioFramePosition(chunkCapacity), remaining))
    }

    static func bucketIndex(
        forFrame frame: AVAudioFramePosition,
        analyzedFrames: AVAudioFramePosition,
        bucketCount: Int = sampleCount
    ) -> Int {
        guard analyzedFrames > 0, bucketCount > 0 else { return 0 }
        let index = Int(frame * AVAudioFramePosition(bucketCount) / analyzedFrames)
        return min(bucketCount - 1, max(0, index))
    }

    static func metadata(from data: Data, mediaType: String) -> Metadata {
        TemporaryOutgoingMediaFile.withURL(
            data: data,
            fileExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType),
            fallback: Metadata(durationSeconds: nil, samples: fallback())
        ) { url in
            do {
                let file = try AVAudioFile(forReading: url)
                let format = file.processingFormat
                let sampleRate = format.sampleRate
                let totalFrames = file.length
                let duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : nil

                let analyzedFrames = analyzedFrameCount(totalFrames: totalFrames)
                guard analyzedFrames > 0 else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let channelCount = format.channelCount
                guard channelCount > 0, channelCount <= maxChannelCount else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let bitsPerChannel = Int(format.streamDescription.pointee.mBitsPerChannel)
                let bytesPerSample =
                    bitsPerChannel > 0
                    ? (bitsPerChannel + 7) / 8
                    : MemoryLayout<Float>.size
                let chunkCapacity = chunkFrameCapacity(
                    channelCount: channelCount,
                    bytesPerSample: bytesPerSample
                )

                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCapacity) else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                var peaks = [Float](repeating: 0, count: sampleCount)
                var counts = [Int](repeating: 0, count: sampleCount)
                var framesProcessed: AVAudioFramePosition = 0

                while true {
                    let toRead = nextChunkFrameCount(
                        analyzedFrames: analyzedFrames,
                        framesProcessed: framesProcessed,
                        chunkCapacity: chunkCapacity
                    )
                    guard toRead > 0 else { break }
                    buffer.frameLength = 0
                    try file.read(into: buffer, frameCount: toRead)
                    let read = Int(buffer.frameLength)
                    guard read > 0, let channel = buffer.floatChannelData?[0] else { break }
                    for offset in 0..<read {
                        let bucket = bucketIndex(
                            forFrame: framesProcessed + AVAudioFramePosition(offset),
                            analyzedFrames: analyzedFrames
                        )
                        let value = abs(channel[offset])
                        if value > peaks[bucket] { peaks[bucket] = value }
                        counts[bucket] += 1
                    }
                    framesProcessed += AVAudioFramePosition(read)
                }

                guard framesProcessed > 0 else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let samples = (0..<sampleCount).map { index -> CGFloat in
                    guard counts[index] > 0 else { return 0.08 }
                    return CGFloat(min(1, max(0.05, sqrt(peaks[index]))))
                }
                return Metadata(durationSeconds: duration, samples: normalized(samples))
            } catch {
                return Metadata(durationSeconds: nil, samples: fallback())
            }
        }
    }
}

nonisolated final class MessageAudioMetadataCache: @unchecked Sendable {
    typealias Analyzer = @Sendable (DownloadedMediaPayload, String) -> MediaWaveformAnalyzer.Metadata

    static let shared = MessageAudioMetadataCache()

    private let lock = NSLock()
    private let entryLimit: Int
    private let analyzer: Analyzer
    private var cached: [String: MediaWaveformAnalyzer.Metadata] = [:]
    private var accessOrder: [String] = []
    private var inFlight: [String: Task<MediaWaveformAnalyzer.Metadata, Never>] = [:]
    private var generation = 0

    init(
        entryLimit: Int = 128,
        analyzer: @escaping Analyzer = { payload, mediaType in
            MediaWaveformAnalyzer.metadata(from: payload.data, mediaType: mediaType)
        }
    ) {
        self.entryLimit = max(1, entryLimit)
        self.analyzer = analyzer
    }

    func metadata(for download: MessageMediaDownload) async -> MediaWaveformAnalyzer.Metadata {
        await metadata(for: download.payload, mediaType: download.mediaType)
    }

    func metadata(
        for payload: DownloadedMediaPayload,
        mediaType: String
    ) async -> MediaWaveformAnalyzer.Metadata {
        let key = payload.id
        let task: Task<MediaWaveformAnalyzer.Metadata, Never>
        let taskGeneration: Int

        // Scoped `withLock` rather than manual lock/unlock: `lock()`/`unlock()` are unavailable
        // from async contexts (a lock must not be held across a suspension). The critical
        // sections here are fully synchronous — the `await`s happen *outside* the lock — so the
        // behavior is unchanged; resolve what to do under the lock, then suspend without it.
        enum Lookup {
            case cached(MediaWaveformAnalyzer.Metadata)
            case awaitInFlight(Task<MediaWaveformAnalyzer.Metadata, Never>)
            case started(Task<MediaWaveformAnalyzer.Metadata, Never>, generation: Int)
        }

        let lookup: Lookup = lock.withLock {
            if let value = cached[key] {
                markRecentlyUsed(key)
                return .cached(value)
            }
            if let existing = inFlight[key] {
                return .awaitInFlight(existing)
            }
            let started = Task.detached(priority: .utility) { [analyzer] in
                analyzer(payload, mediaType)
            }
            inFlight[key] = started
            return .started(started, generation: generation)
        }

        switch lookup {
        case .cached(let value):
            return value
        case .awaitInFlight(let existing):
            return await existing.value
        case .started(let started, let gen):
            task = started
            taskGeneration = gen
        }

        let value = await task.value

        lock.withLock {
            if generation == taskGeneration {
                inFlight[key] = nil
                cached[key] = value
                markRecentlyUsed(key)
                trimIfNeeded()
            }
        }

        return value
    }

    func clear() {
        let tasks: [Task<MediaWaveformAnalyzer.Metadata, Never>]
        lock.lock()
        generation += 1
        cached.removeAll()
        accessOrder.removeAll()
        tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    #if DEBUG
        var cachedEntryCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return cached.count
        }
    #endif

    private func markRecentlyUsed(_ key: String) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private func trimIfNeeded() {
        while cached.count > entryLimit, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            cached[oldest] = nil
        }
    }
}

nonisolated private enum MediaVideoMetadata {
    static func dim(from data: Data, mediaType: String) async -> String? {
        await TemporaryOutgoingMediaFile.withURL(
            data: data,
            fileExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType),
            fallback: nil as String?
        ) { url in
            let asset = AVURLAsset(url: url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    return nil
                }
                async let naturalSize = track.load(.naturalSize)
                async let preferredTransform = track.load(.preferredTransform)
                let (size, transform) = try await (naturalSize, preferredTransform)
                let transformed = size.applying(transform)
                let width = max(1, Int(abs(transformed.width).rounded()))
                let height = max(1, Int(abs(transformed.height).rounded()))
                return "\(width)x\(height)"
            } catch {
                return nil
            }
        }
    }
}

nonisolated enum TemporaryOutgoingMediaFile {
    static func withURL<T>(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL = { try OutgoingMediaMetadataTempStore.directoryURL() },
        fallback: T,
        _ work: (URL) -> T
    ) -> T {
        guard
            let url = makeTempURL(
                data: data,
                fileExtension: fileExtension,
                directoryResolver: directoryResolver
            )
        else {
            return fallback
        }
        defer { OutgoingMediaMetadataTempStore.remove(at: url) }
        return work(url)
    }

    static func withURL<T>(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL = { try OutgoingMediaMetadataTempStore.directoryURL() },
        fallback: T,
        _ work: (URL) async -> T
    ) async -> T {
        guard
            let url = makeTempURL(
                data: data,
                fileExtension: fileExtension,
                directoryResolver: directoryResolver
            )
        else {
            return fallback
        }
        defer { OutgoingMediaMetadataTempStore.remove(at: url) }
        return await work(url)
    }

    private static func makeTempURL(
        data: Data,
        fileExtension: String,
        directoryResolver: () throws -> URL
    ) -> URL? {
        guard let directory = try? directoryResolver() else {
            return nil
        }
        return try? OutgoingMediaMetadataTempStore.materialize(
            data: data,
            fileExtension: fileExtension,
            directory: directory
        )
    }
}

nonisolated enum MessagePresentation: Hashable {
    case chat
    case agentActivity
    case agentOperation
    case groupSystem
    /// A kind-1068 poll. A row carrying MDK's projected tally (`MessageItem.poll`) renders as a
    /// votable poll card; a malformed one has no tally and names the question in a notice
    /// instead of passing it off as a message.
    case poll
    case unsupported

    var isChatBubble: Bool {
        self == .chat
    }

    var systemImage: String {
        switch self {
        case .chat:
            return "text.bubble"
        case .agentActivity:
            return "waveform.path"
        case .agentOperation:
            return "hammer"
        case .groupSystem:
            return "person.2"
        case .poll:
            return "chart.bar.xaxis"
        case .unsupported:
            return "questionmark.bubble"
        }
    }

    var debugLabel: String {
        switch self {
        case .chat:
            return "chat"
        case .agentActivity:
            return "agent-activity"
        case .agentOperation:
            return "agent-operation"
        case .groupSystem:
            return "group-system"
        case .poll:
            return "poll"
        case .unsupported:
            return "unsupported"
        }
    }
}

/// Durable provenance for a projected deletion tombstone. Keeping this app-owned avoids
/// leaking generated FFI types into SwiftUI while still distinguishing moderation from an
/// author's own deletion.
nonisolated enum MessageDeletionSource: Hashable, Sendable {
    case unknown
    case author
    case admin
}

nonisolated struct MessageItem: Identifiable, Hashable {
    let id: String
    let groupIdHex: String
    let sourceMessageIdHex: String?
    /// MDK proved delivery of an own send that failed with no relay acceptance on record: a peer
    /// reacted to it. Such a row keeps a nil `sourceMessageIdHex`, so it must read as delivered.
    let recipientConfirmed: Bool
    /// Where the row came from when it arrived in chat history another of this account's devices
    /// (or a backup) sent, rather than live. MDK stores such rows with no source event id, so an own
    /// message among them would otherwise read as a send that never left: the device that sent it
    /// delivered it.
    let importSource: MessageImportSource?
    nonisolated var isImportedHistory: Bool { importSource != nil }
    /// Authenticated MLS epoch and pinned retention decision for this exact message.
    let sourceEpoch: UInt64?
    let retentionSeconds: UInt64?
    let retentionExpiresAt: UInt64?
    let replyTargetIdHex: String?
    let senderAccountIdHex: String
    /// The viewer's private nickname for the sender when one is set, else the resolved
    /// published name. `var` so a nickname write can relabel rows already materialized in a
    /// timeline window — see `applyingSenderNickname(_:)`.
    var senderName: String
    /// The published sender name `senderName` overrides; nil when no nickname applies. Carried on
    /// the row so clearing a nickname restores the real name without consulting a profile cache.
    var publishedSenderName: String?
    let senderPictureURL: String?
    let senderImagePayload: DownloadedMediaPayload?
    let body: String
    /// Canonical plaintext used when editing or forwarding. For edited messages, `body` is the
    /// roster-resolved display text while this retains stable npub mention tokens.
    let wireBody: String
    /// Pre-rendered Markdown display model for the message body. The Marmot core supplies
    /// parsed tokens; `MessageItem` converts them once so SwiftUI body/layout passes do not
    /// rebuild attributed strings or enumerated block arrays while scrolling.
    /// `var` for the same reason `senderName` is: the label a mention resolves to can change under
    /// a materialized row (the viewer sets or clears a private nickname), and rewriting the runs
    /// that name that person is far cheaper than re-projecting the window — see
    /// `applyingMentionLabel(bech32:name:)`.
    var contentMarkdown: MarkdownDisplayDocument?
    var mentionNames: MarkdownMentionNames
    let trimmedBody: String
    let sentAt: Date
    let timelineAt: UInt64
    let timelineKind: UInt64
    let isDeleted: Bool
    let deletionSource: MessageDeletionSource
    let hasReports: Bool
    let invalidationStatus: String?
    let isEdited: Bool
    let editCount: UInt64
    let isOutgoing: Bool
    let reactions: [MessageReaction]
    /// Exact reaction total, which exceeds the sum of `reactions` when kinds were omitted.
    let reactionTotalCount: Int
    /// Emoji kinds the conversation window omitted from `reactions`.
    let omittedReactionKinds: Int

    /// Whether `unreactFromMessage`, which retracts every reaction the viewer holds on this
    /// message, may take more than one. True when several visible kinds are the viewer's, and
    /// whenever kinds were omitted: the window fills its slots by popularity, so one of the
    /// viewer's own kinds can sit among the omitted ones.
    var unreactMayRemoveSeveralReactions: Bool {
        omittedReactionKinds > 0 || reactions.lazy.filter(\.isOwn).count > 1
    }
    var replyContext: MessageReplyContext?
    let mediaAttachments: [MessageMediaAttachment]
    /// The Sonar sticker this kind-9 carries, drawn on its own above any caption. Not an
    /// attachment and not a custom emoji: it names an image in a public pack.
    let sticker: StickerKey?
    /// The message's NIP-30 `emoji` tags, kept so an edit can re-resolve them against new text.
    let customEmojiTags: [CustomEmojiTag]
    /// Shortcode → the attachment the text draws inline in its place. See `CustomEmojiTag`.
    let customEmoji: [String: MessageMediaAttachment]
    /// `mediaAttachments` less the ones drawn inline as custom emoji: what the media grid, the
    /// file rows and the download action show.
    let contentMediaAttachments: [MessageMediaAttachment]
    let visualMediaAttachments: [MessageMediaAttachment]
    let nonvisualMediaAttachments: [MessageMediaAttachment]
    let hasBubbleContent: Bool
    let presentation: MessagePresentation
    /// MDK's tally for a `.poll` row; nil for every other presentation and for a malformed poll.
    let poll: MessagePoll?
    /// The event behind an `.unsupported` row, which the transcript draws as a card; nil for every
    /// other presentation and for a deleted row.
    let unsupportedEvent: UnsupportedEvent?
    /// The kind-1210 `system_type` (`member_added`, `admin_removed`, …); nil for every other kind.
    let groupSystemType: String?
    /// The agent item this row carries, or the agent's words it is (marmot-agents); nil for any
    /// other row. Set after the memberwise init by the record mapping.
    var agent: MessageAgentContext?
    let timeLabel: String
    let statusLabel: String?
    let metadataLabel: String

    var hasFiniteRetentionExpiry: Bool {
        (retentionSeconds ?? 0) > 0 && (retentionExpiresAt ?? 0) > 0
    }

    nonisolated func retentionExpirationLabel(locale: Locale = AppLanguage.currentLocale) -> String? {
        guard hasFiniteRetentionExpiry, let retentionExpiresAt else { return nil }
        let style = Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale)
        let expiration = Date(timeIntervalSince1970: TimeInterval(retentionExpiresAt)).formatted(style)
        return String(format: L10n.string("Disappearing messages: %@", locale: locale), expiration)
    }

    /// Whether the bubble should render the parsed Markdown AST instead of plain text.
    var rendersMarkdown: Bool { contentMarkdown != nil }

    /// Group-system changes MarmotKit promotes to chat activity. Mirrors MDK's
    /// `CHAT_LIST_GROUP_ACTIVITY_TYPES`; other system rows (renames, timer changes) are not.
    nonisolated static let readActivityGroupSystemTypes: Set<String> = [
        "member_added", "member_removed", "member_left", "admin_added", "admin_removed",
    ]

    /// Whether MarmotKit counts this row toward a chat's unread state, and so accepts it as a
    /// read-marker target. Chat messages (thread messages included, since MarmotKit 0.19.0) and
    /// polls always count; membership and admin changes count only in a chat MarmotKit classifies
    /// as a group (`ChatItem.isAuthoritativeGroup`). A read marker parked on the newest chat
    /// message leaves any member change after it unread, which is why the marker must consider
    /// these rows too.
    nonisolated static func countsAsReadActivity(
        presentation: MessagePresentation,
        groupSystemType: String?,
        inAuthoritativeGroup isAuthoritativeGroup: Bool
    ) -> Bool {
        switch presentation {
        case .chat, .poll:
            return true
        case .groupSystem:
            return isAuthoritativeGroup && groupSystemType.map(Self.readActivityGroupSystemTypes.contains) == true
        case .agentActivity, .agentOperation, .unsupported:
            return false
        }
    }

    nonisolated func countsAsReadActivity(inAuthoritativeGroup isAuthoritativeGroup: Bool) -> Bool {
        Self.countsAsReadActivity(
            presentation: presentation,
            groupSystemType: groupSystemType,
            inAuthoritativeGroup: isAuthoritativeGroup
        )
    }
    nonisolated func applyingSenderNickname(_ nickname: String?) -> MessageItem? {
        let published = publishedSenderName ?? senderName
        var copy = self
        if let nickname {
            copy.senderName = nickname
            copy.publishedSenderName = nickname == published ? nil : published
        } else {
            copy.senderName = published
            copy.publishedSenderName = nil
        }
        return copy == self ? nil : copy
    }

    /// Relabels this row's mentions of one person — `bech32` is the npub the mention travels as,
    /// `name` the label it should now read as (nil restores the truncated-bech32 fallback).
    ///
    /// Returns nil when this row does not mention them, so a rename touches only the bubbles that
    /// actually name the renamed person instead of re-rendering the window. The rewrite works off
    /// the `nostr:` link the projection put on every mention run, so it also upgrades a mention
    /// that was rendered before the roster was known and is still showing truncated bech32.
    nonisolated func applyingMentionLabel(bech32: String, name: String?) -> MessageItem? {
        guard let relabeled = contentMarkdown?.relabelingMention(bech32: bech32, name: name) else { return nil }
        var copy = self
        copy.contentMarkdown = relabeled
        // Kept in step with the rendered runs: `mentionNames` is what equality compares, and it is
        // what the next projection of this window will be built from.
        copy.mentionNames[bech32] = name
        return copy
    }

    /// Relabels the sender of the message this row quotes. A quote stores a resolved name rather
    /// than an account id, so the timeline store resolves the quoted row and hands over its
    /// post-relabel `senderName`. Returns nil when nothing changes.
    nonisolated func applyingReplyContextSenderName(_ senderName: String) -> MessageItem? {
        guard var context = replyContext, context.senderName != senderName else { return nil }
        context.senderName = senderName
        var copy = self
        copy.replyContext = context
        return copy
    }

    /// A single rendered emoji, including multi-scalar flags, skin tones, keycaps, and
    /// joined families. Used by the chat row to opt into the large, bubble-free treatment.
    var singleEmoji: String? { EmojiPresentation.singleEmoji(in: trimmedBody) }

    /// The GIF this row carries when its text is a GIPHY envelope (see `RemoteGiphyMedia`). A row
    /// with attachments or a deleted row renders its text as usual, as on the other clients.
    var remoteGiphyMedia: RemoteGiphyMedia? {
        guard !isDeleted, contentMediaAttachments.isEmpty, presentation.isChatBubble else { return nil }
        return RemoteGiphyMedia.parse(wireText: trimmedBody)
    }

    /// The sender's avatar URL, passed through the remote-image policy for incoming-bubble avatars.
    var senderSanitizedPictureURL: URL? { RemoteImageURLPolicy.sanitizedURL(from: senderPictureURL) }

    /// Plain text and a single Markdown paragraph reserve the metadata slot at the
    /// end of the final text line (under the bottom-trailing overlay). Structured
    /// Markdown reserves a separate row so its block semantics remain intact.
    var supportsInlineMetadata: Bool {
        contentMarkdown == nil || contentMarkdown?.inlineParagraph != nil
    }

    /// Body text shown when the bubble uses the plain `Text` fallback instead of the
    /// pre-rendered Markdown AST. Strips bidi embedding/override/isolate controls while
    /// preserving unrelated format characters such as ZWJ/ZWNJ.
    var rawBubbleDisplayBody: String {
        PeerDisplayText.strippingBidiControls(body)
    }

    /// The footer's time. Time only on every day: the day header above the row names the day, and
    /// `timestampHelp` gives the full date on hover. `now` stays so callers keep one signature
    /// with the delivery state, which is time-sensitive.
    nonisolated func timeLabel(
        at now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        DisplayText.messageTime(for: sentAt, locale: locale)
    }

    /// Hover help for the footer's time: the full date and time, then when the message disappears.
    nonisolated func timestampHelp(locale: Locale = AppLanguage.currentLocale) -> String {
        let dateTime = DisplayText.messageDateTime(for: sentAt, locale: locale)
        guard let retention = retentionExpirationLabel(locale: locale) else { return dateTime }
        return "\(dateTime)\n\(retention)"
    }

    /// Spoken counterpart of the delivery marker, so VoiceOver says "Sending" while the icon is a
    /// clock instead of announcing a failure the send has not had yet.
    nonisolated func statusLabel(for indicator: MessageDeliveryIndicator) -> String? {
        switch indicator {
        case .none:
            return nil
        case .sending:
            return L10n.string("Sending")
        case .delivered:
            return L10n.string("Sent")
        case .warning:
            return L10n.string("May not have reached everyone")
        case .failed:
            // One wording for an own send that did not go out, however the core reports it — the
            // sidebar says the same, and "group" would be wrong inside a DM.
            return L10n.string("Not delivered")
        }
    }

    /// Rebuilds the rendered metadata while preserving the message's edited suffix and re-reading
    /// the delivery state, which is time-sensitive while a send is still in flight.
    nonisolated func metadataLabel(
        at now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        metadataLabel(at: now, indicator: deliveryIndicator(at: now), locale: locale)
    }

    /// Variant for the bubble, which resolves the marker on its own schedule: the timestamp is
    /// only re-derived on calendar-day changes, while the delivery marker flips on a much shorter
    /// timer, so the two cannot share one reference date.
    nonisolated func metadataLabel(
        at now: Date,
        indicator: MessageDeliveryIndicator,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        var parts = [timeLabel(at: now, locale: locale)]
        if isEdited {
            parts.append(L10n.string("Edited"))
        }
        if hasReports {
            parts.append(L10n.string("Report submitted"))
        }
        if let retention = retentionExpirationLabel(locale: locale) {
            parts.append(retention)
        }
        if let statusLabel = statusLabel(for: indicator) {
            parts.append(statusLabel)
        }
        return parts.joined(separator: "  ")
    }

    // `nonisolated` so the timeline record → view-model mapping (`MessageItem.timeline`)
    // can build items in the off-main window/projection closure (whitenoise-mac#285)
    // without inheriting the module's default main-actor isolation.
    nonisolated init(
        id: String,
        groupIdHex: String = "",
        sourceMessageIdHex: String? = nil,
        recipientConfirmed: Bool = false,
        importSource: MessageImportSource? = nil,
        sourceEpoch: UInt64? = nil,
        retentionSeconds: UInt64? = nil,
        retentionExpiresAt: UInt64? = nil,
        replyTargetIdHex: String? = nil,
        senderAccountIdHex: String? = nil,
        senderName: String,
        publishedSenderName: String? = nil,
        senderPictureURL: String? = nil,
        senderImagePayload: DownloadedMediaPayload? = nil,
        body: String,
        wireBody: String? = nil,
        contentMarkdown: MarkdownDocumentFfi? = nil,
        mentionNames: MarkdownMentionNames = [:],
        sentAt: Date,
        timelineAt: UInt64? = nil,
        timelineKind: UInt64 = 9,
        isDeleted: Bool = false,
        deletionSource: MessageDeletionSource = .unknown,
        hasReports: Bool = false,
        invalidationStatus: String? = nil,
        isEdited: Bool = false,
        editCount: UInt64 = 0,
        isOutgoing: Bool,
        reactions: [MessageReaction] = [],
        reactionTotalCount: Int? = nil,
        omittedReactionKinds: Int = 0,
        replyContext: MessageReplyContext? = nil,
        mediaAttachments: [MessageMediaAttachment] = [],
        sticker: StickerKey? = nil,
        customEmojiTags: [CustomEmojiTag] = [],
        presentation: MessagePresentation = .chat,
        poll: MessagePoll? = nil,
        unsupportedEvent: UnsupportedEvent? = nil,
        groupSystemType: String? = nil
    ) {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let customEmoji = CustomEmojiTag.resolve(customEmojiTags, attachments: mediaAttachments, text: body)
        let emojiAttachmentIds = Set(customEmoji.values.map(\.id))
        let contentMediaAttachments = mediaAttachments.filter { !emojiAttachmentIds.contains($0.id) }
        let partitionedAttachments = Self.partitionMediaAttachments(contentMediaAttachments)

        self.id = id
        self.groupIdHex = groupIdHex
        self.sourceMessageIdHex = Self.nonBlank(sourceMessageIdHex)
        self.recipientConfirmed = recipientConfirmed
        self.importSource = importSource
        self.sourceEpoch = sourceEpoch
        self.retentionSeconds = retentionSeconds
        self.retentionExpiresAt = retentionExpiresAt
        self.replyTargetIdHex = Self.nonBlank(replyTargetIdHex)
        self.senderAccountIdHex = senderAccountIdHex ?? senderName
        self.senderName = senderName
        self.publishedSenderName = publishedSenderName
        self.senderPictureURL = senderPictureURL
        self.senderImagePayload = senderImagePayload
        self.body = body
        self.wireBody = wireBody ?? body
        // Built here — once, off-main — rather than during a body pass, so a layout pass never
        // rewrites it (whitenoise-mac#205). It no longer needs to know which bubble it will land
        // in: a mention takes the mentioned person's accent, which reads on either one.
        self.contentMarkdown = contentMarkdown.map {
            MarkdownDisplayDocument(document: $0, mentionNames: mentionNames)
        }
        self.mentionNames = mentionNames
        self.trimmedBody = trimmedBody
        self.sentAt = sentAt
        // `timelineAt` is normally supplied by the core mapping; the fallback derives it from
        // `sentAt`. A pre-epoch, non-finite, or oversized `sentAt` would trap the `UInt64(_:)`
        // conversion, so clamp the floored timestamp into the representable range first.
        let fallbackTimeline = sentAt.timeIntervalSince1970
        let resolvedTimelineAt: UInt64
        if let timelineAt = timelineAt {
            resolvedTimelineAt = timelineAt
        } else if fallbackTimeline.isFinite {
            let flooredTimeline = fallbackTimeline.rounded(.down)
            if flooredTimeline <= 0 {
                resolvedTimelineAt = 0
            } else if flooredTimeline >= Double(UInt64.max) {
                resolvedTimelineAt = UInt64.max
            } else {
                resolvedTimelineAt = UInt64(flooredTimeline)
            }
        } else {
            resolvedTimelineAt = 0
        }
        self.timelineAt = resolvedTimelineAt
        self.timelineKind = timelineKind
        self.isDeleted = isDeleted
        self.deletionSource = deletionSource
        self.hasReports = hasReports
        self.invalidationStatus = invalidationStatus
        self.isEdited = isEdited
        self.editCount = editCount
        self.isOutgoing = isOutgoing
        self.reactions = reactions
        self.reactionTotalCount = reactionTotalCount ?? reactions.reduce(0) { $0 + $1.count }
        self.omittedReactionKinds = omittedReactionKinds
        self.replyContext = replyContext
        self.mediaAttachments = mediaAttachments
        self.sticker = sticker
        self.customEmojiTags = customEmojiTags
        self.customEmoji = customEmoji
        self.contentMediaAttachments = contentMediaAttachments
        self.visualMediaAttachments = partitionedAttachments.visual
        self.nonvisualMediaAttachments = partitionedAttachments.nonvisual
        self.hasBubbleContent = replyContext != nil || !trimmedBody.isEmpty
        self.presentation = presentation
        self.poll = presentation == .poll ? poll : nil
        self.unsupportedEvent = presentation == .unsupported ? unsupportedEvent : nil
        self.groupSystemType = groupSystemType
        let timeLabel = DisplayText.messageTime(for: sentAt)
        self.timeLabel = timeLabel
        let statusLabel: String?
        if presentation.isChatBubble {
            if Self.isLocalPublishFailure(isOutgoing: isOutgoing, invalidationStatus: invalidationStatus) {
                statusLabel = L10n.string("Not delivered")
            } else if invalidationStatus != nil {
                statusLabel = L10n.string("May not have reached everyone")
            } else if isOutgoing && Self.nonBlank(sourceMessageIdHex) == nil && !recipientConfirmed
                && importSource == nil
            {
                statusLabel = L10n.string("Not delivered")
            } else {
                statusLabel = isOutgoing ? L10n.string("Sent") : nil
            }
        } else {
            statusLabel = nil
        }
        self.statusLabel = statusLabel
        var metadataParts = [timeLabel]
        if isEdited {
            metadataParts.append(L10n.string("Edited"))
        }
        if hasReports {
            metadataParts.append(L10n.string("Report submitted"))
        }
        if let statusLabel {
            metadataParts.append(statusLabel)
        }
        self.metadataLabel = metadataParts.joined(separator: "  ")
    }

    /// `contentTokens` is the core's Markdown parse of `editedPlaintext`; with it the edited bubble
    /// keeps rendering Markdown and mention links instead of collapsing to plain text.
    func applyingEdit(plaintext editedPlaintext: String, contentTokens: MarkdownDocumentFfi? = nil) -> MessageItem {
        let wireBody = MessageItem.displayText(
            presentation: presentation,
            plaintext: editedPlaintext,
            tags: [],
            deleted: isDeleted,
            hasMediaAttachments: !mediaAttachments.isEmpty
        )
        let body = MentionDisplayResolver.resolve(in: wireBody, mentionNames: mentionNames)
        return MessageItem(
            id: id,
            groupIdHex: groupIdHex,
            sourceMessageIdHex: sourceMessageIdHex,
            recipientConfirmed: recipientConfirmed,
            importSource: importSource,
            sourceEpoch: sourceEpoch,
            retentionSeconds: retentionSeconds,
            retentionExpiresAt: retentionExpiresAt,
            replyTargetIdHex: replyTargetIdHex,
            senderAccountIdHex: senderAccountIdHex,
            senderName: senderName,
            publishedSenderName: publishedSenderName,
            senderPictureURL: senderPictureURL,
            senderImagePayload: senderImagePayload,
            body: body,
            wireBody: wireBody,
            contentMarkdown: contentTokens.flatMap {
                MessageItem.renderableMarkdown(
                    document: $0,
                    displayedBody: wireBody,
                    deleted: isDeleted,
                    presentation: presentation
                )
            },
            mentionNames: mentionNames,
            sentAt: sentAt,
            timelineAt: timelineAt,
            timelineKind: timelineKind,
            isDeleted: isDeleted,
            hasReports: hasReports,
            invalidationStatus: invalidationStatus,
            isEdited: true,
            editCount: editCount,
            isOutgoing: isOutgoing,
            reactions: reactions,
            reactionTotalCount: reactionTotalCount,
            omittedReactionKinds: omittedReactionKinds,
            replyContext: replyContext,
            mediaAttachments: mediaAttachments,
            sticker: sticker,
            customEmojiTags: customEmojiTags,
            presentation: presentation,
            poll: poll,
            unsupportedEvent: unsupportedEvent
        )
    }

    nonisolated private static func partitionMediaAttachments(_ attachments: [MessageMediaAttachment]) -> (
        visual: [MessageMediaAttachment], nonvisual: [MessageMediaAttachment]
    ) {
        var visual: [MessageMediaAttachment] = []
        var nonvisual: [MessageMediaAttachment] = []

        for attachment in attachments {
            switch attachment.kind {
            case .image, .video:
                visual.append(attachment)
            case .audio, .file:
                nonvisual.append(attachment)
            }
        }

        return (visual, nonvisual)
    }

    var debugTitle: String {
        "kind \(timelineKind) - \(presentation.debugLabel)"
    }

    var debugDetail: String {
        var parts = ["\(DisplayText.short(id, head: 10, tail: 8)) - \(timelineAt)"]
        if let sourceMessageIdHex {
            parts.append("source \(DisplayText.short(sourceMessageIdHex, head: 10, tail: 8))")
        }
        if let replyTargetIdHex {
            parts.append("reply \(DisplayText.short(replyTargetIdHex, head: 10, tail: 8))")
        }
        return parts.joined(separator: " - ")
    }

    private var hasCopyableBody: Bool {
        !trimmedBody.isEmpty
    }

    var replyPreviewText: String {
        if let label = RemoteGiphyMedia.envelopePreviewText(for: trimmedBody) {
            return label
        }
        if !trimmedBody.isEmpty {
            return trimmedBody
        }
        return MessageMediaAttachment.previewText(for: mediaAttachments)
    }

    private nonisolated static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the row carries real content the user can act on.
    ///
    /// Invalidated rows count. Convergence retired them, but they are still drawn with their own
    /// content and their own failure marker, so to the reader they are a failed message like any
    /// other — and a failed message the app refuses to retry, forward, edit, copy or delete is a
    /// bubble the user is simply stuck with. Only a deleted row, whose body is a placeholder rather
    /// than anything the user wrote, is excluded.
    private var isActionableContent: Bool {
        !isDeleted
    }

    private var isActionableChatBubble: Bool {
        presentation.isChatBubble && isActionableContent
    }

    var supportsChatActions: Bool {
        isActionableChatBubble
    }

    var canReport: Bool {
        isActionableChatBubble && !isOutgoing && !hasReports
    }

    /// The core commits outgoing messages locally before publishing them. A missing source
    /// event id therefore means this bubble has not reached the relays yet.
    var isPendingDelivery: Bool {
        presentation.isChatBubble
            && isOutgoing
            && !isDeleted
            && invalidationStatus == nil
            && sourceMessageIdHex == nil
            && !recipientConfirmed
            && !isImportedHistory
    }

    /// Whether this row may be re-driven to the relays at `now`.
    ///
    /// Keyed on the marker the bubble is actually wearing, so retry appears exactly when the row
    /// starts reading as an error and never before. That is time-sensitive on purpose: a send still
    /// inside `pendingDeliveryGrace` reads as "Sending", and offering to retry something the app is
    /// telling the user is still going out invites a second click on a first attempt that has not
    /// finished.
    ///
    /// A `local_publish_failed` row qualifies too, because it wears the same marker. The retry is
    /// `retryGroupConvergence`, which only releases sends the core still holds as *pending*; it
    /// does not revive a `local_publish_failed` retraction. In mdk only a fresh send intent or a
    /// relay later accepting the row clears that (`clear_local_publish_failure`), and the binding
    /// has no resend-by-id call yet — so for those rows Retry is offered but cannot succeed today.
    /// Convergence-invalidated rows wear `.warning` and offer no retry: the message did go out,
    /// and no retry the core offers can bring back a retired message.
    func canRetryDelivery(at now: Date) -> Bool {
        guard presentation.isChatBubble, isOutgoing, !isDeleted else { return false }
        return deliveryIndicator(at: now) == .failed
    }

    /// An own send nobody has received: its marker reads failed (an in-flight retry included, which
    /// the workspace folds back to "Sending"). Such a row offers only what still works on it —
    /// Retry where the core can re-drive it, Copy Text, and Delete or Remove — and none of the
    /// actions that would answer a message the group never had (react, reply, edit, forward).
    func isUndeliveredSend(at now: Date) -> Bool {
        isOutgoing && deliveryIndicator(at: now) == .failed
    }

    /// Whether Retry is worth offering: a send the core still holds as pending. A
    /// `local_publish_failed` row wears the same marker, but `retryGroupConvergence` cannot revive
    /// it (see `canRetryDelivery`), so it gets no Retry control rather than one that cannot work.
    func offersDeliveryRetry(at now: Date) -> Bool {
        canRetryDelivery(at: now) && !isLocalPublishFailure
    }

    /// The core's own verdict that this send never left the device — the one invalidation that is
    /// a real send failure rather than convergence retiring a message some members may still have.
    nonisolated var isLocalPublishFailure: Bool {
        Self.isLocalPublishFailure(isOutgoing: isOutgoing, invalidationStatus: invalidationStatus)
    }

    /// The same predicate for `init`, which has to decide its status label before `self` exists.
    nonisolated static func isLocalPublishFailure(isOutgoing: Bool, invalidationStatus: String?) -> Bool {
        isOutgoing && invalidationStatus == localPublishFailedStatus
    }

    nonisolated static let localPublishFailedStatus = "local_publish_failed"

    /// How long an own send may stay unconfirmed before its bubble stops reading as "Sending" and
    /// starts reading as an error. Publishing is a relay round-trip whose payload the composer has
    /// already uploaded, so this only has to outlast a slow network — not a transfer.
    static let pendingDeliveryGrace: TimeInterval = 15

    /// What the bubble's delivery footer should show at `now`.
    ///
    /// `.none` for the rows that never carried a marker (incoming, uninvalidated). Invalidation is
    /// terminal, so it resolves immediately rather than waiting out the grace window: red only for
    /// an own send the core says never published, yellow for anything convergence retired later.
    func deliveryIndicator(at now: Date) -> MessageDeliveryIndicator {
        guard presentation.isChatBubble else { return .none }
        if isLocalPublishFailure { return .failed }
        if invalidationStatus != nil { return .warning }
        guard isOutgoing else { return .none }
        guard isPendingDelivery else { return .delivered }
        return pendingDeliveryGraceRemaining(at: now) == nil ? .failed : .sending
    }

    /// Time left before `deliveryIndicator(at:)` escalates this send to `.failed`, or nil once the
    /// window has passed (or never applied).
    ///
    /// Measured from `sentAt`, not from when the bubble appeared: a message left pending across a
    /// relaunch has already had its grace and should read as failed on sight rather than restart
    /// the countdown. `sentAt` is second-granular and can round slightly ahead of the wall clock,
    /// so the remainder is clamped to the full window.
    func pendingDeliveryGraceRemaining(at now: Date) -> TimeInterval? {
        guard isPendingDelivery else { return nil }
        let remaining = Self.pendingDeliveryGrace - now.timeIntervalSince(sentAt)
        guard remaining > 0 else { return nil }
        return min(remaining, Self.pendingDeliveryGrace)
    }

    /// The parts of a row that decide its delivery footer. Used as the identity of the view's
    /// grace-window timer so it restarts when delivery actually moves, not on every unrelated
    /// re-render (a new reaction, a resolved sender name).
    var deliverySignature: MessageDeliverySignature {
        MessageDeliverySignature(
            messageId: id,
            sentAt: sentAt,
            isPendingDelivery: isPendingDelivery,
            isInvalidated: invalidationStatus != nil,
            isOutgoing: isOutgoing
        )
    }

    var canCopyText: Bool {
        isActionableContent && hasCopyableBody
    }

    var canReact: Bool {
        isActionableChatBubble
    }

    var canReply: Bool {
        isActionableChatBubble
    }

    var canDelete: Bool {
        isActionableChatBubble && isOutgoing
    }

    /// Text, a captioned attachment and an attachment-only message all forward: the text goes out
    /// as text and every attachment through the destination's attachment send. Custom emoji drawn
    /// inline are not content attachments, so they never make an otherwise empty message forwardable.
    var canForward: Bool { canForward(at: .now) }

    func canForward(at now: Date) -> Bool {
        isActionableChatBubble && (hasCopyableBody || !contentMediaAttachments.isEmpty) && !isUndeliveredSend(at: now)
    }

    var canEdit: Bool {
        isActionableChatBubble && isOutgoing && hasCopyableBody && mediaAttachments.isEmpty
    }

    /// Whether the hover actions offer "download every attachment on this message". Own messages
    /// qualify too — the local copy of a sent photo is only in the app until it is downloaded.
    var canDownloadMediaAttachments: Bool {
        isActionableChatBubble && !contentMediaAttachments.isEmpty
    }

    /// One gesture, two jobs: a lone attachment downloads itself, several download together, and
    /// the hover tooltip and the context menu both have to say which before the click.
    var mediaDownloadActionTitle: String {
        Self.mediaDownloadActionTitle(forAttachmentCount: contentMediaAttachments.count)
    }

    /// The same wording for a gesture that targets a subset of the message: the image gallery's
    /// button saves the photo on screen, so it is a "Download" even on a message carrying five.
    static func mediaDownloadActionTitle(forAttachmentCount count: Int) -> String {
        count > 1
            ? L10n.string("Download attachments")
            : L10n.string("Download")
    }
}

/// Which delete scopes the local account may perform on one message. Derived from conversation
/// type, message ownership, and the local account's admin role in *this* conversation.
///
/// Delete-for-me hides the message locally and never publishes. Delete-for-everyone publishes a
/// group-wide tombstone (self-retraction, or an admin moderating another member's group message).
/// A direct message is never removable for everyone by anyone but its author — an admin role from
/// another group, or an admin flag on a DM's own two-member group, must never grant it, which the
/// `isGroup` guard below enforces structurally.
nonisolated struct MessageDeletionCapability: Equatable {
    let canDeleteForMe: Bool
    let canDeleteForEveryone: Bool

    static let none = MessageDeletionCapability(canDeleteForMe: false, canDeleteForEveryone: false)

    var canDelete: Bool { canDeleteForMe || canDeleteForEveryone }

    /// - Parameters:
    ///   - isActionable: a real, non-deleted message bubble the user can act on.
    ///   - isDirectConversation: a two-member direct message rather than a group.
    ///   - isOwnMessage: the local account authored the message.
    ///   - isSelfGroupAdmin: the local account is admin/owner of THIS group. Ignored for DMs.
    static func resolve(
        isActionable: Bool,
        isDirectConversation: Bool,
        isOwnMessage: Bool,
        isSelfGroupAdmin: Bool
    ) -> MessageDeletionCapability {
        guard isActionable else { return .none }
        let forEveryone = isOwnMessage || (!isDirectConversation && isSelfGroupAdmin)
        return MessageDeletionCapability(canDeleteForMe: true, canDeleteForEveryone: forEveryone)
    }
}

/// Immutable account/conversation scope captured when a deletion action is opened. Confirmation
/// and async mutation paths use this instead of consulting the workspace's mutable selection.
nonisolated struct MessageDeletionTarget: Hashable {
    let message: MessageItem
    let accountId: String
    let accountRef: String
    let groupIdHex: String
    let isDirectConversation: Bool
    let isSelfGroupAdmin: Bool
}

extension MessageItem {
    // Hand-written `Equatable`/`Hashable` so equality and hashing stay O(1) instead of
    // recursively walking `contentMarkdown`'s pre-rendered Markdown tree.
    //
    // `contentMarkdown` is a deterministic display projection of the message content
    // (the core's `contentTokens`), fully determined by the content-bearing fields
    // compared below — chiefly `body`, `mentionNames`, `isDeleted`, and `presentation`. Two items that
    // agree on those always carry the same AST, so excluding it from equality is sound
    // while avoiding an O(AST) traversal on every comparison. That traversal otherwise
    // ran for each row whenever SwiftUI diffed the transcript (and on any Set/Dictionary
    // use), adding up across a live-update burst. The remaining fields are the
    // independent inputs; rendered labels are compared too because they are cheap and
    // directly displayed by the row. The rest of the stored properties (`trimmedBody`, the
    // media partitions, `hasBubbleContent`) are pure functions of these, so comparing them
    // too would be redundant.
    nonisolated static func == (lhs: MessageItem, rhs: MessageItem) -> Bool {
        lhs.id == rhs.id
            && lhs.groupIdHex == rhs.groupIdHex
            && lhs.sourceMessageIdHex == rhs.sourceMessageIdHex
            && lhs.recipientConfirmed == rhs.recipientConfirmed
            && lhs.importSource == rhs.importSource
            && lhs.sticker == rhs.sticker
            && lhs.replyTargetIdHex == rhs.replyTargetIdHex
            && lhs.senderAccountIdHex == rhs.senderAccountIdHex
            && lhs.senderName == rhs.senderName
            && lhs.senderPictureURL == rhs.senderPictureURL
            && lhs.senderImagePayload == rhs.senderImagePayload
            && lhs.body == rhs.body
            && lhs.wireBody == rhs.wireBody
            && lhs.mentionNames == rhs.mentionNames
            && lhs.sentAt == rhs.sentAt
            && lhs.timelineAt == rhs.timelineAt
            && lhs.timelineKind == rhs.timelineKind
            && lhs.isDeleted == rhs.isDeleted
            && lhs.invalidationStatus == rhs.invalidationStatus
            && lhs.isEdited == rhs.isEdited
            && lhs.editCount == rhs.editCount
            && lhs.isOutgoing == rhs.isOutgoing
            && lhs.reactions == rhs.reactions
            && lhs.replyContext == rhs.replyContext
            && lhs.mediaAttachments == rhs.mediaAttachments
            && lhs.customEmojiTags == rhs.customEmojiTags
            && lhs.presentation == rhs.presentation
            && lhs.poll == rhs.poll
            && lhs.unsupportedEvent == rhs.unsupportedEvent
            && lhs.groupSystemType == rhs.groupSystemType
            && lhs.agent == rhs.agent
            && lhs.timeLabel == rhs.timeLabel
            && lhs.statusLabel == rhs.statusLabel
            && lhs.metadataLabel == rhs.metadataLabel
    }

    // Hashes a cheap, well-distributed subset of the equality fields. Hashing only a
    // subset is valid — equal values still hash equally — and keeps the message id (which
    // is unique per message) doing the bulk of the distribution work.
    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(replyTargetIdHex)
        hasher.combine(timelineAt)
        hasher.combine(isEdited)
    }
}

/// Where an imported chat-history row came from. The device is named by its roster slot so the
/// name shown follows renames (`DeviceLinkingViewModel.deviceName(slotIdHex:fallback:)`); `label` is
/// what MDK reported with the row, for when the slot is no longer listed.
nonisolated enum MessageImportSource: Hashable, Sendable {
    case device(slotIdHex: String, label: String)
    case backup
}

enum WorkspaceSelection: Equatable {
    case chat(String)
    case settings(SettingsPage)
}

enum SettingsPage: Equatable, Hashable, Identifiable {
    var id: Self { self }
    case overview
    case preferences
    case profile
    case identityKeys
    /// The account's linked devices, link requests and unrecognized sign-ins. Listed in the drawer
    /// only when the runtime reports `deviceGroupsEnabled`.
    case devices
    case relays
    case keyPackages
    case appearance
    case privacySecurity
    case blockedUsers
    case notifications
    case storage
    /// Retained attachments, largest first, and bulk removal. A destination of Storage rather than
    /// a drawer row of its own, reached from the Storage page.
    case manageStorage
    case agents
    case support
    case donate
    case developerMode
    case quarantinedGroups
    /// Sign out and wipe the active profile off this Mac, reached from the drawer's destructive
    /// card beside Sign Out rather than from either page group — the `whitenoise-ios` hub's shape.
    case deleteProfile

    /// The drawer's cards, ported from `wn-ios-prototype`'s hub: a group of destinations per
    /// question the reader is asking. One flat column of ten rows gave no signal that Relays and
    /// Appearance are answers to different questions.
    ///
    /// The split follows the order that was already here rather than reordering to match the
    /// prototype row for row — the order encodes its own decision (see `sidebarPages`), and it
    /// falls into these two groups without being disturbed:
    ///
    /// - who you are and how you reach the network,
    /// - and everything that is about the app rather than about your account.
    ///
    /// Donate belongs to that second card for the same reason `wn-ios-prototype`'s hub keeps it
    /// on the support card beside Developer Tools: it is a page about the project, not a setting
    /// that changes anything for the account signed in. It follows Preferences rather than
    /// leading, because nobody opens settings to donate.
    ///
    /// `.keyPackages` is deliberately absent from both: it is a destination *of* Developer mode
    /// rather than a peer of Profile and Relays, which is where `wn-ios-prototype` puts it — an
    /// isolated row inside Developer Tools, revealed only once the master toggle is on. See
    /// `drawerPage`.
    static let sidebarGroups: [[SettingsPage]] = [
        [
            .profile,
            .identityKeys,
            .devices,
            .notifications,
            .appearance,
            .privacySecurity,
            .storage,
            .relays,
            .agents,
        ],
        [
            .preferences,
            .support,
            .donate,
            .developerMode,
        ],
    ]

    /// Every drawer destination in order, derived from the cards so the two cannot disagree.
    ///
    /// Preferences sits next to Appearance rather than at the top: both are day-to-day
    /// choices about how the app treats you, and neither is what someone opens settings for.
    /// Leading with the startup toggles made a rarely-touched page read as the main one.
    static let sidebarPages: [SettingsPage] = sidebarGroups.flatMap { $0 }

    /// The drawer row this page is represented by.
    ///
    /// Every page is its own row except Key Packages, which has none: it is reached from the
    /// Developer mode page, so Developer mode is the row that stays lit while it is open.
    /// Without this the drawer shows no selection at all on that page, which reads as though
    /// settings had been left behind.
    var drawerPage: SettingsPage {
        switch self {
        case .keyPackages, .quarantinedGroups:
            .developerMode
        case .blockedUsers:
            .privacySecurity
        case .manageStorage:
            .storage
        default:
            self
        }
    }

    /// Where a reader on this page lands when the active identity changes under them.
    ///
    /// Every page is re-answered for the new identity except Delete Profile: it is about one
    /// particular profile, and leaving it open after a switch — or after the deletion itself
    /// handed the app another identity — would put the next profile's deletion one confirmation
    /// away from someone who never asked for it. iOS pops the page for the same reason.
    var pageAfterActiveAccountChange: SettingsPage {
        switch self {
        case .deleteProfile:
            .overview
        default:
            self
        }
    }

    /// Localized against an explicit locale rather than the stored language preference, so
    /// the settings sidebar can localize with the `\.locale` environment value and be
    /// re-rendered on a language switch instead of showing the previous language until the
    /// row is rebuilt (see `L10n.string(_:locale:)`).
    func title(in locale: Locale) -> String {
        L10n.string(titleKey, locale: locale)
    }

    private var titleKey: String {
        switch self {
        case .overview:
            "Settings"
        case .preferences:
            "Preferences"
        case .profile:
            "Profile"
        case .identityKeys:
            "Profile Keys"
        case .devices:
            "Devices"
        case .relays:
            "Relays"
        case .keyPackages:
            "Key Packages"
        case .appearance:
            "Appearance"
        case .privacySecurity:
            "Privacy & Security"
        case .blockedUsers:
            "Blocked Users"
        case .notifications:
            "Notifications"
        case .storage:
            "Data Usage"
        case .manageStorage:
            "Manage Storage"
        case .agents:
            "AI Agents"
        case .support:
            "Support"
        case .donate:
            "Donate"
        case .developerMode:
            "Developer Tools"
        case .quarantinedGroups:
            "Quarantined Groups"
        case .deleteProfile:
            "Delete Profile"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            "gearshape"
        case .preferences:
            "slider.horizontal.3"
        case .profile:
            "person.crop.circle"
        case .identityKeys:
            "key"
        case .devices:
            "laptopcomputer.and.iphone"
        case .relays:
            "antenna.radiowaves.left.and.right"
        case .keyPackages:
            "shippingbox"
        case .appearance:
            "circle.lefthalf.filled"
        case .privacySecurity:
            "hand.raised"
        case .blockedUsers:
            "person.crop.circle.badge.xmark"
        case .notifications:
            "bell"
        case .storage:
            "externaldrive"
        case .manageStorage:
            "internaldrive"
        case .agents:
            "sparkles"
        case .support:
            "questionmark.bubble"
        case .donate:
            // Outline, not `heart.fill`: the prototype's Donate destination uses the outline
            // symbol, and every other glyph in this drawer is an outline too.
            "heart"
        case .developerMode:
            "wrench.and.screwdriver"
        case .quarantinedGroups:
            "exclamationmark.shield"
        case .deleteProfile:
            "trash"
        }
    }

    var sidebarAccessibilityIdentifier: String {
        switch self {
        case .overview:
            "settings.sidebar.overview"
        case .preferences:
            "settings.sidebar.preferences"
        case .profile:
            "settings.sidebar.profile"
        case .identityKeys:
            "settings.sidebar.profile-keys"
        case .devices:
            "settings.sidebar.devices"
        case .relays:
            "settings.sidebar.relays"
        case .keyPackages:
            "settings.sidebar.key-packages"
        case .appearance:
            "settings.sidebar.appearance"
        case .privacySecurity:
            "settings.sidebar.privacy-security"
        case .blockedUsers:
            "settings.sidebar.blocked-users"
        case .notifications:
            "settings.sidebar.notifications"
        case .storage:
            "settings.sidebar.data-usage"
        case .manageStorage:
            "settings.sidebar.manage-storage"
        case .agents:
            "settings.sidebar.agents"
        case .support:
            "settings.sidebar.support"
        case .donate:
            "settings.sidebar.donate"
        case .developerMode:
            "settings.sidebar.developer-tools"
        case .quarantinedGroups:
            "settings.sidebar.quarantined-groups"
        case .deleteProfile:
            "settings.sidebar.delete-profile"
        }
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        label(in: AppLanguage.currentLocale)
    }

    func label(in locale: Locale) -> String {
        switch self {
        case .system:
            L10n.string("System", locale: locale)
        case .light:
            L10n.string("Light", locale: locale)
        case .dark:
            L10n.string("Dark", locale: locale)
        }
    }
}

enum LocalNotificationAuthorizationStatus: String, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral

    var canPostNotifications: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral:
            true
        case .notDetermined, .denied:
            false
        }
    }
}

struct NotificationSettingsSnapshot: Equatable {
    var localNotificationsEnabled: Bool
    /// Whether the account asks the White Noise push service for a generic
    /// wake-up. It carries no message content — see `NotificationPreviewMode`
    /// for what a delivered notification is allowed to say.
    var nativePushEnabled: Bool

    static let defaults = NotificationSettingsSnapshot(
        localNotificationsEnabled: false,
        nativePushEnabled: false
    )
}

/// Controls how much of an incoming message is revealed in a macOS local
/// notification. macOS renders notification content as banners, persists it in
/// Notification Center, and shows it on the lock screen, so for an E2EE
/// messenger the notification body is content that leaves the app's control.
/// This lets a user trade convenience for privacy, mirroring the conservative,
/// individually-toggleable defaults used elsewhere in Privacy & Security.
enum NotificationPreviewMode: String, CaseIterable, Identifiable {
    /// Show the sender/group name and the decrypted message text (legacy behavior).
    case full
    /// Show who the message is from (and the group name), but never the message text.
    case senderOnly
    /// Reveal nothing: generic "New message" with no sender, group, or content.
    case hidden

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full:
            L10n.string("Show message preview")
        case .senderOnly:
            L10n.string("Sender only")
        case .hidden:
            L10n.string("Hide all")
        }
    }

    var detail: String {
        switch self {
        case .full:
            L10n.string("Notifications show who sent the message and its contents.")
        case .senderOnly:
            L10n.string("Notifications show who sent the message but not its contents.")
        case .hidden:
            L10n.string("Notifications only say a new message arrived.")
        }
    }

    /// The notification this mode would actually post, written out. The choice's
    /// name says what is withheld; this says what is shown, which is the thing a
    /// reader is really deciding about.
    var example: String {
        switch self {
        case .full:
            L10n.string("Alice · Can you send the latest version?")
        case .senderOnly:
            L10n.string("Alice · New message")
        case .hidden:
            L10n.string("White Noise · New message")
        }
    }
}

struct DiagnosticsInfoItem: Identifiable, Equatable {
    let title: String
    let value: String

    var id: String { title }
}

struct ProfileDraft: Equatable {
    var name: String
    var displayName: String
    var about: String
    var picture: String {
        didSet {
            guard picture != oldValue else { return }
            sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: picture)
        }
    }
    private(set) var sanitizedPictureURL: URL?
    var banner: String
    var nip05: String
    var lud16: String

    init(
        name: String = "",
        displayName: String = "",
        about: String = "",
        picture: String = "",
        banner: String = "",
        nip05: String = "",
        lud16: String = ""
    ) {
        self.name = name
        self.displayName = displayName
        self.about = about
        self.picture = picture
        self.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: picture)
        self.banner = banner
        self.nip05 = nip05
        self.lud16 = lud16
    }
}

struct RelaySettingsSnapshot: Equatable {
    var nip65: [String]
    var inbox: [String]
    var defaultRelays: [String]
    var bootstrapRelays: [String]
    var publishedNip65: [String]
    var publishedInbox: [String]
    var missing: [String]
    var isComplete: Bool

    static let defaults = RelaySettingsSnapshot(
        nip65: RelayRole.profile.defaultRelays,
        inbox: RelayRole.inbox.defaultRelays,
        // The account's publish set mirrors its NIP-65 list, so a profile published before the
        // lists load (sign-up's first kind 0) reaches the same relays identity creation used.
        defaultRelays: RelayRole.profile.defaultRelays,
        bootstrapRelays: MarmotClient.seedRelays,
        publishedNip65: RelayRole.profile.defaultRelays,
        publishedInbox: RelayRole.inbox.defaultRelays,
        missing: [],
        isComplete: true
    )

    /// The relays declared for a role — the published list, or the defaults the core
    /// substitutes for a list it has never seen. See `publishedRelays(for:)` in
    /// `RelayConfiguration.swift` for the set that has actually reached the network.
    func relays(for role: RelayRole) -> [String] {
        switch role {
        case .profile: nip65
        case .inbox: inbox
        }
    }

    mutating func setRelays(_ relays: [String], for role: RelayRole) {
        switch role {
        case .profile:
            nip65 = relays
        case .inbox:
            inbox = relays
        }
    }

    var publishRelays: [String] {
        firstNonEmpty([defaultRelays, nip65, inbox])
    }

    var networkBootstrapRelays: [String] {
        firstNonEmpty([bootstrapRelays, defaultRelays, nip65, inbox])
    }

    private func firstNonEmpty(_ candidates: [[String]]) -> [String] {
        candidates
            .map(Self.normalizedRelayURLs)
            .first { !$0.isEmpty }
            ?? MarmotClient.seedRelays
    }

    nonisolated private static func normalizedRelayURLs(_ relays: [String]) -> [String] {
        var seen = Set<String>()
        return
            relays
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
    }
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

enum ChatListFilter: String, CaseIterable {
    case active
    case unread
    /// Invitations not yet accepted or declined. They never count as unread, so without this tab
    /// an invite that scrolled down the inbox had no list of its own to be found in.
    case invites
    case archived
    case left

    var title: String {
        switch self {
        case .active:
            return L10n.string("Chats")
        case .unread:
            return L10n.string("Unread")
        case .invites:
            return L10n.string("Invites")
        case .archived:
            return L10n.string("Archived")
        case .left:
            return L10n.string("Left chats")
        }
    }

    var systemImage: String {
        switch self {
        case .active:
            return "bubble.left.and.bubble.right"
        case .unread:
            return "circle.fill"
        case .invites:
            return "envelope"
        case .archived:
            return "archivebox"
        case .left:
            return "rectangle.portrait.and.arrow.right"
        }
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

nonisolated struct TimelineMessageDisplayItem: Identifiable {
    let message: MessageItem
    let dayLabel: String?

    var id: String { message.id }

    static func make(
        from messages: [MessageItem],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) -> [TimelineMessageDisplayItem] {
        var previousDate: Date?
        return messages.map { message in
            let beginsDay = previousDate.map { !calendar.isDate($0, inSameDayAs: message.sentAt) } ?? true
            previousDate = message.sentAt
            return TimelineMessageDisplayItem(
                message: message,
                dayLabel: beginsDay
                    ? DisplayText.timelineDayLabel(
                        for: message.sentAt,
                        now: now,
                        calendar: calendar,
                        locale: locale
                    )
                    : nil
            )
        }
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

extension ChatItem {
    static let samples: [ChatItem] = [
        ChatItem(
            id: "chat-design",
            title: "Marmot Design",
            subtitle: "8 members",
            preview: "The desktop shell can own layout while Rust owns identity and transport.",
            updatedAt: Date().addingTimeInterval(-820),
            avatarSeed: "chat-design",
            pictureURL: nil,
            unreadCount: 3
        ),
        ChatItem(
            id: "chat-nvk",
            title: "NVK",
            subtitle: "Direct message",
            preview: "Let's keep the left rail fast for account switching.",
            updatedAt: Date().addingTimeInterval(-7_600),
            avatarSeed: "chat-nvk",
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true
        ),
        ChatItem(
            id: "chat-relays",
            title: "Relay Ops",
            subtitle: "5 members",
            preview: "EU and US White Noise relays both caught up on the last run.",
            updatedAt: Date().addingTimeInterval(-90_000),
            avatarSeed: "chat-relays",
            pictureURL: nil,
            unreadCount: 1
        ),
    ]
}

extension MessageItem {
    static let samples: [String: [MessageItem]] = [
        "chat-design": [
            MessageItem(
                id: "m1",
                senderName: "NVK",
                body:
                    "We should keep accounts visible all the time. Switching identities is core, not a settings errand.",
                sentAt: Date().addingTimeInterval(-4_500),
                isOutgoing: false
            ),
            MessageItem(
                id: "m2",
                senderName: "Jeff",
                body: "Agree. Narrow account rail, wider chat drawer, detail area does the heavy lifting.",
                sentAt: Date().addingTimeInterval(-3_900),
                isOutgoing: true
            ),
            MessageItem(
                id: "m3",
                senderName: "Shaka",
                body: "I will wire the app frame around MarmotKit so real accounts and chats have a place to land.",
                sentAt: Date().addingTimeInterval(-800),
                isOutgoing: false
            ),
        ],
        "chat-nvk": [
            MessageItem(
                id: "m4",
                senderName: "NVK",
                body: "Desktop should feel denser than mobile without turning into a spreadsheet.",
                sentAt: Date().addingTimeInterval(-7_600),
                isOutgoing: false
            )
        ],
        "chat-relays": [
            MessageItem(
                id: "m5",
                senderName: "Relay Ops",
                body: "Seed relays now point at the EU and US White Noise relays for the initial Marmot runtime.",
                sentAt: Date().addingTimeInterval(-90_000),
                isOutgoing: false
            )
        ],
    ]
}

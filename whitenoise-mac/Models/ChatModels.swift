import Foundation
import MarmotKit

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
        L10n.string("You can keep reading the history, but new messages can’t be sent.")
    }
}

nonisolated struct ChatItem: Identifiable, Hashable {
    let id: String
    var title: String
    var publishedTitle: String?
    /// Whether the chat's own title only stands in for a name it doesn't have: "Unnamed group", a
    /// shortened key, its raw id. `publishedTitle` holds that title while a nickname covers it.
    private(set) var hasPlaceholderTitle: Bool
    let subtitle: String
    /// The chat's last message as the row draws it, or empty when the chat has none.
    ///
    /// Deliberately *not* pre-filled with a "No messages yet" placeholder: what an empty chat
    /// says depends on why it is empty — an unanswered invite explains itself here — and the
    /// answer is localized, so it is resolved at render time by `previewPlaceholder(locale:)`.
    ///
    /// `private(set)` so the only in-place writer is `relabelingPreviewSender` below, which
    /// recomposes the attribution prefix from `previewAttribution`, or a group-system line from
    /// `previewSystemEvent`.
    private(set) var preview: String
    /// Set when the last message carries attachments, so the row can mark the preview with a
    /// media glyph. Travels with `preview` — anything that carries one forward carries both.
    private(set) var previewAttachmentKind: ChatPreviewAttachmentKind?
    /// The parts `preview` was composed from, set only when the line is attributed to another
    /// account. Travels with `preview` for the same reason `previewAttachmentKind` does.
    let previewAttribution: ChatPreviewAttribution?
    /// The event `preview` was composed from, set only when the line is a group-system event.
    /// Travels with `preview` for the same reason `previewAttribution` does, and is rewritten
    /// alongside it by `relabelingPreviewSender`.
    private(set) var previewSystemEvent: ChatPreviewSystemEvent?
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
    private(set) var groupImagePayload: DownloadedMediaPayload?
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

    /// What the chat is called, or nil when nobody named it and `title` only stands in. A list may
    /// show the stand-in; a sentence must not, because there it reads as a name.
    var name: String? {
        hasPlaceholderTitle && publishedTitle == nil ? nil : PeerDisplayText.sanitize(title)
    }

    /// The person a direct chat is titled after, or nil for a group and while nothing names them.
    var rememberedDirectPeerTitle: String? { directPeerAccountIdHex == nil ? nil : name }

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

    /// A copy whose last-message line reflects `nickname` — the attribution prefix when that
    /// account sent it, or the wording of a group-system event that names them — or `self` when
    /// the line does not name that account.
    ///
    /// Recomposing the line beats re-projecting the row: a nickname write must not put chat-list
    /// enrichment (roster + profile FFI) back on a user gesture. Rows the nickname does not touch
    /// return unchanged so an unrelated contact's rename never churns the chat-list generation.
    nonisolated func relabelingPreviewSender(accountIdHex: String, nickname: String?) -> ChatItem {
        if let previewSystemEvent {
            guard
                let relabeled = previewSystemEvent.relabeling(contactAccountIdHex: accountIdHex, nickname: nickname),
                let text = relabeled.text
            else { return self }
            var copy = self
            copy.previewSystemEvent = relabeled
            copy.preview = text
            return copy
        }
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

    /// This chat drawing `payload` as its avatar — the open conversation header's retained MDK
    /// asset, for a chat whose row carried none. Copy-mutated so every other field survives.
    nonisolated func replacingGroupImagePayload(_ payload: DownloadedMediaPayload) -> ChatItem {
        var copy = self
        copy.groupImagePayload = payload
        return copy
    }

    /// A copy whose peer-derived presentation — title, the published name a nickname is
    /// overriding, and the avatar — reflects a profile that resolved after this row was built. A
    /// name or picture the profile doesn't have leaves the row's own in place.
    ///
    /// Mutates a copy rather than re-invoking the memberwise initializer. Listing the carried
    /// fields by hand reads as exhaustive but silently drops any field added to `ChatItem`
    /// later, and every one of them (unread counts, mute and membership state, the preview's
    /// attachment glyph) is row state a profile refresh has no business inventing.
    nonisolated func replacingPeerPresentation(
        displayName: String?,
        publishedDisplayName: String?,
        pictureURL: String?
    ) -> ChatItem {
        var copy = self
        if let displayName {
            copy.title = displayName
            // A private nickname makes `title` the nickname and `publishedTitle` the name the peer
            // actually publishes, so the published name has to be carried explicitly here.
            copy.publishedTitle = publishedDisplayName
            copy.hasPlaceholderTitle = false
        }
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
        hasPlaceholderTitle: Bool = false,
        subtitle: String,
        preview: String,
        previewAttachmentKind: ChatPreviewAttachmentKind? = nil,
        previewAttribution: ChatPreviewAttribution? = nil,
        previewSystemEvent: ChatPreviewSystemEvent? = nil,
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
        self.hasPlaceholderTitle = hasPlaceholderTitle
        self.subtitle = subtitle
        self.preview = preview
        self.previewAttachmentKind = previewAttachmentKind
        self.previewAttribution = previewAttribution
        self.previewSystemEvent = previewSystemEvent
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
        avatarPayload: DownloadedMediaPayload? = nil,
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
        let selectedName: String?
        let placeholder: String
        switch presented.presentation.title {
        case .literal(let text):
            selectedName = PeerDisplayText.sanitize(text)
            placeholder = DisplayText.short(presented.row.groupIdHex)
        case .unnamedGroup:
            selectedName = PeerDisplayText.sanitize(departedPeer?.displayName)
            placeholder =
                departedPeer.map { DisplayText.short($0.accountIdHex) } ?? L10n.string("Unnamed group")
        case .unavailableConversation:
            selectedName = nil
            placeholder = L10n.string("Conversation unavailable")
        }
        let selectedTitle = selectedName ?? placeholder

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
        let avatarPayload = showsNamedRowsPeerPicture ? nil : avatarPayload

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
            selectedAvatarPayload: avatarPayload,
            mentionNames: mentionNames,
            nicknames: nicknames
        )

        title = nickname ?? selectedTitle
        publishedTitle = nickname == nil ? nil : selectedTitle
        hasPlaceholderTitle = selectedName == nil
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
        // Only a real direct chat has a blocked *direct* peer. MDK hands a named two-member
        // conversation its one other member's id too, but a name makes it a group, so
        // `init(row:…)` dropped that peer: a group must not read "You blocked this user" or drop
        // out of the forward picker because one of its members is blocked. A departed peer of an
        // unnamed direct chat still counts, since it becomes this item's direct peer.
        self.isBlockedDirectPeer = isBlockedDirectPeer && directPeerAccountIdHex != nil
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

/// The parts a group-system preview was composed from, so a nickname change can reword the line
/// in place — "Alice made Bobby an admin" — the way `ChatPreviewAttribution` lets a sender prefix
/// be renamed. The wording itself is `MessageItem`'s, applied by `text`.
nonisolated struct ChatPreviewSystemEvent: Hashable, Sendable {
    let event: GroupSystemEventFfi
    let activeAccountIdHex: String?
    /// The published names for the event's actor and subject, keyed by the id as the event
    /// carries it: what each falls back to with no nickname on file, and what clearing one restores.
    let publishedNames: [String: String]
    /// The private labels the line currently applies, keyed the same way.
    var nicknames: [String: String]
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

enum ChatListFilter: String, CaseIterable {
    case active
    case unread
    /// Invitations not yet accepted or declined. They never count as unread, so without this tab
    /// an invite that scrolled down the inbox had no list of its own to be found in.
    case invites
    case archived
    case left

    var title: String { title(locale: AppLanguage.currentLocale) }

    func title(locale: Locale) -> String {
        switch self {
        case .active:
            return L10n.string("Chats", locale: locale)
        case .unread:
            return L10n.string("Unread", locale: locale)
        case .invites:
            return L10n.string("Invites", locale: locale)
        case .archived:
            return L10n.string("Archived", locale: locale)
        case .left:
            return L10n.string("Left Chats", locale: locale)
        }
    }

    var systemImage: String {
        switch self {
        case .active:
            return "bubble.left.and.bubble.right"
        case .unread:
            // An outline message glyph, as on iOS: a filled dot reads as a status mark.
            return "message.badge"
        case .invites:
            return "envelope"
        case .archived:
            return "archivebox"
        case .left:
            return "rectangle.portrait.and.arrow.right"
        }
    }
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

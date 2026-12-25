import Foundation
import MarmotKit

nonisolated struct ChatPeerProfile: Hashable, Sendable {
    let accountIdHex: String
    /// What they call themselves; nil when they published no name.
    let publishedName: String?
    /// The viewer's private name for them.
    let nickname: String?
    let pictureURL: String?
    let imagePayload: DownloadedMediaPayload?

    var displayName: String? { nickname ?? publishedName }

    init(
        accountIdHex: String,
        publishedName: String?,
        nickname: String? = nil,
        pictureURL: String?,
        imagePayload: DownloadedMediaPayload? = nil
    ) {
        self.accountIdHex = accountIdHex
        self.publishedName = publishedName
        self.nickname = nickname
        self.pictureURL = pictureURL
        self.imagePayload = imagePayload
    }
}

nonisolated struct GroupMemberItem: Identifiable, Hashable, Sendable {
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
    let reinitialized: Bool
    let successorStatus: ReInitSuccessorStatusFfi?
    let mlsState: AppGroupMlsStateFfi?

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
        disband: GroupDisbandState = .inactive,
        reinitialized: Bool = false,
        successorStatus: ReInitSuccessorStatusFfi? = nil,
        mlsState: AppGroupMlsStateFfi? = nil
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
        self.reinitialized = reinitialized
        self.successorStatus = successorStatus
        self.mlsState = mlsState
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
    var reinitSuccessorGroupIdHex: String? = nil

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

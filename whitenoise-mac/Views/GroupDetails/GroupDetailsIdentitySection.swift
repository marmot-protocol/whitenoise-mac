//
//  GroupDetailsIdentitySection.swift
//  whitenoise-mac
//
//  The top of group info: the hero, a direct chat's public key, and the quick-action row beneath.
//

import MarmotKit
import SwiftUI

/// The hero and the quick actions, through the header a person's profile page shares
/// (`ChatInfoIdentityHeader`), so a direct chat's person looks the same as their profile.
struct GroupDetailsIdentitySection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(\.officialAccounts) private var officialAccounts
    let chat: ChatItem
    let snapshot: GroupDetailsSnapshot
    let permissions: GroupDetailsPermissions
    let timerCapabilities: () -> ConversationCapabilitiesFfi?
    /// Opens Edit Group Info: the picture, name and description together.
    let onEditProfile: () -> Void
    /// A direct chat's peer: their public key for the copyable pill under the name, their published
    /// name while a nickname hides it, and whether Follow can be offered yet.
    var directPeer: DirectPeerIdentity? = nil

    struct DirectPeerIdentity {
        /// The npub; empty draws no pill.
        let publicKey: String
        /// Set only while a nickname stands in for the name they published.
        let publishedNameUnderNickname: String?
        /// The peer's account id once their follow state can be shown; nil draws no Follow circle.
        let followAccountIdHex: String?
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        ChatInfoIdentityHeader(
            title: snapshot.headerTitle(rememberedPeerName: chat.rememberedDirectPeerTitle),
            subtitle: subtitle,
            description: snapshot.description,
            onEditImage: permissions.canEditProfile ? onEditProfile : nil,
            // The person's key as the profile shows it: a copyable pill under the name.
            publicKey: directPeer?.publicKey ?? "",
            // A direct chat's person looks as their profile does, badge included.
            isOfficial: officialAccounts.isOfficialDirectChat(chat),
            isHeroDisabled: isGroupCommitInFlight
        ) {
            ProfileImageAvatarView(
                seed: chat.avatarSeed,
                initials: chat.title,
                sanitizedPictureURL: GroupDetailsHeaderAvatar.sanitizedURL(snapshot: snapshot, fallback: chat),
                localImagePayload: chat.groupImagePayload,
                asset: chat.avatarAsset,
                size: MessagesLayout.groupDetailsAvatarSize,
                isSelected: false
            )
        } actions: {
            GroupDetailsQuickActionsRow(
                chat: chat,
                groupIdHex: snapshot.groupIdHex,
                isArchived: snapshot.archived,
                disappearingMessageSecs: snapshot.disappearingMessageSecs,
                timerCapabilities: timerCapabilities,
                onEditProfile: permissions.canEditProfile ? onEditProfile : nil,
                followAccountIdHex: directPeer?.followAccountIdHex
            )
            // Under the row rather than in the Disappearing menu, so it is read before a preset that
            // applies at once is chosen, timer off included (#1370).
            if DisappearingMessagesNotice.isShown(
                canSetTimer: permissions.canEditGroup, currentSeconds: snapshot.disappearingMessageSecs)
            {
                DisappearingMessagesNotice(alignment: .center)
                    .padding(.horizontal, 8)
            }
        }
    }

    /// A group's kind and size. A direct chat says nothing more about itself; only while a nickname
    /// hides the name the person published does it keep that name readable, as their profile does.
    private var subtitle: String? {
        guard chat.isDirect else {
            return L10n.plural("Group · %lld members", Int64(snapshot.members.count))
        }
        return directPeer?.publishedNameUnderNickname.map {
            String(format: L10n.string("Name from profile: %@"), PeerDisplayText.templateFragment($0))
        }
    }
}

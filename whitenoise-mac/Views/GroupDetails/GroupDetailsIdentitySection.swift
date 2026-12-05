//
//  GroupDetailsIdentitySection.swift
//  whitenoise-mac
//
//  The top of group info: the hero, a direct chat's public key, and the quick-action row beneath.
//

import SwiftUI

/// The hero and the quick actions, on the pane's own background rather than in a card — the
/// clear row iOS gives them.
///
/// A macOS grouped `Form` ignores `listRowBackground`, so a row always draws a card. They go in
/// an empty section's *header* instead, which draws none. The empty footer is load-bearing: a
/// section with no content and no footer lets the next section's header collapse into the small
/// grey footer style, so "Settings" read as a caption under the quick actions.
struct GroupDetailsIdentitySection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    let chat: ChatItem
    let snapshot: GroupDetailsSnapshot
    let permissions: GroupDetailsPermissions
    let onEditProfile: () -> Void
    let morphHost: ChatInfoActionMorphHost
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
        Section {
        } header: {
            VStack(spacing: 12) {
                GroupDetailsHero(
                    title: snapshot.headerTitle(rememberedPeerName: chat.rememberedDirectPeerTitle),
                    subtitle: subtitle,
                    description: snapshot.description,
                    onEditImage: permissions.canEditProfile ? { presentGroupImagePicker() } : nil
                ) {
                    ProfileImageAvatarView(
                        seed: chat.avatarSeed,
                        initials: chat.title,
                        sanitizedPictureURL: GroupDetailsHeaderAvatar.sanitizedURL(snapshot: snapshot, fallback: chat),
                        localImagePayload: chat.groupImagePayload,
                        size: MessagesLayout.groupDetailsAvatarSize,
                        isSelected: false
                    )
                }
                .disabled(isGroupCommitInFlight)

                // The person's key as the profile shows it: a copyable pill under the name.
                if let publicKey = directPeer?.publicKey, !publicKey.isEmpty {
                    WNCopyCard(
                        displayText: DisplayText.short(publicKey, head: 14, tail: 4),
                        value: publicKey,
                        actionDescription: L10n.string("Copy npub"),
                        style: .pill
                    )
                }

                GroupDetailsQuickActionsRow(
                    chat: chat,
                    groupIdHex: snapshot.groupIdHex,
                    isArchived: snapshot.archived,
                    disappearingMessageSecs: snapshot.disappearingMessageSecs,
                    canEditGroup: permissions.canEditGroup,
                    morphHost: morphHost,
                    onEditProfile: permissions.canEditProfile ? onEditProfile : nil,
                    followAccountIdHex: directPeer?.followAccountIdHex
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
        } footer: {
            Color.clear.frame(height: 1)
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

    private func presentGroupImagePicker() {
        workspace.showGroupImagePicker(for: chat)
    }
}

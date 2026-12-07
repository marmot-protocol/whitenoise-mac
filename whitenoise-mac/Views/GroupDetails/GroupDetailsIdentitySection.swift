//
//  GroupDetailsIdentitySection.swift
//  whitenoise-mac
//
//  The top of group info: the hero and the quick-action row beneath it.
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
    /// Opens Edit Group Info: the picture, name and description together.
    let onEditProfile: () -> Void
    var onSearchInChat: (() -> Void)? = nil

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
                    onEditProfile: permissions.canEditProfile ? onEditProfile : nil,
                    // The picture is edited with the name and description, in the sheet over this
                    // pane. The toolbar's image picker closes group info; this must not.
                    onEditImage: permissions.canEditProfile ? onEditProfile : nil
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

                GroupDetailsQuickActionsRow(
                    chat: chat,
                    onEditProfile: permissions.canEditProfile ? onEditProfile : nil,
                    onSearchInChat: onSearchInChat,
                    isEditDisabled: isGroupCommitInFlight
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
        } footer: {
            Color.clear.frame(height: 1)
        }
    }

    private var subtitle: String {
        chat.isDirect
            ? L10n.string("Direct message")
            : L10n.plural("Group · %lld members", Int64(snapshot.members.count))
    }
}

//
//  GroupDetailsSheet.swift
//  whitenoise-mac
//
//  Group info: the pane that slides in over a conversation. Laid out after the iOS client's
//  `GroupDetailsView` — identity and quick actions, shared media, settings, people, advanced,
//  and the destructive actions last.
//

import MarmotKit
import SwiftUI

struct GroupDetailsSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @State private var isAddMembersPresented = false
    /// The open Edit Group Info sheet's drafts and save; `nil` while it is closed.
    @State private var infoEditModel: GroupInfoEditViewModel?
    /// The shell's End Group and bulk-leave flags, mirrored for Edit Group Info's hooks so its Save
    /// follows a run that starts or ends while the sheet is open.
    @State private var commitEnvironment = GroupCommitEnvironment()
    /// A direct chat's groups in common. Kept apart from the contact profile's list, which a
    /// member's profile sliding in over this pane clears again when it closes.
    @State private var groupsInCommon = GroupsInCommonViewModel()
    /// A returning profile reads the current memberships while the existing rows stay visible.
    @State private var refreshingGroupsInCommon: GroupsInCommonViewModel?
    let chat: ChatItem
    let conversationModel: ConversationViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    /// Whether the account blocked this account id hex, for the add-members sheet.
    let isBlocked: (String) -> Bool
    /// Opens in-conversation Find beside the inspector.
    var onSearchInChat: (() -> Void)? = nil
    /// Opens the spacious Shared Media library in the conversation content area.
    let onOpenSharedMediaLibrary: () -> Void
    /// Opens the full-size media viewer over the conversation content area.
    let onOpenSharedMediaViewer: (SharedMediaViewerPresentation) -> Void

    private var canModerate: Bool {
        !chat.isDirect && conversationModel.snapshot?.header.capabilities.isSelfAdmin == true
    }

    /// Each member's picture from what the app already holds: MDK's retained bytes from this
    /// conversation's transcript or a direct chat, then the profile URL resolved since the roster
    /// loaded. Read here rather than baked into the snapshot so pictures fill in while the pane is open.
    private func memberAvatars(for members: [GroupMemberItem]) -> [String: GroupMemberAvatar] {
        let payloads = ContactAvatarPayload.index(
            for: Set(members.map(\.id)),
            messages: workspace.messageTimelineStores[chat.id]?.messages ?? [],
            chats: workspace.activeChats
        )
        return Dictionary(
            members.map { member in
                let sanitizedPictureURL =
                    member.isSelf
                    ? workspace.activeAccount?.sanitizedPictureURL
                    : RemoteImageURLPolicy.sanitizedURL(
                        from: workspace.peerProfileFFICache[member.id]?.resolved.profilePicture)
                return (
                    member.id,
                    GroupMemberAvatar(imagePayload: payloads[member.id], sanitizedPictureURL: sanitizedPictureURL)
                )
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func permissions(for snapshot: GroupDetailsSnapshot) -> GroupDetailsPermissions {
        GroupDetailsPermissions(
            snapshot: snapshot,
            capabilities: conversationModel.snapshot?.header.capabilities,
            isDirect: chat.isDirect
        )
    }

    private func directPeerAccountIdHex(in snapshot: GroupDetailsSnapshot) -> String? {
        guard chat.isDirect else { return nil }
        return GroupsInCommon.directPeerAccountIdHex(
            resolvedPeerAccountIdHex: chat.directPeerAccountIdHex,
            members: snapshot.members
        )
    }

    private func directPeerMember(in snapshot: GroupDetailsSnapshot) -> GroupMemberItem? {
        guard let peerHex = directPeerAccountIdHex(in: snapshot)?.lowercased() else { return nil }
        return snapshot.members.first { $0.id.lowercased() == peerHex }
    }

    /// Opens Edit Group Info on what the group carries now, never on an edit abandoned last time.
    /// The sheet leaves this pane open: saving reads the group back here, where it was edited.
    private func presentInfoEditor(_ snapshot: GroupDetailsSnapshot) {
        guard let client = workspace.client, let account = workspace.activeAccount else { return }
        let groupIdHex = snapshot.groupIdHex
        infoEditModel = GroupInfoEditViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            published: GroupInfoEditViewModel.Published(
                name: snapshot.customName ?? "",
                description: snapshot.description,
                hasEncryptedImage: chat.groupImageHashHex != nil,
                hasLegacyURLAvatar: chat.pictureURL != nil
            ),
            runtime: client,
            hooks: .inspector(
                workspace: workspace,
                accountId: account.id,
                groupIdHex: groupIdHex,
                commitEnvironment: commitEnvironment
            )
        )
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    private func invalidateEditors() {
        isAddMembersPresented = false
        infoEditModel?.cancel()
        infoEditModel = nil
    }

    var body: some View {
        @Bindable var workspace = workspace
        let snapshot = workspace.groupDetailsSnapshot
        let permissions = snapshot.map(permissions(for:))

        VStack(spacing: 0) {
            if let snapshot, let permissions {
                Form {
                    // 1. Identity & compact supported actions
                    GroupDetailsIdentitySection(
                        chat: chat,
                        snapshot: snapshot,
                        permissions: permissions,
                        onEditProfile: { presentInfoEditor(snapshot) },
                        onSearchInChat: onSearchInChat
                    )

                    // Actionable status stays near identity, never buried below members.
                    GroupRecoverySection(model: safetyModel)
                    GroupModerationSection(
                        model: safetyModel,
                        canModerate: canModerate,
                        onForgotten: { workspace.closeGroupDetails() }
                    )
                    GroupMembershipStatusSections(snapshot: snapshot)
                    GroupDisbandStatusSection(
                        status: disbandModel.reconciled(snapshot.disband).status,
                        isDismissing: disbandModel.isDismissingFailure,
                        onDismiss: {
                            Task {
                                await disbandModel.dismissFailure()
                                await workspace.reloadSelectedGroupDetails()
                            }
                        }
                    )

                    // Direct-chat person / About / contact actions — distinct from Chat Actions.
                    if let contactAccountIdHex = chat.directPeerAccountIdHex {
                        let peer = directPeerMember(in: snapshot)
                        let aboutText = workspace.peerProfileFFICache[contactAccountIdHex]?.resolved.profileAbout?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        Section(L10n.string("Contact")) {
                            if let aboutText, !aboutText.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(L10n.string("About"))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Text(aboutText)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let peer, !peer.npub.isEmpty {
                                GroupDiagnosticsValueRow(
                                    title: L10n.string("Public Key"),
                                    value: peer.npub,
                                    lineLimit: 1
                                )
                            }
                            ContactNicknameRow(
                                accountIdHex: contactAccountIdHex, publishedName: chat.publishedTitle)
                            ContactFollowControl(accountIdHex: contactAccountIdHex)
                        }
                    }
                    if let peerAccountIdHex = directPeerAccountIdHex(in: snapshot) {
                        let lookup = refreshingGroupsInCommon ?? groupsInCommon
                        GroupsInCommonSection(
                            groups: groupsInCommon.groups,
                            isLoading: groupsInCommon.isLoading,
                            hadFailures: groupsInCommon.hadFailures,
                            onOpen: { workspace.openCommonGroup($0) }
                        )
                        // Keyed on the model too, so the fresh one a returning profile leaves
                        // behind (below) reads the chat list again.
                        .task(
                            id: GroupsInCommonLoadKey(
                                peer: peerAccountIdHex, model: ObjectIdentifier(lookup))
                        ) {
                            await lookup.load(
                                contactIdHex: peerAccountIdHex,
                                excludingGroupIdHex: chat.id,
                                from: .workspace(workspace)
                            )
                            if !Task.isCancelled, refreshingGroupsInCommon === lookup {
                                groupsInCommon = lookup
                                refreshingGroupsInCommon = nil
                            }
                        }
                    }

                    // 3. Shared content
                    RetainedSharedMediaSection(
                        model: attachmentModel,
                        onOpenLibrary: onOpenSharedMediaLibrary,
                        onOpenMedia: onOpenSharedMediaViewer
                    )

                    // 4. Chat settings (Chat Actions on direct chats; Settings on groups)
                    GroupDetailsSettingsSection(
                        isDirect: chat.isDirect,
                        snapshot: snapshot,
                        permissions: permissions
                    )

                    // 5. Members
                    GroupMembersSection(
                        members: snapshot.members,
                        avatars: memberAvatars(for: snapshot.members),
                        canInvite: permissions.canInvite,
                        showsAdminOnlyNote: permissions.showsAdminOnlyNote,
                        onAddMembers: { isAddMembersPresented = true }
                    )
                    .disabled(isGroupCommitInFlight)

                    // 6. Advanced information
                    GroupLinkedDevicesStatusSection(
                        model: accountDevicesModel,
                        members: snapshot.members,
                        isDisabled: isGroupCommitInFlight
                    )
                    GroupDetailsAdvancedSection(relays: snapshot.relays, groupIdHex: snapshot.groupIdHex)
                    if workspace.developerMode {
                        GroupDeveloperSection(
                            snapshot: snapshot, epoch: conversationModel.snapshot?.header.epoch)
                    }

                    // 7. Destructive actions (terminal section)
                    GroupDetailsLeaveSection(
                        chat: chat, snapshot: snapshot, conversationModel: conversationModel,
                        disbandModel: disbandModel)

                    SettingsErrorView(error: workspace.lastError)
                }
                .formStyle(.grouped)
                .task(
                    id: AccountDevicesLoadKey(
                        chatId: snapshot.groupIdHex,
                        epoch: conversationModel.snapshot?.header.epoch,
                        memberCount: conversationModel.snapshot?.header.memberCount
                    )
                ) {
                    await accountDevicesModel.load()
                }
            } else if workspace.isLoadingGroupDetails {
                ProgressView()
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    L10n.string("Group details unavailable"),
                    systemImage: "person.2"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    SettingsErrorView(error: workspace.lastError)
                        .padding()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: chat.id) { _, _ in
            invalidateEditors()
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            invalidateEditors()
        }
        // A member's profile is pushed over this pane, which stays mounted beneath it. Coming
        // back starts the groups in common afresh, as the pane rebuilt on return used to, so a
        // group left or archived meanwhile is not still offered.
        .onChange(of: workspace.contactDetailsTarget == nil) { wasClosed, isClosed in
            guard isClosed, !wasClosed, workspace.isGroupDetailsPresented,
                let snapshot = workspace.groupDetailsSnapshot, directPeerAccountIdHex(in: snapshot) != nil
            else { return }
            refreshingGroupsInCommon = GroupsInCommonViewModel()
        }
        .onChange(of: endingGroupIds, initial: true) { _, ids in
            commitEnvironment.endingGroupIds = ids
        }
        .onChange(of: isBulkLeavingChats, initial: true) { _, leaving in
            commitEnvironment.isBulkLeavingChats = leaving
        }
        .task(id: "\(chat.id):\(canModerate)") {
            await safetyModel.load(canModerate: canModerate)
        }
        .sheet(isPresented: $isAddMembersPresented) {
            GroupAddMembersSheet(
                existingMemberIds: Set(workspace.groupDetailsSnapshot?.members.map(\.id) ?? []),
                isBlocked: isBlocked
            )
            .environment(\.locale, workspace.preferredLocale)
            .environment(\.endingGroupIds, endingGroupIds)
            .environment(\.isBulkLeavingChats, isBulkLeavingChats)
        }
        .sheet(item: $infoEditModel) { model in
            GroupInfoEditSheet(
                model: model,
                avatarSeed: chat.avatarSeed,
                searchClient: workspace.groupImageSearchClient,
                imageSourceLoader: workspace.groupImageSourceLoader
            ) { size in
                ProfileImageAvatarView(
                    seed: chat.avatarSeed,
                    initials: chat.title,
                    sanitizedPictureURL: chat.sanitizedPictureURL,
                    localImagePayload: chat.groupImagePayload,
                    size: size,
                    isSelected: false
                )
            }
            // Sheets are hosted outside this view's hierarchy and inherit nothing from it, so
            // the app-language locale has to be handed over again.
            .environment(\.locale, workspace.preferredLocale)
        }
    }
}

/// What a direct chat's groups-in-common load answers for: the peer, and the model it fills.
private struct GroupsInCommonLoadKey: Equatable {
    let peer: String
    let model: ObjectIdentifier
}

// MARK: - Edit Group Info hooks

/// The two group-commit sources that reach group info through the environment, held where a
/// sheet's hooks can read them live. A closure over the view's own properties would keep the values
/// the sheet opened with, so an End Group run that started first would hold Save for good.
@MainActor
@Observable
final class GroupCommitEnvironment {
    var endingGroupIds: Set<String> = []
    var isBulkLeavingChats = false
}

extension GroupInfoEditHooks {
    /// The hooks group info installs: Edit Group Info joins the inspector's one-commit-at-a-time
    /// rule through the workspace's profile-save flag, and reads a commit back into the chat list
    /// and, while it is still showing this group, the inspector. Nothing here closes the inspector.
    static func inspector(
        workspace: WorkspaceState,
        accountId: String,
        groupIdHex: String,
        commitEnvironment: GroupCommitEnvironment
    ) -> GroupInfoEditHooks {
        GroupInfoEditHooks(
            isOtherGroupCommitInFlight: {
                GroupCommitGuard.isInFlight(
                    workspace: workspace,
                    endingGroupIds: commitEnvironment.endingGroupIds,
                    isBulkLeavingChats: commitEnvironment.isBulkLeavingChats)
            },
            savingDidChange: { saving in
                workspace.isSavingGroupProfile = saving
            },
            groupDidChange: { imageChanged in
                if imageChanged {
                    workspace.groupImagePayloadCache = workspace.groupImagePayloadCache.filter {
                        !$0.key.hasPrefix("\(accountId)|\(groupIdHex)|")
                    }
                }
                guard workspace.activeAccountId == accountId else { return }
                await workspace.reloadChats(forceFreshSnapshot: true)
                guard workspace.isGroupDetailsPresented, workspace.selectedChat?.id == groupIdHex else { return }
                await workspace.loadGroupDetails(groupIdHex: groupIdHex)
            }
        )
    }
}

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
    @Environment(SessionState.self) private var session
    @State private var isAddMembersPresented = false
    @Environment(\.groupEditDraft) private var groupEditDraft
    /// The open Edit Group Info sheet's drafts and save; `nil` while it is closed.
    @State private var infoEditModel: GroupInfoEditViewModel?
    /// The shell's End Group and bulk-leave flags, mirrored for Edit Group Info's hooks so its Save
    /// follows a run that starts or ends while the sheet is open.
    @State private var commitEnvironment = GroupCommitEnvironment()
    /// A direct chat's groups in common. Kept apart from the contact profile's list, which a
    /// member's profile sliding in over this pane clears again when it closes.
    @State private var groupsInCommon = GroupsInCommonViewModel()
    /// A direct chat's Add to Group sheet, while it is open.
    @State private var addToGroupModel: AddToGroupViewModel?
    /// A returning profile reads the current memberships while the existing rows stay visible.
    @State private var refreshingGroupsInCommon: GroupsInCommonViewModel?
    /// The developer section's Copy Member List, reset with the editors.
    @State private var memberListModel = GroupMemberListViewModel()
    let chat: ChatItem
    let conversationModel: ConversationViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    /// The account's live block list: the add-members sheet's blocked marks, and a direct chat's
    /// Block User row.
    let blockedUsersModel: BlockedUsersViewModel
    /// Pushes the Shared Media library over Chat Info, inside the inspector.
    let onOpenSharedMediaLibrary: () -> Void
    /// Opens the media viewer over the whole window.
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
            messages: workspace.transcript.messages,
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

    private func isLocalProfile(_ accountIdHex: String) -> Bool {
        workspace.accounts.contains { $0.accountIdHex.lowercased() == accountIdHex.lowercased() }
    }

    /// A direct chat's peer for the identity header. Follow waits until the follow read covers
    /// this peer: it runs for the chat's resolved peer, so a roster-only peer would stay on
    /// "Checking…".
    private func directPeerIdentity(in snapshot: GroupDetailsSnapshot) -> GroupDetailsIdentitySection
        .DirectPeerIdentity?
    {
        guard let peerHex = directPeerAccountIdHex(in: snapshot) else { return nil }
        let followIsReadable =
            chat.directPeerAccountIdHex?.lowercased() == peerHex.lowercased()
            || workspace.contactFollowStatus(accountIdHex: peerHex) != .loading
        // With a nickname the chat keeps the published name it overrides in `publishedTitle`.
        let hasNickname = workspace.activeContactNicknames.nickname(forContactAccountIdHex: peerHex) != nil
        return GroupDetailsIdentitySection.DirectPeerIdentity(
            publicKey: directPeerMember(in: snapshot)?.npub ?? "",
            publishedNameUnderNickname: hasNickname ? chat.publishedTitle : nil,
            followAccountIdHex: followIsReadable ? peerHex : nil
        )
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

    /// The direct chat's person, for Add to Group: nil when they are blocked or nothing can be sent.
    private func addToGroupPerson(in snapshot: GroupDetailsSnapshot) -> NewChatRecipient? {
        guard workspace.client != nil, workspace.activeAccount != nil,
            let peerHex = directPeerAccountIdHex(in: snapshot),
            !blockedUsersModel.isBlocked(accountID: peerHex)
        else { return nil }
        let npub = directPeerMember(in: snapshot)?.npub ?? ""
        return NewChatRecipient(
            sourceQuery: peerHex,
            memberRef: npub.isEmpty ? peerHex : npub,
            accountIdHex: peerHex,
            npub: npub,
            displayName: chat.title,
            pictureURL: nil
        )
    }

    private func invalidateEditors() {
        addToGroupModel = nil
        isAddMembersPresented = false
        infoEditModel?.cancel()
        infoEditModel = nil
        memberListModel.reset()
    }

    var body: some View {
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
                        timerCapabilities: { [conversationModel] in conversationModel.snapshot?.header.capabilities },
                        onEditProfile: { presentInfoEditor(snapshot) },
                        directPeer: directPeerIdentity(in: snapshot)
                    )

                    // Post-quantum encryption status below the quick-action buttons, for both DMs and Groups.
                    GroupEncryptionStatusSection(
                        status: PostQuantumPresentation.ChatEncryptionStatus.resolve(
                            mlsState: snapshot.mlsState,
                            reinitialized: snapshot.reinitialized,
                            successorStatus: snapshot.successorStatus
                        )
                    )

                    // Actionable status stays near identity, never buried below members.
                    GroupRecoverySection(model: safetyModel)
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

                    // Direct-chat person: About and the private nickname — distinct from Chat Actions.
                    // Keyed on the roster-resolved peer, since a DM hides its Members section. The
                    // key and Follow sit in the identity header above. The same section as the
                    // person's profile page (M-158).
                    if let contactAccountIdHex = directPeerAccountIdHex(in: snapshot) {
                        ContactAboutSection(
                            accountIdHex: contactAccountIdHex,
                            about: workspace.peerProfileFFICache[contactAccountIdHex]?.resolved.profileAbout,
                            publishedName: chat.publishedTitle,
                            canSetNickname: workspace.canSetContactNickname(
                                forContactAccountIdHex: contactAccountIdHex)
                        )
                    }

                    if let peerAccountIdHex = directPeerAccountIdHex(in: snapshot) {
                        let lookup = refreshingGroupsInCommon ?? groupsInCommon
                        GroupsInCommonSection(
                            groups: groupsInCommon.groups,
                            isLoading: groupsInCommon.isLoading,
                            hadFailures: groupsInCommon.hadFailures,
                            onOpen: { workspace.openCommonGroup($0) },
                            onAddToGroup: addToGroupPerson(in: snapshot).map { person in
                                {
                                    addToGroupModel = AddToGroupViewModel(
                                        person: person,
                                        source: .workspace(workspace, isBlocked: blockedUsersModel.isBlocked))
                                }
                            }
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

                    // 3. Shared content. An invitation not yet accepted has no history to show.
                    if !snapshot.pendingConfirmation {
                        RetainedSharedMediaSection(
                            model: attachmentModel,
                            onOpenLibrary: onOpenSharedMediaLibrary,
                            onOpenMedia: onOpenSharedMediaViewer
                        )
                    }

                    // 5. Members. A group's only: a direct chat's person is already in Contact above,
                    // and roles and removal mean nothing between two people.
                    if !chat.isDirect {
                        GroupMembersSection(
                            members: snapshot.members,
                            avatars: memberAvatars(for: snapshot.members),
                            canInvite: permissions.canInvite,
                            blockedUsersModel: blockedUsersModel,
                            onAddMembers: { isAddMembersPresented = true }
                        )
                        .disabled(isGroupCommitInFlight)
                    }

                    // An admin's Reports: a navigation row beside the other navigation rows (M-27).
                    if canModerate {
                        GroupModerationSection(model: safetyModel) {
                            workspace.reactionReactorDisplay(accountIdHex: $0).name
                        }
                    }

                    // Giving up your own admin role: neutral and reversible, so it sits with the
                    // admin tools, not among the destructive actions.
                    if !chat.isDirect, snapshot.isSelfAdmin,
                        disbandModel.reconciled(snapshot.disband).lifecycle == .active
                    {
                        GroupStepDownAdminSection(
                            isLastAdmin: snapshot.isLastAdmin,
                            isBusy: isGroupCommitInFlight,
                            onStepDown: {
                                Task {
                                    await workspace.selfDemoteSelectedGroupAdmin(
                                        advisory: session.accountScope?.groupChangeAdvisory)
                                }
                            }
                        )
                    }

                    // 6. Advanced information
                    GroupLinkedDevicesStatusSection(
                        model: accountDevicesModel,
                        members: snapshot.members,
                        isDisabled: isGroupCommitInFlight
                    )
                    GroupDetailsAdvancedSection(relays: snapshot.relays)
                    if workspace.developerMode {
                        GroupDeveloperSection(
                            snapshot: snapshot, epoch: conversationModel.snapshot?.header.epoch,
                            memberListModel: memberListModel)
                    }

                    // Block the person in a direct chat: the same control and confirmation as their
                    // contact details, so it no longer takes a trip through the roster.
                    // Not for another profile on this Mac, as on the contact profile. Block User
                    // joins the terminal section below; a blocked person's Unblock is not
                    // destructive, so it keeps a section of its own here.
                    let blockablePeer = directPeerAccountIdHex(in: snapshot).flatMap {
                        isLocalProfile($0) ? nil : $0
                    }
                    let isPeerBlocked = blockablePeer.map { blockedUsersModel.isBlocked(accountID: $0) } ?? false
                    if let blockablePeer, isPeerBlocked {
                        ContactBlockingSection(
                            model: blockedUsersModel,
                            accountID: blockablePeer,
                            reporter: session.accountScope?.moderationReporter,
                            drawsAsDetailsRow: true
                        )
                    }

                    // 7. Destructive actions, one terminal section: a direct chat's Block User,
                    // Leave, an admin's local reset of the group (out of the Reports sheet, M-9),
                    // and End Group last.
                    let accountId = workspace.activeAccountId
                    let groupIdHex = chat.id
                    GroupDetailsLeaveSection(
                        chat: chat, snapshot: snapshot, conversationModel: conversationModel,
                        disbandModel: disbandModel,
                        localDeleteModel: canModerate ? safetyModel : nil,
                        localDeleteIdentity: "\(accountId ?? ""):\(groupIdHex)",
                        onLocalGroupForgotten: {
                            // Close only the pane the reset was confirmed from: same account, this
                            // group's info still open, and no profile opened over it meanwhile.
                            guard workspace.activeAccountId == accountId,
                                workspace.isGroupDetailsPresented,
                                workspace.groupDetailsSnapshot?.groupIdHex == groupIdHex,
                                workspace.contactDetailsTarget == nil
                            else { return }
                            InspectorCollapse.closeChatInfo(in: ConversationWindowIdentity.window, workspace: workspace)
                        },
                        blockControl: blockablePeer.flatMap { peer -> ContactBlockingSection? in
                            isPeerBlocked
                                ? nil
                                : ContactBlockingSection(
                                    model: blockedUsersModel,
                                    accountID: peer,
                                    reporter: session.accountScope?.moderationReporter,
                                    drawsWithoutSection: true
                                )
                        })

                    SettingsErrorView(error: workspace.lastError)
                }
                .formStyle(.grouped)
                // Rows scrolling up under the conversation's toolbar controls fade out beneath
                // them instead of running into the glass.
                .inspectorTopScrollEdgeEffect()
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
        .onChange(of: blockedUsersModel.blockedAccountIDs) { _, blocked in
            if let person = addToGroupModel?.person, blocked.contains(person.accountIdHex.lowercased()) {
                addToGroupModel = nil
            }
        }
        .onDisappear {
            memberListModel.reset()
        }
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
                isBlocked: { blockedUsersModel.isBlocked(accountID: $0) }
            )
            .environment(\.locale, workspace.preferredLocale)
            .environment(\.endingGroupIds, endingGroupIds)
            .environment(\.isBulkLeavingChats, isBulkLeavingChats)
        }
        .sheet(item: $addToGroupModel) { model in
            AddToGroupSheet(
                model: model,
                isGroupCommitInFlight: isGroupCommitInFlight,
                // A fresh model reads the groups in common again, now with the new group.
                onAdded: { refreshingGroupsInCommon = GroupsInCommonViewModel() }
            )
            .environment(\.locale, workspace.preferredLocale)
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
            .onAppear { groupEditDraft?.wrappedValue = model }
            // Sheets are hosted outside this view's hierarchy and inherit nothing from it, so
            // the app-language locale has to be handed over again.
            .environment(\.locale, workspace.preferredLocale)
        }
    }
}

extension View {
    /// A soft top scroll edge effect on macOS 26 and later; nothing earlier. Shared by the
    /// inspector's chat info and the profiles pushed over it.
    @ViewBuilder
    func inspectorTopScrollEdgeEffect() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// Hosts a pane's top bar over its scrolling form. On macOS 26 and later the bar sits in the
    /// form's top safe area, so rows scroll on beneath it and fade out under the soft edge; earlier
    /// releases have no edge effect, so the bar stacks above the form instead.
    @ViewBuilder
    func inspectorTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        let barContent = bar()
        if #available(macOS 26.0, *) {
            safeAreaInset(edge: .top, spacing: 0) { barContent }
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            VStack(spacing: 0) {
                barContent
                self
            }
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

extension EnvironmentValues { @Entry var groupEditDraft: Binding<GroupInfoEditViewModel?>? = nil }

//
//  ContactDetailsView.swift
//  whitenoise-mac
//
//  A contact's profile: the pane that slides in over a conversation or group info. Laid out after
//  the iOS client's `ProfileContentView` — identity and actions, then shared groups, the open
//  group's commands, and the destructive actions last.
//

import SwiftUI

struct ContactDetailsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    let contact: NewChatRecipient
    let blockedUsersModel: BlockedUsersViewModel
    /// True when opened by drilling down from Group Info inside the inspector, so the leading
    /// control explicitly returns to Group Info rather than closing the inspector.
    var returnsToGroupInfo = false

    private var isLocalProfile: Bool {
        workspace.accounts.contains {
            $0.accountIdHex.lowercased() == contact.accountIdHex.lowercased()
        }
    }

    /// Whether this is the signed-in account's own profile (your own row in a member list).
    private var isActiveAccountProfile: Bool {
        guard let active = workspace.activeAccount else { return false }
        return active.accountIdHex.caseInsensitiveCompare(contact.accountIdHex) == .orderedSame
    }

    /// Whether this is the person who sent the open pending invite, while the conversation still
    /// shows its prompt. The prompt sends you here to check them and, if need be, block them before
    /// answering; once an ended group or membership replaces it, there is no invite to answer.
    private var isPendingInviteInviter: Bool {
        guard let chat = workspace.selectedChat,
            PendingGroupInviteComposerNotice.isShown(
                for: chat,
                isBlockedDirectPeer: chat.directPeerAccountIdHex.map {
                    blockedUsersModel.isBlocked(accountID: $0)
                } ?? false
            ),
            let inviter = workspace.pendingInviteInviterIdentity(for: chat)
        else { return false }
        return inviter.accountIdHex.caseInsensitiveCompare(contact.accountIdHex) == .orderedSame
    }

    /// Another profile on this Mac has no blocking here, except Block User for the not-yet-blocked
    /// inviter of the open pending invite — the control the invite prompt itself used to offer,
    /// which disappeared once the block took.
    private var showsBlocking: Bool {
        if !isLocalProfile { return true }
        return isPendingInviteInviter && !blockedUsersModel.isBlocked(accountID: contact.accountIdHex)
    }

    /// This person's place in the group whose info the profile was opened over. None over a
    /// direct chat: roles and removal mean nothing between two people (M-52).
    private var groupMember: GroupMemberItem? {
        guard workspace.isGroupDetailsPresented, workspace.selectedChat?.isDirect != true else { return nil }
        return ContactGroupAction.member(accountIdHex: contact.accountIdHex, in: workspace.groupDetailsSnapshot)
    }

    /// The heading for this person's group commands: the name of the group whose info the profile
    /// was opened over, which is the open chat. An unnamed group's title is only its raw id, so it
    /// gets the generic heading instead.
    private var groupActionsTitle: String {
        guard let chat = workspace.selectedChat, chat.title != chat.id,
            let name = PeerDisplayText.sanitize(chat.title)
        else { return L10n.string("Group Actions") }
        return name
    }

    /// See `ContactGroupAction.closesProfile` for when the profile goes back to group info.
    private func removeFromGroup(_ member: GroupMemberItem) async {
        await workspace.removeGroupMember(member, advisory: session.accountScope?.groupChangeAdvisory)
        if ContactGroupAction.closesProfile(
            afterRemoving: contact.accountIdHex,
            openProfileAccountIdHex: workspace.contactDetailsTarget?.accountIdHex,
            in: workspace.groupDetailsSnapshot
        ) {
            workspace.closeContactDetails()
        }
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        Form {
            ContactIdentitySection(
                contact: contact,
                isLocalProfile: isLocalProfile,
                isBlocked: blockedUsersModel.isBlocked(accountID: contact.accountIdHex)
            )

            if workspace.lastError != nil {
                Section {
                    SettingsErrorView(error: workspace.lastError)
                }
            }

            // Every group you are in is trivially "in common" with yourself, so your own
            // profile has no such section.
            if !isActiveAccountProfile {
                GroupsInCommonSection(
                    groups: workspace.commonGroupsForContact,
                    isLoading: workspace.isLoadingCommonGroups,
                    hadFailures: workspace.commonGroupsLoadHadFailures,
                    onOpen: { workspace.openCommonGroup($0) }
                )
            }

            // A blocked person's Unblock is not destructive, so it keeps a section of its own
            // above the group commands.
            let isBlocked = blockedUsersModel.isBlocked(accountID: contact.accountIdHex)
            if showsBlocking, isBlocked {
                ContactBlockingSection(
                    model: blockedUsersModel,
                    accountID: contact.accountIdHex,
                    reporter: session.accountScope?.moderationReporter,
                    drawsAsDetailsRow: true,
                    blocksThroughReporter: isPendingInviteInviter
                )
            }

            if let groupMember {
                ContactGroupActionsSection(
                    member: groupMember,
                    title: groupActionsTitle,
                    isBusy: isGroupCommitInFlight,
                    isMutating: workspace.mutatingGroupMemberId == groupMember.id,
                    onPromote: {
                        Task {
                            await workspace.promoteGroupMember(
                                groupMember, advisory: session.accountScope?.groupChangeAdvisory)
                        }
                    },
                    onDemote: {
                        Task {
                            await workspace.demoteGroupMember(
                                groupMember, advisory: session.accountScope?.groupChangeAdvisory)
                        }
                    }
                )
            }

            // One terminal destructive section, last and alone: Remove from Group first, right
            // under the group's own section, then Block User, each with its own confirmation.
            let showsBlockRow = showsBlocking && !isBlocked
            let removableMember = groupMember.flatMap {
                ContactGroupAction.actions(for: $0).contains(.remove) ? $0 : nil
            }
            if showsBlockRow || removableMember != nil {
                Section {
                    if let removableMember {
                        ContactGroupRemoveRow(
                            member: removableMember,
                            isBusy: isGroupCommitInFlight,
                            isMutating: workspace.mutatingGroupMemberId == removableMember.id,
                            onRemove: { Task { await removeFromGroup(removableMember) } }
                        )
                    }
                    if showsBlockRow {
                        ContactBlockingSection(
                            model: blockedUsersModel,
                            accountID: contact.accountIdHex,
                            reporter: session.accountScope?.moderationReporter,
                            drawsWithoutSection: true,
                            blocksThroughReporter: isPendingInviteInviter
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        // Rows scrolling up under the top bar fade out beneath it, as in chat info.
        .inspectorTopBar {
            GroupDetailsTopBar(
                title: L10n.string("Profile"),
                isLoading: workspace.isLoadingContactDetails,
                backHelp: returnsToGroupInfo ? "Back" : "Close",
                backSymbol: returnsToGroupInfo ? "chevron.backward" : "xmark",
                onBack: {
                    if !returnsToGroupInfo { InspectorCollapse.collapseNow(in: ConversationWindowIdentity.window) }
                    workspace.closeContactDetails()
                },
                onEdit: nil
            )
        }
        // Escape steps back to chat info while focus is in the profile. Not a window-wide
        // shortcut: the composer beside it keeps Escape for its own reply and edit states.
        .onExitCommand(perform: returnsToGroupInfo ? { workspace.closeContactDetails() } : nil)
    }
}

#if DEBUG
    #Preview("Contact inspector") {
        let workspace = WorkspaceState.preview()
        ContactDetailsView(
            contact: NewChatRecipient(
                sourceQuery: "alice",
                memberRef: "npub1alice",
                accountIdHex: "a1ce",
                npub: "npub1a1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1cea1ce",
                displayName: "Alice",
                pictureURL: nil,
                about: "Product designer."
            ),
            blockedUsersModel: BlockedUsersViewModel(
                accountRef: "preview",
                runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
            ),
            returnsToGroupInfo: true
        )
        .environment(workspace)
        .environment(SessionState())
        .frame(width: 320, height: 540)
    }
#endif

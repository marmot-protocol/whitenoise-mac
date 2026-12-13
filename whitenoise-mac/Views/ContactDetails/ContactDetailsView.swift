//
//  ContactDetailsView.swift
//  whitenoise-mac
//
//  A person's profile page, pushed inside the inspector from every place that shows a person (a
//  group member's row, a transcript avatar, an invitation's inviter) or its root when Chat Info is
//  closed. Laid out as a direct chat's Chat Info (M-158): identity with Message and Follow, About
//  and Nickname, groups in common, the open group's role actions for its admins, Block last. The
//  toolbar carries its back chevron (M-161), so the page draws no bar of its own.
//

import SwiftUI

struct ContactDetailsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    @Environment(SessionState.self) private var session
    let contact: NewChatRecipient
    let blockedUsersModel: BlockedUsersViewModel
    /// True when pushed over Chat Info inside the inspector, so Escape steps back to it; the
    /// toolbar's back chevron does the same.
    var returnsToGroupInfo = false

    /// The Add to Group sheet, while it is open.
    @State private var addToGroupModel: AddToGroupViewModel?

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

    /// Add to Group needs an account to invite from, and is not offered for a blocked person.
    private func canAddToGroup(isBlocked: Bool) -> Bool {
        !isBlocked && workspace.client != nil && workspace.activeAccount != nil
    }

    private var isGroupCommitInFlight: Bool {
        GroupCommitGuard.isInFlight(
            workspace: workspace, endingGroupIds: endingGroupIds, isBulkLeavingChats: isBulkLeavingChats)
    }

    var body: some View {
        let isBlocked = blockedUsersModel.isBlocked(accountID: contact.accountIdHex)
        Form {
            ContactIdentitySection(
                contact: contact,
                onMessage: isLocalProfile || isBlocked ? nil : { Task { await workspace.messageContact(contact) } },
                isMessageEnabled: !workspace.isCreatingChat,
                isLoading: workspace.isLoadingContactDetails,
                showsBlockedNotice: isBlocked && !isLocalProfile
            )

            if let alertsModel = session.accountScope?.peerPqKeyAlerts {
                let contactAlerts = alertsModel.alerts(forAccountIdHex: contact.accountIdHex)
                if !contactAlerts.isEmpty {
                    Section {
                        PeerPqKeyAlertsBanner(
                            alerts: contactAlerts,
                            model: alertsModel,
                            displayName: { accountIdHex in
                                alertsModel.displayName(
                                    forAccountIdHex: accountIdHex,
                                    fallback: contact.displayName
                                )
                            }
                        )
                    }
                }
            }

            if workspace.lastError != nil {
                Section {
                    SettingsErrorView(error: workspace.lastError)
                }
            }

            ContactAboutSection(
                accountIdHex: contact.accountIdHex,
                about: contact.about,
                publishedName: contact.profileName,
                canSetNickname: workspace.canSetContactNickname(forContactAccountIdHex: contact.accountIdHex)
            )

            // Every group you are in is trivially "in common" with yourself, so your own
            // profile has no such section.
            if !isActiveAccountProfile {
                GroupsInCommonSection(
                    groups: workspace.commonGroupsForContact,
                    isLoading: workspace.isLoadingCommonGroups,
                    hadFailures: workspace.commonGroupsLoadHadFailures,
                    onOpen: { workspace.openCommonGroup($0) },
                    onAddToGroup: canAddToGroup(isBlocked: isBlocked)
                        ? {
                            addToGroupModel = AddToGroupViewModel(
                                person: contact, source: .workspace(workspace, isBlocked: blockedUsersModel.isBlocked))
                        }
                        : nil
                )
            }

            // A blocked person's Unblock is not destructive, so it keeps a section of its own
            // above the group commands.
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
        // Rows scrolling up under the conversation's toolbar controls fade out beneath them, as in
        // chat info.
        .inspectorTopScrollEdgeEffect()
        // Escape steps back to chat info while focus is in the profile. Not a window-wide
        // shortcut: the composer beside it keeps Escape for its own reply and edit states.
        .onExitCommand(perform: returnsToGroupInfo ? { workspace.closeContactDetails() } : nil)
        .sheet(item: $addToGroupModel) { model in
            AddToGroupSheet(
                model: model,
                isGroupCommitInFlight: isGroupCommitInFlight,
                // The profile's groups in common were read for the open chat, which they leave out.
                onAdded: {
                    let contactIdHex = model.person.accountIdHex
                    let accountId = workspace.activeAccountId
                    Task {
                        guard workspace.activeAccountId == accountId,
                            workspace.contactDetailsTarget?.accountIdHex == contactIdHex
                        else { return }
                        await workspace.loadCommonGroups(
                            forContactIdHex: contactIdHex, excludingGroupIdHex: workspace.selectedChat?.id)
                    }
                }
            )
            .environment(\.locale, workspace.preferredLocale)
        }
        // A different person or profile is not the one the sheet was opened for.
        .onChange(of: isBlocked) { _, blocked in
            if blocked { addToGroupModel = nil }
        }
        .onChange(of: contact.accountIdHex) { addToGroupModel = nil }
        .onChange(of: workspace.activeAccountId) { addToGroupModel = nil }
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

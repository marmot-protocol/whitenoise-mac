//
//  AddToGroupViewModel.swift
//  whitenoise-mac
//
//  "Add to Group" for one person: the groups you could add them to, and the invite to the one you
//  pick. Opened from the Groups in Common section of a direct chat's info and of a profile.
//

import Foundation
import MarmotKit
import Observation

/// A group the person could be added to, with the member count its row shows.
nonisolated struct AddableGroup: Identifiable, Equatable {
    let chat: ChatItem
    let memberCount: Int
    var id: String { chat.id }
}

/// Pure decisions behind the Add to Group list.
enum AddToGroup {
    /// The conversations worth looking into: the groups you are in (the same set Groups in Common
    /// checks, newest first), less unnamed ones, which a list of names can't tell apart, and ended
    /// ones, which take no new members.
    static func candidates(from chats: [ChatItem]) -> [ChatItem] {
        GroupsInCommon.candidates(from: chats, excludingGroupIdHex: nil).filter {
            $0.name != nil && $0.lifecycle.allowsMessaging
        }
    }

    /// Whether a group with these members takes the person from you: you are an admin of it, and
    /// they are not in it. MDK still enforces the admin right on the invite itself.
    static func admits(
        _ personIdHex: String, from ownAccountIdHex: String, members: AppGroupMemberIdsFfi
    ) -> Bool {
        let person = personIdHex.lowercased()
        let you = ownAccountIdHex.lowercased()
        return members.adminIdsHex.contains { $0.lowercased() == you }
            && !members.memberIdsHex.contains { $0.lowercased() == person }
    }
}

/// How one Add to Group invite ended.
enum AddToGroupInviteResult: Equatable {
    case added
    /// The invite could not be confirmed. A message explains the error if it belongs to this sheet.
    case notAdded(message: String?)
}

/// Where Add to Group reads groups from and sends its invite.
struct AddToGroupSource {
    /// The account that invites.
    let ownAccountIdHex: String
    /// Every conversation of that account, archived ones included.
    let conversations: @MainActor () -> [ChatItem]
    /// Who is in each of these groups now, by group id. A group that could not be read is missing.
    let members: @MainActor (_ groupIdsHex: [String]) async -> [String: AppGroupMemberIdsFfi]
    /// Invites the person to the group, asking through `advisory` before acknowledging an advisory.
    let invite:
        @MainActor (_ person: NewChatRecipient, _ groupIdHex: String, _ advisory: GroupChangeAdvisoryPrompter) async
            -> AddToGroupInviteResult
}

extension AddToGroupSource {
    private struct InviteTargetChanged: Error {}

    static func workspace(
        _ workspace: WorkspaceState, isBlocked: @escaping @MainActor (String) -> Bool = { _ in false }
    ) -> Self {
        let presentingAccountId = workspace.activeAccountId
        return Self(
            ownAccountIdHex: workspace.activeAccount?.accountIdHex ?? "",
            conversations: { [weak workspace] in
                guard let workspace, let accountId = presentingAccountId, workspace.activeAccountId == accountId
                else { return [] }
                return (workspace.chatsByAccount[accountId] ?? [])
                    + (workspace.archivedChatsByAccount[accountId] ?? [])
            },
            members: { [weak workspace] groupIdsHex in
                guard let workspace, let client = workspace.client, let account = workspace.activeAccount,
                    account.id == presentingAccountId
                else { return [:] }
                return await GroupMemberIds.read(
                    runtime: client, accountRef: account.accountRef, groupIdsHex: groupIdsHex)
            },
            invite: { [weak workspace] person, groupIdHex, advisory in
                guard let workspace, let presentingAccountId, workspace.activeAccountId == presentingAccountId
                else { return .notAdded(message: nil) }
                return await invite(person, to: groupIdHex, advisory: advisory, in: workspace, isBlocked: isBlocked)
            }
        )
    }

    /// Invites from the picker using the same group change, advisory consent and result handling
    /// as Add Members. The target is the selected group row, independent of the current inspector.
    @MainActor
    private static func invite(
        _ person: NewChatRecipient,
        to groupIdHex: String,
        advisory: GroupChangeAdvisoryPrompter,
        in workspace: WorkspaceState, isBlocked: @MainActor (String) -> Bool
    ) async -> AddToGroupInviteResult {
        guard let client = workspace.client, let account = workspace.activeAccount,
            !isBlocked(person.accountIdHex), !workspace.hasInFlightGroupCommit
        else { return .notAdded(message: nil) }
        let accountId = account.id
        workspace.isInvitingGroupMember = true
        defer { workspace.isInvitingGroupMember = false }

        do {
            let result = try await GroupChangeAdvisoryRetry.perform(
                prompter: advisory, isInvite: true, runtime: client,
                accountRef: account.accountRef, groupIdHex: groupIdHex
            ) {
                guard workspace.activeAccountId == accountId, !isBlocked(person.accountIdHex)
                else { throw InviteTargetChanged() }
                return try await client.inviteMembersDetailed(
                    accountRef: account.accountRef,
                    groupIdHex: groupIdHex,
                    memberRefs: [person.inviteRef]
                )
            }
            guard workspace.activeAccountId == accountId else { return .notAdded(message: nil) }
            let report = MemberResolutionReport(outcomes: result.invite.memberOutcomes, recipients: [person])
            guard result.invite.summary != nil else {
                // Nobody was available, so no commit was made.
                return .notAdded(
                    message: report.nothingAddedMessage ?? unavailableMessage(for: person))
            }
            workspace.storeGroupMembers(
                result.details.members,
                welcomerAccountIdHex: result.details.group.welcomerAccountIdHex,
                for: groupIdHex
            )
            if workspace.isGroupDetailsPresented && workspace.selectedChat?.id == groupIdHex {
                // A details read started before this commit may still be waiting. Keep it from
                // replacing the new roster, without resetting an open profile editor's draft.
                workspace.invalidateGroupDetailsLoad()
                workspace.groupDetailsSnapshot = workspace.groupDetailsSnapshot(
                    from: result.details, managementState: result.managementState)
            }
            await workspace.reloadChats(forceFreshSnapshot: true)
            return workspace.activeAccountId == accountId ? .added : .notAdded(message: nil)
        } catch is InviteTargetChanged {
            return .notAdded(message: nil)
        } catch {
            guard workspace.activeAccountId == accountId else { return .notAdded(message: nil) }
            if error is GroupChangeAdvisoryDeclined || GroupChangeAdvisory(error: error) != nil {
                // Nothing was committed: the group itself is what the core held back.
                return .notAdded(message: UserFacingError.message(for: error))
            }
            // The invite can publish before the details read after it fails. Read the roster
            // afresh: if the person is on it, the invite went out.
            // A details read may already hold the old roster. Retire its write before the
            // chat-list reload yields, even if the inspector closes during that reload.
            if workspace.selectedChat?.id == groupIdHex {
                workspace.invalidateGroupDetailsLoad()
            }
            workspace.invalidateGroupMembers(for: groupIdHex)
            await workspace.reloadChats(forceFreshSnapshot: true)
            guard workspace.activeAccountId == accountId else { return .notAdded(message: nil) }
            let roster = await reconciledRoster(for: groupIdHex, account: account, client: client, in: workspace)
            guard workspace.activeAccountId == accountId else { return .notAdded(message: nil) }
            let personIdHex = person.accountIdHex.lowercased()
            if roster?.contains(where: { $0.memberIdHex.lowercased() == personIdHex }) == true {
                return .added
            }
            return .notAdded(message: ChatCreationFailure.message(for: error, candidates: [person]))
        }
    }

    /// Membership confirms the invite even when a separate inspector read fails or the user moves on.
    @MainActor
    private static func reconciledRoster(
        for groupIdHex: String, account: AccountItem, client: any MarmotRuntime, in workspace: WorkspaceState
    ) async -> [GroupMemberDetailsFfi]? {
        guard workspace.isGroupDetailsPresented, workspace.selectedChat?.id == groupIdHex else {
            return await workspace.cachedGroupMembers(groupIdHex: groupIdHex, account: account, client: client)
        }

        let generation = workspace.beginGroupDetailsMutation()
        func inspectorIsCurrent() -> Bool {
            workspace.isGroupDetailsPresented
                && workspace.isCurrentGroupDetailsMutation(
                    generation: generation, accountId: account.id, groupIdHex: groupIdHex)
        }

        guard let details = try? await client.groupDetails(accountRef: account.accountRef, groupIdHex: groupIdHex),
            workspace.activeAccountId == account.id
        else { return nil }
        if inspectorIsCurrent() || workspace.groupMemberDetailsCache[groupIdHex] == nil {
            workspace.storeGroupMembers(
                details.members, welcomerAccountIdHex: details.group.welcomerAccountIdHex, for: groupIdHex)
        }

        if inspectorIsCurrent(),
            let management = try? await client.groupManagementState(
                accountRef: account.accountRef, groupIdHex: groupIdHex),
            inspectorIsCurrent()
        {
            workspace.groupDetailsSnapshot = workspace.groupDetailsSnapshot(from: details, managementState: management)
        }
        return details.members
    }

    private static func unavailableMessage(for person: NewChatRecipient) -> String {
        String(format: L10n.string("%@ isn't on White Noise yet, so they can't be added."), person.title)
    }
}

/// The Add to Group sheet's state: which groups it offers, and the invite running from it.
@MainActor
@Observable
final class AddToGroupViewModel: Identifiable {
    let person: NewChatRecipient
    private(set) var groups: [AddableGroup] = []
    private(set) var isLoading = true
    /// Some group could not be read, so the list may be missing it.
    private(set) var hadFailures = false
    /// The group an invite is running for; every row waits while it does.
    private(set) var invitingGroupId: String?
    /// The error from an invite the picker could not confirm.
    private(set) var inviteError: String?
    @ObservationIgnored private let source: AddToGroupSource

    init(person: NewChatRecipient, source: AddToGroupSource) {
        self.person = person
        self.source = source
    }

    /// Reads who is in every candidate now and keeps the groups that take the person.
    ///
    /// Driven by `.task(id:)`: a superseded load is cancelled, so it checks cancellation after its
    /// await instead of carrying a generation counter.
    func load() async {
        groups = []
        hadFailures = false
        isLoading = true

        let candidates = AddToGroup.candidates(from: source.conversations())
        let membersByGroup = await source.members(candidates.map(\.id))
        guard !Task.isCancelled else { return }
        groups = candidates.compactMap { chat in
            guard let members = membersByGroup[chat.id],
                AddToGroup.admits(person.accountIdHex, from: source.ownAccountIdHex, members: members)
            else { return nil }
            return AddableGroup(chat: chat, memberCount: members.memberIdsHex.count)
        }
        hadFailures = candidates.contains { membersByGroup[$0.id] == nil }
        isLoading = false
    }

    /// Invites the person to `group`. True when they were added, so the sheet can close.
    func add(to group: AddableGroup, advisory: GroupChangeAdvisoryPrompter) async -> Bool {
        guard invitingGroupId == nil else { return false }
        inviteError = nil
        invitingGroupId = group.id
        defer { invitingGroupId = nil }
        switch await source.invite(person, group.id, advisory) {
        case .added:
            return true
        case .notAdded(let message):
            inviteError = message
            return false
        }
    }
}
